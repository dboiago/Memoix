import 'dart:math' as math;

import '../models/local_recency.dart';
import '../models/rag_query_result.dart';
import 'omni_query_classifier.dart';

/// A Walk-in result together with the known facts that explain why it matched.
///
/// [matchReasons] is built only from fields present on the result and from the
/// query itself. It never describes pantry state or history that was not
/// supplied, and it never contains local cooking history, so it is safe to
/// include in a reason-line prompt.
class WalkinMatch {
  final RagQueryResult result;
  final double score;
  final List<String> matchReasons;

  /// The user's own history for this recipe, joined on the device. Null when
  /// the user has no matching saved recipe. LOCAL ONLY: display on screen,
  /// never send it anywhere.
  final LocalRecency? localRecency;

  /// Reasons derived from [localRecency]. LOCAL ONLY: shown on screen, never
  /// sent to Supabase or included in an AI prompt.
  final List<String> localReasons;

  const WalkinMatch({
    required this.result,
    required this.score,
    required this.matchReasons,
    this.localRecency,
    this.localReasons = const [],
  });

  /// Wraps a result that was not ranked against a query (the unfiltered
  /// discovery set).
  factory WalkinMatch.unranked(RagQueryResult result) => WalkinMatch(
        result: result,
        score: 0,
        matchReasons: const ['unfiltered selection'],
      );
}

/// Structured hard-filter gate. A result that fails any filter named in the
/// query is never returned, whatever its vector similarity.
class WalkinGate {
  WalkinGate._();

  static const Map<String, String> _courseAliases = {
    'soups': 'soup',
    'pizza': 'pizzas',
    'sandwich': 'sandwiches',
    'dessert': 'desserts',
    'salads': 'salad',
    'side': 'sides',
    'bread': 'breads',
    'drink': 'drinks',
    'app': 'apps',
  };

  /// Lowercases [course] and folds singular/plural slug variants together.
  static String normalizeCourse(String? course) {
    final c = (course ?? '').trim().toLowerCase();
    return _courseAliases[c] ?? c;
  }

  /// True when [r] satisfies every hard filter in [c]. A recipe with no
  /// stated time is not treated as violating a time ceiling; it is ranked
  /// down instead.
  static bool passes(RagQueryResult r, OmniQueryClassification c) {
    final cuisines = c.detectedCuisines;
    if (cuisines != null && cuisines.isNotEmpty) {
      final own = r.cuisine?.trim().toLowerCase();
      if (own == null || !cuisines.any((x) => x.toLowerCase() == own)) {
        return false;
      }
    }

    final course = c.detectedCourse;
    if (course != null &&
        normalizeCourse(r.courseLabel) != normalizeCourse(course)) {
      return false;
    }

    final ingredient = c.detectedIngredient?.toLowerCase();
    if (ingredient != null &&
        !r.ingredientNames.any((n) => n.toLowerCase().contains(ingredient))) {
      return false;
    }

    final maxTime = c.maxTimeMinutes;
    final mins = r.timeMinutes;
    if (maxTime != null && mins != null && mins > maxTime) return false;

    if (cuisineMatchesTerm(r.cuisine, c.excludeCuisine)) return false;

    return true;
  }
}

/// Ranks gated Walk-in candidates and applies per-cuisine diversity.
///
/// Weights are named so the effect of each signal is visible in one place.
/// Long-project and forgotten weights deliberately exceed the base weight so
/// that when the query asks for them they dominate vector similarity.
class WalkinRanker {
  WalkinRanker._();

  /// Most results from one cuisine in a single response, applied when the
  /// query does not name a cuisine.
  static const int defaultMaxPerCuisine = 3;

  /// A long-project query ranks recipes at or above this many minutes first.
  static const int longProjectMinMinutes = 60;

  /// Minimum local cookCount for the forgotten signal. A low cookCount never
  /// ranks up.
  static const int forgottenMinCookCount = 3;

  /// Minimum days since the local lastCookedAt for the forgotten signal.
  static const int forgottenMinDays = 60;

  static const double _baseWeight = 4.0;
  static const double _preferredCourseBoost = 1.0;
  static const double _slowCookedBoost = 1.5;
  static const double _slowTimeBoost = 1.0;
  static const double _quickTimePenalty = 1.0;
  static const double _longProjectBoost = 6.0;
  static const double _longProjectShortPenalty = 4.0;
  static const double _longProjectUnknownPenalty = 2.0;
  static const double _forgottenWeight = 10.0;
  static const double _untriedCuisineBoost = 1.5;
  static const double _mealCourseBoost = 0.5;
  static const double _mealCoursePenalty = 3.0;

  static const List<String> _slowCookedTerms = [
    'braise', 'braising', 'stew', 'slow', 'roast', 'casserole', 'simmer',
  ];

  /// Gates, scores, sorts and diversifies [candidates].
  ///
  /// [triedCuisines] is the lowercased set of cuisines the user has cooked,
  /// taken from local history. It is only consulted when the query signals
  /// novelty, so the user's most-cooked cuisine is never a default.
  ///
  /// [localRecency] is the user's own cooking history keyed by [keyOf], built
  /// with [indexLocalRecency]. It is the only source of recency: the corpus
  /// carries none. A result with no entry has unknown recency, scores 0 on it,
  /// and is never dropped for it.
  static List<WalkinMatch> rank(
    List<RagQueryResult> candidates,
    OmniQueryClassification c, {
    Set<String> triedCuisines = const {},
    Map<String, LocalRecency> localRecency = const {},
    DateTime? now,
    int limit = 10,
    int maxPerCuisine = defaultMaxPerCuisine,
  }) {
    final clock = now ?? DateTime.now();

    final seen = <String>{};
    final gated = <RagQueryResult>[];
    for (final r in candidates) {
      if (!WalkinGate.passes(r, c)) continue;
      if (!seen.add(keyOf(r))) continue;
      gated.add(r);
    }

    // Structured scores are unbounded weighted SQL scores; scale them against
    // the best in this batch so they share a 0..1 base with vector similarity.
    final maxStructured = gated
        .where((r) => r.source == RagMatchSource.structured)
        .fold<double>(0, (m, r) => math.max(m, r.similarityScore));

    final matches = <WalkinMatch>[
      for (final r in gated)
        _score(r, c, maxStructured, triedCuisines, localRecency[keyOf(r)], clock),
    ];
    matches.sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      return byScore != 0 ? byScore : a.result.name.compareTo(b.result.name);
    });

    final named = c.detectedCuisines?.isNotEmpty ?? false;
    return capPerCuisine(
      matches,
      named ? null : maxPerCuisine,
      limit: limit,
    );
  }

  /// Keeps at most [maxPerCuisine] results per cuisine, in rank order, then
  /// truncates to [limit]. A null cap disables the cap. Results with no
  /// cuisine are not grouped.
  static List<WalkinMatch> capPerCuisine(
    List<WalkinMatch> ranked,
    int? maxPerCuisine, {
    required int limit,
  }) {
    final counts = <String, int>{};
    final out = <WalkinMatch>[];
    for (final m in ranked) {
      final cuisine = m.result.cuisine?.trim().toLowerCase();
      if (maxPerCuisine != null && cuisine != null && cuisine.isNotEmpty) {
        final n = counts[cuisine] ?? 0;
        if (n >= maxPerCuisine) continue;
        counts[cuisine] = n + 1;
      }
      out.add(m);
      if (out.length >= limit) break;
    }
    return out;
  }

  static String keyOf(RagQueryResult r) =>
      '${r.name.trim().toLowerCase()}|${WalkinGate.normalizeCourse(r.courseLabel)}';

  /// Builds the [rank] `localRecency` map from the user's saved recipes, keyed
  /// the same way as [keyOf] (name and normalized course). Corpus results carry
  /// no uuid, so name and course is the join key. When two saved recipes share
  /// a key, the one cooked more often wins, then the one cooked most recently.
  static Map<String, LocalRecency> indexLocalRecency(
    Iterable<({String name, String course, LocalRecency recency})> saved,
  ) {
    final map = <String, LocalRecency>{};
    for (final s in saved) {
      final name = s.name.trim().toLowerCase();
      if (name.isEmpty) continue;
      final key = '$name|${WalkinGate.normalizeCourse(s.course)}';
      final existing = map[key];
      if (existing == null || _prefer(s.recency, existing)) map[key] = s.recency;
    }
    return map;
  }

  static bool _prefer(LocalRecency a, LocalRecency b) {
    if (a.cookCount != b.cookCount) return a.cookCount > b.cookCount;
    final al = a.lastCookedAt;
    if (al == null) return false;
    final bl = b.lastCookedAt;
    return bl == null || al.isAfter(bl);
  }

  /// 0..1 where 1 is a high local cookCount and a long gap since the local
  /// lastCookedAt. Zero when there is no local match, the cookCount is low, or
  /// lastCookedAt is unknown.
  static double forgottenFactor(LocalRecency? local, DateTime now) {
    final last = local?.lastCookedAt;
    if (local == null || last == null || local.cookCount < forgottenMinCookCount) {
      return 0;
    }
    final days = now.difference(last).inDays;
    if (days < forgottenMinDays) return 0;
    final cookFactor = math.min(local.cookCount, 10) / 10.0;
    final ageFactor = math.min(days, 180) / 180.0;
    return cookFactor * ageFactor;
  }

  static bool _looksSlowCooked(RagQueryResult r) {
    final haystack = [
      r.name,
      if (r.technique != null) r.technique!,
      ...r.tags,
    ].join(' ').toLowerCase();
    return _slowCookedTerms.any(haystack.contains);
  }

  static WalkinMatch _score(
    RagQueryResult r,
    OmniQueryClassification c,
    double maxStructured,
    Set<String> triedCuisines,
    LocalRecency? local,
    DateTime now,
  ) {
    final double base = (r.source == RagMatchSource.vector
            ? r.similarityScore.clamp(0.0, 1.0)
            : (maxStructured > 0
                ? (r.similarityScore / maxStructured).clamp(0.0, 1.0)
                : 0.0))
        .toDouble();
    double score = base * _baseWeight;
    final reasons = <String>[];
    final localReasons = <String>[];

    final mins = r.timeMinutes;
    final course = WalkinGate.normalizeCourse(r.courseLabel);

    final named = c.detectedCuisines?.isNotEmpty ?? false;
    if (named && r.cuisine != null) reasons.add('cuisine: ${r.cuisine}');

    if (c.detectedCourse != null) {
      reasons.add('course: ${r.courseLabel}');
    } else if (c.preferredCourses
        .map(WalkinGate.normalizeCourse)
        .contains(course)) {
      score += _preferredCourseBoost;
      reasons.add('course: ${r.courseLabel}');
    }

    if (c.maxTimeMinutes != null && mins != null) {
      reasons.add('time: ${r.time}, within ${c.maxTimeMinutes} min');
    }

    if (c.detectedIngredient != null) {
      reasons.add('ingredient: ${c.detectedIngredient}');
    }

    if (c.prefersSlowCooked) {
      if (_looksSlowCooked(r)) {
        score += _slowCookedBoost;
        if (r.technique != null && r.technique!.isNotEmpty) {
          reasons.add('technique: ${r.technique}');
        }
      }
      if (mins != null) {
        if (mins >= 90) {
          score += _slowTimeBoost;
        } else if (mins <= 30) {
          score -= _quickTimePenalty;
        }
      }
    }

    if (c.prefersLongProject) {
      if (mins == null) {
        score -= _longProjectUnknownPenalty;
      } else if (mins >= longProjectMinMinutes) {
        score += _longProjectBoost + math.min(mins, 240) / 240.0;
        reasons.add('time: ${r.time}, suits a long project');
      } else {
        score -= _longProjectShortPenalty;
      }
    }

    if (c.wantsForgotten) {
      final factor = forgottenFactor(local, now);
      if (factor > 0) {
        score += _forgottenWeight * factor;
        final months = now.difference(local!.lastCookedAt!).inDays ~/ 30;
        localReasons.add('cooked ${local.cookCount} times, last $months months ago');
      }
    }

    if (c.wantsUntried) {
      final own = r.cuisine?.trim().toLowerCase();
      if (own != null && own.isNotEmpty && !triedCuisines.contains(own)) {
        score += _untriedCuisineBoost;
        reasons.add('cuisine not yet cooked');
      }
    }

    final mealCourses = mealContextCourses[c.mealContext]
        ?.map(WalkinGate.normalizeCourse)
        .toSet();
    if (mealCourses != null) {
      score += mealCourses.contains(course)
          ? _mealCourseBoost
          : -_mealCoursePenalty;
    }

    final band = r.similarityBand;
    if (band != null) reasons.add('vector match: $band');

    if (reasons.isEmpty && localReasons.isEmpty) reasons.add('general match');

    return WalkinMatch(
      result: r,
      score: score,
      matchReasons: reasons,
      localRecency: local,
      localReasons: localReasons,
    );
  }
}
