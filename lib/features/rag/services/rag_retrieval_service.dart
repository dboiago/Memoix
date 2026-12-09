import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../clients/rag_retrieval_client.dart';
import '../clients/supabase_retrieval_client.dart';
import '../models/local_recency.dart';
import '../models/rag_query_result.dart';
import 'omni_query_classifier.dart';
import 'walkin_ranker.dart';

/// Outcome of a blended Walk-in search.
class WalkinSearchResponse {
  /// Gated, ranked, diversified results.
  final List<WalkinMatch> matches;

  /// True when vector similarity contributed to ranking.
  final bool usedVector;

  /// True when a vector call was requested but failed and the response was
  /// served from the structured (SQL) layer instead.
  final bool vectorFellBack;

  /// True when a keyed query the classifier could not map returned nothing
  /// from vector and was answered by the discover set instead.
  final bool discoverFallback;

  const WalkinSearchResponse({
    required this.matches,
    this.usedVector = false,
    this.vectorFellBack = false,
    this.discoverFallback = false,
  });

  static const WalkinSearchResponse empty = WalkinSearchResponse(matches: []);
}

/// Thrown when no retrieval layer could answer. Callers show a clean message
/// rather than an empty screen.
class WalkinSearchException implements Exception {
  final Object cause;
  const WalkinSearchException(this.cause);

  @override
  String toString() => 'WalkinSearchException: $cause';
}

/// Exposes semantic recipe retrieval to the rest of the application.
///
/// Delegates all I/O to the injected [RagRetrievalClient], keeping business
/// logic and transport concerns separate.
class RagRetrievalService {
  final RagRetrievalClient _client;

  /// SECURITY: Hard timeout applied to every retrieval call.
  static const Duration _timeout = Duration(seconds: 10);

  /// Candidates are over-fetched so that gating, ranking and the per-cuisine
  /// cap still have enough rows to fill a response.
  static const int _minCandidatePool = 60;

  RagRetrievalService(this._client);

  /// Blended Walk-in search.
  ///
  /// Structured filters are the gate: a result that violates a hard filter in
  /// [classification] (cuisine, course, max time, ingredient, excluded
  /// cuisine) is never returned, whatever its vector similarity. Vector
  /// similarity ranks and widens the set on top of the gate. A query with no
  /// hard filters (a vibe query) may be served by vector ranking alone.
  ///
  /// When [useVector] is false, or the vector call fails, the structured layer
  /// answers on its own. Throws [WalkinSearchException] only when no layer
  /// could answer.
  Future<WalkinSearchResponse> search(
    String text,
    OmniQueryClassification classification, {
    required bool useVector,
    Set<String> triedCuisines = const {},
    Map<String, LocalRecency> localRecency = const {},
    int limit = 10,
    DateTime? now,
  }) async {
    final pool = limit * 3 > _minCandidatePool ? limit * 3 : _minCandidatePool;
    final gated = classification.hasHardFilters;

    List<RagQueryResult>? vectorRows;
    List<RagQueryResult>? structuredRows;
    Object? vectorError;
    Object? structuredError;

    Future<void> runVector() async {
      try {
        vectorRows = await _client
            .query(
              text,
              limit: pool,
              cuisine: _singleCuisine(classification),
              course: classification.detectedCourse,
            )
            .timeout(_timeout);
      } catch (e) {
        vectorError = e;
      }
    }

    Future<void> runStructured() async {
      try {
        structuredRows = await _structured(classification, pool)
            .timeout(_timeout);
      } catch (e) {
        structuredError = e;
      }
    }

    if (!useVector) {
      await runStructured();
    } else if (gated) {
      await Future.wait([runVector(), runStructured()]);
    } else {
      await runVector();
      if (vectorRows == null) await runStructured();
    }

    // A keyed query the classifier could not map has nothing to filter on, so
    // an empty vector result (nothing above the similarity floor) would leave
    // the user with nothing. Only for that case, an empty result is treated
    // like a failure and the existing discover set answers instead.
    final discoverFallback = useVector &&
        classification.isUnmappable &&
        vectorRows != null &&
        vectorRows!.isEmpty;
    if (discoverFallback) await runStructured();

    final vector = vectorRows;
    final structured = structuredRows;
    if (vector == null && structured == null) {
      throw WalkinSearchException(structuredError ?? vectorError ?? 'no result');
    }

    if (discoverFallback) {
      if (structured == null) {
        throw WalkinSearchException(structuredError ?? 'discover unavailable');
      }
      return WalkinSearchResponse(
        matches: WalkinRanker.capPerCuisine(
          structured.map(WalkinMatch.unranked).toList(),
          WalkinRanker.defaultMaxPerCuisine,
          limit: limit,
        ),
        discoverFallback: true,
      );
    }

    final merged = _merge(structured ?? const [], vector ?? const [], classification);
    final matches = WalkinRanker.rank(
      merged,
      classification,
      triedCuisines: triedCuisines,
      localRecency: localRecency,
      now: now,
      limit: limit,
    );
    return WalkinSearchResponse(
      matches: matches,
      usedVector: vector != null,
      vectorFellBack: useVector && vector == null,
    );
  }

  /// Curated, unfiltered Walk-in selection, capped per cuisine.
  Future<List<WalkinMatch>> discover({int limit = 20}) async {
    final rows = await _client
        .sqlDiscover(limit: limit * 3)
        .timeout(_timeout);
    final matches = rows.map(WalkinMatch.unranked).toList();
    return WalkinRanker.capPerCuisine(
      matches,
      WalkinRanker.defaultMaxPerCuisine,
      limit: limit,
    );
  }

  /// Structured layer. Vibe queries with nothing to filter on fall back to the
  /// discovery set. The raw query text is deliberately not sent: SQL treats it
  /// as a dish-name match, so a sentence such as "it's raining out" would
  /// match no name and empty the result set.
  Future<List<RagQueryResult>> _structured(
    OmniQueryClassification c,
    int pool,
  ) {
    if (c.isUnmappable) return _client.sqlDiscover(limit: pool);
    return _client.sqlFilter(
      cuisine: c.cuisinesForFilter,
      course: c.detectedCourse,
      ingredient: c.detectedIngredient,
      maxTimeMinutes: c.maxTimeMinutes,
      wantsUntried: c.wantsUntried,
      limit: pool,
      preferredCourses: c.preferredCourses,
      prefersLongProject: c.prefersLongProject,
      excludeCuisines: c.excludedCuisineNames,
    );
  }

  String? _singleCuisine(OmniQueryClassification c) {
    final cuisines = c.cuisinesForFilter;
    return cuisines != null && cuisines.length == 1 ? cuisines.first : null;
  }

  /// Unions structured rows with vector rows that pass the gate. A row found
  /// by both keeps its structured fields and takes the vector similarity.
  List<RagQueryResult> _merge(
    List<RagQueryResult> structured,
    List<RagQueryResult> vector,
    OmniQueryClassification c,
  ) {
    final byKey = <String, RagQueryResult>{
      for (final s in structured) WalkinRanker.keyOf(s): s,
    };
    for (final v in vector) {
      if (!WalkinGate.passes(v, c)) continue;
      final key = WalkinRanker.keyOf(v);
      final existing = byKey[key];
      byKey[key] = existing == null
          ? v
          : existing.copyWith(
              similarityScore: v.similarityScore,
              source: RagMatchSource.vector,
            );
    }
    return byKey.values.toList();
  }

  /// Returns the [limit] most semantically relevant results for [query],
  /// ranked by similarity score descending.
  Future<List<RagQueryResult>> query(
    String query, {
    int limit = 10,
    String? cuisine,
    String? course,
  }) {
    return _client.query(query, limit: limit, cuisine: cuisine, course: course);
  }

  /// Queries the Walk-in corpus using SQL filters, with no vector embedding
  /// required. Suitable when no BYOK AI key is active.
  Future<List<RagQueryResult>> sqlFilter({
    String? query,
    List<String>? cuisine,
    String? region,
    String? course,
    String? ingredient,
    int? maxTimeMinutes,
    bool wantsUntried = false,
    int limit = 20,
    List<String>? preferredCourses,
    bool prefersLongProject = false,
    List<String>? excludeCuisines,
  }) {
    return _client.sqlFilter(
      query: query,
      cuisine: cuisine,
      region: region,
      course: course,
      ingredient: ingredient,
      maxTimeMinutes: maxTimeMinutes,
      wantsUntried: wantsUntried,
      limit: limit,
      preferredCourses: preferredCourses,
      prefersLongProject: prefersLongProject,
      excludeCuisines: excludeCuisines,
    );
  }

  /// Queries the Walk-in corpus for a curated discovery set with no filters.
  Future<List<RagQueryResult>> sqlDiscover({int limit = 20}) {
    return _client.sqlDiscover(limit: limit);
  }
}

/// Availability gate for Memoix-powered features.
///
/// Returns false until the live backend is ready.
final memoixAvailableProvider = Provider<bool>((ref) => false);

/// Provider for [RagRetrievalService].
///
/// Uses [SupabaseRetrievalClient] when both CLOUDFLARE_WORKER_URL and
/// CLOUDFLARE_WORKER_SECRET are present in the environment; otherwise falls
/// back to [StubRetrievalClient] silently.
final ragRetrievalServiceProvider = Provider<RagRetrievalService>((ref) {
  final workerUrl = dotenv.maybeGet('CLOUDFLARE_WORKER_URL');
  final workerSecret = dotenv.maybeGet('CLOUDFLARE_WORKER_SECRET');

  if (workerUrl != null &&
      workerUrl.isNotEmpty &&
      workerSecret != null &&
      workerSecret.isNotEmpty) {
    return RagRetrievalService(
      SupabaseRetrievalClient(
        Supabase.instance.client,
        workerUrl,
        workerSecret,
      ),
    );
  }

  return RagRetrievalService(const StubRetrievalClient());
});
