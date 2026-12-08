import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../../import/ai/ai_http_utils.dart';
import '../../import/ai/ai_provider.dart';
import 'ai_key_storage.dart';

/// How long a cached live model list is trusted before it is refetched.
const Duration kAiModelCacheTtl = Duration(days: 7);

/// Timeout for a model-list request (AGENTS.md: 10 seconds max).
const Duration kAiModelFetchTimeout = Duration(seconds: 10);

/// Where an [AiModelList] came from.
enum AiModelListSource {
  /// Fetched from the provider just now.
  live,

  /// A previously fetched live list read from SharedPreferences.
  cached,

  /// The hardcoded offline list in `aiProviderModels`. Not a live list.
  fallback,
}

/// Why a model-list fetch failed. Never carries the key or a raw exception.
enum AiModelFetchFailure { invalidKey, network, other }

class AiModelFetchException implements Exception {
  final AiModelFetchFailure failure;
  final int? statusCode;

  const AiModelFetchException(this.failure, {this.statusCode});

  // Deliberately terse: never include the request URI (Gemini carries the
  // key in the query string).
  @override
  String toString() => 'AiModelFetchException(${failure.name}, $statusCode)';
}

class AiModelList {
  final AiProvider provider;
  final List<String> models;
  final AiModelListSource source;

  /// When [models] were fetched from the provider. `null` for the fallback.
  final DateTime? fetchedAt;

  /// Set when a refresh was attempted and failed, even if a cached or
  /// fallback list is being shown instead.
  final AiModelFetchFailure? failure;

  const AiModelList({
    required this.provider,
    required this.models,
    required this.source,
    this.fetchedAt,
    this.failure,
  });

  bool get isFallback => source == AiModelListSource.fallback;

  AiModelList withFailure(AiModelFetchFailure failure) => AiModelList(
        provider: provider,
        models: models,
        source: source,
        fetchedAt: fetchedAt,
        failure: failure,
      );
}

/// The model to send to the provider, and whether the stored choice is gone.
class AiModelResolution {
  final String model;

  /// True when the user's stored model is not in the live list. The stored
  /// choice is kept; [model] is the first live model instead.
  final bool selectedUnavailable;

  const AiModelResolution(this.model, {this.selectedUnavailable = false});
}

/// Resolves the model for an actual call.
///
/// * No stored choice: first model of [list].
/// * Stored choice present in [list]: that choice.
/// * Stored choice missing from a live or cached [list]: first model of
///   [list], flagged unavailable.
/// * Stored choice that rejects temperature 0 (see [rejectsTemperatureZero]):
///   treated as unavailable whatever the list source, since Memoix never
///   sends another temperature.
/// * [list] is the offline fallback: any other stored choice is used as-is,
///   since absence from a hardcoded list proves nothing.
///
/// The returned model is empty when [list] has no usable model.
AiModelResolution resolveAiModel({
  required String? selectedModel,
  required AiModelList list,
}) {
  final first = list.models.isEmpty ? '' : list.models.first;
  if (selectedModel == null) return AiModelResolution(first);
  if (rejectsTemperatureZero(list.provider, selectedModel)) {
    return AiModelResolution(first, selectedUnavailable: true);
  }
  if (list.isFallback || list.models.contains(selectedModel)) {
    return AiModelResolution(selectedModel);
  }
  return AiModelResolution(first, selectedUnavailable: true);
}

// ---------------------------------------------------------------------------
// Parsing and filtering
// ---------------------------------------------------------------------------

/// OpenAI reasoning models (o-series and GPT-5-class, including suffixed
/// variants such as gpt-5-mini, gpt-5.1 and gpt-5-chat-latest) only accept
/// temperature 1. Memoix always sends temperature 0 for deterministic recipe
/// JSON and never retries with another value, so these ids are excluded.
///
/// /v1/models does not say which models take temperature 0, so this is
/// decided from the id alone. Keep this a short prefix rule.
final RegExp _openAiReasoning = RegExp(r'^(o1|o3|o4|gpt-5)');

/// OpenAI families checked to accept temperature 0, a system prompt and
/// json_object output via /v1/chat/completions. A new family (e.g. gpt-6) is
/// not offered until it is added here after being checked, so a future
/// reasoning family cannot slip through the prefix rule above unnoticed.
final RegExp _openAiVerifiedFamilies = RegExp(r'^(gpt-3\.5|gpt-4)');

/// Other ids that are never callable for recipe JSON work (text in, JSON out,
/// system prompt) via chat completions.
final RegExp _openAiExcluded = RegExp(
  r'embed|whisper|tts|audio|realtime|image|transcribe|moderation|search|'
  r'codex|instruct|davinci|babbage|deep-research|computer-use|sora|oss|'
  r'-pro(-|$)',
);

final RegExp _claudeLegacy = RegExp(r'^claude-(instant|v1|1|2)([.-]|$)');

/// Claude models that reject `temperature` with a 400 on /v1/messages.
///
/// Checked against Anthropic's migration guides: Claude Opus 5.5 ("Omit
/// temperature, top_p, and top_k"), Claude Sonnet 5.5 (sampling parameters
/// "return a 400 error") and Claude Haiku 5.5 ("Remove temperature, top_p,
/// and top_k from your requests"). Older Sonnet, Haiku and Opus models are
/// not listed in those guides as rejecting it and are not filtered.
final RegExp _claudeNoTemperature = RegExp(r'^claude-(opus|sonnet|haiku)-5-5');

/// Gemini: no model is filtered on temperature grounds.
///
/// Gemini 2.5 Flash and Pro accept temperature 0 with responseMimeType
/// application/json. Google's Gemini 3.6 Flash / 3.5 Flash-Lite guide says
/// temperature, top_p and top_k are deprecated and "ignored", with an HTTP 400
/// only promised for "future model generations"; no model is documented as
/// rejecting them today. Those models still work, though temperature 0 may
/// not be honoured. Add a model here only with a cited API error or doc.
final RegExp _geminiExcluded = RegExp(
  r'embed|aqa|tts|image|live|audio|computer-use|robotics',
);

/// Whether [id] is known to reject the temperature 0 Memoix always sends.
///
/// Used to keep such models out of the selectable lists and to treat a
/// stored choice of one as unavailable.
bool rejectsTemperatureZero(AiProvider provider, String id) {
  switch (provider) {
    case AiProvider.openai:
      return isOpenAiReasoningModel(id);
    case AiProvider.claude:
      return _claudeNoTemperature.hasMatch(id);
    case AiProvider.gemini:
    case AiProvider.memoix:
      return false;
  }
}

/// Whether [id] is an OpenAI reasoning model (o1 / o3 / o4 / gpt-5 prefix).
bool isOpenAiReasoningModel(String id) => _openAiReasoning.hasMatch(id);

/// Parses and filters a provider's model-list response body.
///
/// Returns only ids the provider returned, filtered to models this app can
/// call and sorted newest / most capable first. Throws [FormatException] when
/// the body is not the expected shape.
List<String> parseLiveModels(AiProvider provider, String body) {
  final decoded = jsonDecode(body);
  if (decoded is! Map<String, dynamic>) {
    throw const FormatException('Unexpected model list shape');
  }
  switch (provider) {
    case AiProvider.openai:
      return _filterOpenAi(_entries(decoded, 'data'));
    case AiProvider.claude:
      return _filterClaude(_entries(decoded, 'data'));
    case AiProvider.gemini:
      return _filterGemini(_entries(decoded, 'models'));
    case AiProvider.memoix:
      return const [];
  }
}

List<Map<String, dynamic>> _entries(Map<String, dynamic> body, String key) {
  final raw = body[key];
  if (raw is! List) {
    throw const FormatException('Unexpected model list shape');
  }
  return raw.whereType<Map<String, dynamic>>().toList();
}

int _fallbackIndex(AiProvider provider, String id) {
  final index = (aiProviderModels[provider] ?? const <String>[]).indexOf(id);
  return index < 0 ? 1 << 30 : index;
}

/// Sorts [ids] by [rank] descending, then by the hardcoded order, then id.
List<String> _sorted(
  AiProvider provider,
  Map<String, num> rank,
) {
  final ids = rank.keys.toList();
  ids.sort((a, b) {
    final byRank = rank[b]!.compareTo(rank[a]!);
    if (byRank != 0) return byRank;
    final byFallback =
        _fallbackIndex(provider, a).compareTo(_fallbackIndex(provider, b));
    if (byFallback != 0) return byFallback;
    return a.compareTo(b);
  });
  return ids;
}

List<String> _filterOpenAi(List<Map<String, dynamic>> entries) {
  final rank = <String, num>{};
  for (final entry in entries) {
    final id = entry['id'];
    if (id is! String || !_openAiVerifiedFamilies.hasMatch(id)) continue;
    if (isOpenAiReasoningModel(id) || _openAiExcluded.hasMatch(id)) continue;
    final created = entry['created'];
    rank[id] = created is num ? created : 0;
  }
  return _sorted(AiProvider.openai, rank);
}

List<String> _filterClaude(List<Map<String, dynamic>> entries) {
  final rank = <String, num>{};
  for (final entry in entries) {
    final type = entry['type'];
    if (type != null && type != 'model') continue;
    final id = entry['id'];
    if (id is! String || !id.startsWith('claude-')) continue;
    if (_claudeLegacy.hasMatch(id)) continue;
    if (rejectsTemperatureZero(AiProvider.claude, id)) continue;
    final createdAt = entry['created_at'];
    final parsed = createdAt is String ? DateTime.tryParse(createdAt) : null;
    rank[id] = parsed?.millisecondsSinceEpoch ?? 0;
  }
  return _sorted(AiProvider.claude, rank);
}

List<String> _filterGemini(List<Map<String, dynamic>> entries) {
  final version = RegExp(r'^gemini-(\d+(?:\.\d+)?)');
  final rank = <String, num>{};
  for (final entry in entries) {
    final name = entry['name'];
    if (name is! String) continue;
    final id = name.startsWith('models/') ? name.substring(7) : name;
    if (!id.startsWith('gemini-') || _geminiExcluded.hasMatch(id)) continue;
    final methods = entry['supportedGenerationMethods'];
    if (methods is! List || !methods.contains('generateContent')) continue;
    rank[id] = double.tryParse(version.firstMatch(id)?.group(1) ?? '') ?? 0;
  }
  return _sorted(AiProvider.gemini, rank);
}

// ---------------------------------------------------------------------------
// Fetching
// ---------------------------------------------------------------------------

Uri _modelsUri(AiProvider provider, String apiKey) {
  switch (provider) {
    case AiProvider.openai:
      return Uri.https('api.openai.com', '/v1/models');
    case AiProvider.claude:
      return Uri.https('api.anthropic.com', '/v1/models', {'limit': '1000'});
    case AiProvider.gemini:
      return Uri.https(
        'generativelanguage.googleapis.com',
        '/v1beta/models',
        {'key': apiKey, 'pageSize': '1000'},
      );
    case AiProvider.memoix:
      throw ArgumentError('The hosted provider has no model list');
  }
}

Map<String, String> _modelsHeaders(AiProvider provider, String apiKey) {
  switch (provider) {
    case AiProvider.openai:
      return {'Authorization': 'Bearer $apiKey'};
    case AiProvider.claude:
      return {'x-api-key': apiKey, 'anthropic-version': '2023-06-01'};
    case AiProvider.gemini:
    case AiProvider.memoix:
      return const {};
  }
}

String _providerLabel(AiProvider provider) {
  switch (provider) {
    case AiProvider.openai:
      return 'OpenAI';
    case AiProvider.claude:
      return 'Claude';
    case AiProvider.gemini:
      return 'Gemini';
    case AiProvider.memoix:
      return 'Memoix';
  }
}

/// Fetches and filters the live model list for [provider] using [apiKey].
///
/// Enforces https only, a 10 second timeout, a JSON content-type check and
/// the 10 MB stream-counted response cap. The key is never logged and never
/// included in a thrown error. Throws [AiModelFetchException] on failure.
Future<List<String>> fetchLiveModels(
  AiProvider provider,
  String apiKey, {
  http.Client? client,
}) async {
  final uri = _modelsUri(provider, apiKey);
  if (uri.scheme != 'https') {
    throw const AiModelFetchException(AiModelFetchFailure.other);
  }

  final owned = client == null;
  final httpClient = client ?? http.Client();
  try {
    return await _fetch(httpClient, provider, uri, apiKey)
        .timeout(kAiModelFetchTimeout);
  } on AiModelFetchException {
    rethrow;
  } on FormatException {
    throw const AiModelFetchException(AiModelFetchFailure.other);
  } catch (_) {
    // Timeouts, socket and client errors. The original is dropped on purpose:
    // http's ClientException text includes the request URI (and so the
    // Gemini key).
    throw const AiModelFetchException(AiModelFetchFailure.network);
  } finally {
    if (owned) httpClient.close();
  }
}

Future<List<String>> _fetch(
  http.Client client,
  AiProvider provider,
  Uri uri,
  String apiKey,
) async {
  final request = http.Request('GET', uri)
    ..headers.addAll(_modelsHeaders(provider, apiKey));
  final response = await client.send(request);

  final status = response.statusCode;
  if (status != 200) {
    // Gemini reports a bad key as 400 (API_KEY_INVALID).
    final invalidKey = status == 401 ||
        status == 403 ||
        (provider == AiProvider.gemini && status == 400);
    throw AiModelFetchException(
      invalidKey ? AiModelFetchFailure.invalidKey : AiModelFetchFailure.other,
      statusCode: status,
    );
  }

  final contentType = (response.headers['content-type'] ?? '').toLowerCase();
  if (!contentType.contains('json')) {
    throw AiModelFetchException(
      AiModelFetchFailure.other,
      statusCode: status,
    );
  }

  final body = await readAiResponse(response, _providerLabel(provider));
  return parseLiveModels(provider, body);
}

// ---------------------------------------------------------------------------
// Catalog (cache + fallback)
// ---------------------------------------------------------------------------

/// Per-provider model lists: live fetch, 7 day SharedPreferences cache, and
/// the hardcoded offline fallback.
class AiModelCatalog {
  AiModelCatalog({
    Future<String?> Function(AiProvider provider)? readKey,
    http.Client Function()? clientFactory,
    DateTime Function()? now,
  })  : _readKey = readKey ?? AiKeyStorage.getToken,
        _clientFactory = clientFactory,
        _now = now ?? DateTime.now;

  final Future<String?> Function(AiProvider provider) _readKey;
  final http.Client Function()? _clientFactory;
  final DateTime Function() _now;

  static const _cachePrefix = 'ai_model_cache_';

  static String _cacheKey(AiProvider provider) =>
      '$_cachePrefix${provider.name}';

  /// Returns the best available list for [provider].
  ///
  /// A fresh cache is returned without touching the network. Otherwise the
  /// live list is fetched with the stored key. If that fails, the cache is
  /// reused (even if expired); with no cache, the hardcoded fallback is
  /// returned. A failed fetch is reported through [AiModelList.failure].
  Future<AiModelList> load(
    AiProvider provider, {
    bool forceRefresh = false,
  }) async {
    final fallback = _fallback(provider);
    if (provider == AiProvider.memoix) return fallback;

    final prefs = await SharedPreferences.getInstance();
    final cached = _readCache(prefs, provider);
    if (!forceRefresh && cached != null && !_isExpired(cached)) return cached;

    final key = await _readKey(provider);
    if (key == null || key.isEmpty) return cached ?? fallback;

    final client = _clientFactory?.call();
    try {
      final models = await fetchLiveModels(provider, key, client: client);
      if (models.isEmpty) {
        throw const AiModelFetchException(AiModelFetchFailure.other);
      }
      final fetchedAt = _now();
      try {
        await prefs.setString(
          _cacheKey(provider),
          jsonEncode({
            'fetchedAt': fetchedAt.toUtc().toIso8601String(),
            'models': models,
          }),
        );
      } catch (_) {
        // A failed cache write must not discard a good live list.
      }
      return AiModelList(
        provider: provider,
        models: models,
        source: AiModelListSource.live,
        fetchedAt: fetchedAt,
      );
    } on AiModelFetchException catch (e) {
      return (cached ?? fallback).withFailure(e.failure);
    } finally {
      client?.close();
    }
  }

  /// Drops the cached list, e.g. when the key is replaced or removed, since
  /// a different key may be entitled to different models.
  Future<void> clearCache(AiProvider provider) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_cacheKey(provider));
  }

  AiModelList _fallback(AiProvider provider) => AiModelList(
        provider: provider,
        models: List.unmodifiable(
          (aiProviderModels[provider] ?? const <String>[])
              .where((id) => _isCallable(provider, id)),
        ),
        source: AiModelListSource.fallback,
      );

  /// Re-applies the temperature rules to stored or hardcoded ids, so a list
  /// cached by an earlier version never offers a reasoning model.
  static bool _isCallable(AiProvider provider, String id) {
    if (rejectsTemperatureZero(provider, id)) return false;
    return provider != AiProvider.openai || _openAiVerifiedFamilies.hasMatch(id);
  }

  bool _isExpired(AiModelList cached) {
    final age = _now().difference(cached.fetchedAt!);
    return age.isNegative || age >= kAiModelCacheTtl;
  }

  AiModelList? _readCache(SharedPreferences prefs, AiProvider provider) {
    final raw = prefs.getString(_cacheKey(provider));
    if (raw == null) return null;
    try {
      final json = jsonDecode(raw) as Map<String, dynamic>;
      final fetchedAt = DateTime.parse(json['fetchedAt'] as String);
      final models = (json['models'] as List)
          .cast<String>()
          .where((id) => _isCallable(provider, id))
          .toList();
      if (models.isEmpty) return null;
      return AiModelList(
        provider: provider,
        models: List.unmodifiable(models),
        source: AiModelListSource.cached,
        fetchedAt: fetchedAt,
      );
    } catch (_) {
      return null;
    }
  }
}
