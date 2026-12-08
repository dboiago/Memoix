import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../ai_provider_config.dart';
import '../ai_settings.dart';
import '../ai_settings_provider.dart';
import '../ai_models_provider.dart';
import '../models/ai_response.dart';
import '../../import/ai/ai_provider.dart';
import '../../import/ai/ai_recipe_importer.dart';
import '../../import/ai/memoix_client.dart';
import '../../import/ai/openai_client.dart';
import '../../import/ai/claude_client.dart';
import '../../import/ai/gemini_client.dart';
import 'ai_key_storage.dart';
import 'ai_model_catalog.dart';
import 'ai_service.dart';

/// Timeout for a single AI request.
const _requestTimeout = Duration(seconds: 60);

/// Concrete [AiService] backed by the three provider clients.
///
/// * Reads the API key from [AiKeyStorage] at call time.
/// * Never stores credentials in memory beyond the request scope.
/// * Maps all failure modes to [AiResponse.error].
class MemoixAiService implements AiService {
  final AiSettings _settings;
  final AiModelCatalog _catalog;
  final Future<String?> Function(AiProvider provider) _readKey;

  MemoixAiService(
    this._settings, {
    AiModelCatalog? catalog,
    Future<String?> Function(AiProvider provider)? readKey,
  })  : _catalog = catalog ?? AiModelCatalog(),
        _readKey = readKey ?? AiKeyStorage.getToken;

  /// The model sent to [provider]: the stored choice when the provider still
  /// offers it, otherwise the first model of the live / cached list.
  ///
  /// A stored choice that is no longer offered is left untouched in settings;
  /// the Settings → Agents dropdown flags it so the user can pick another.
  /// With only the hardcoded fallback list available the stored choice is
  /// used as-is. The clients have no default model of their own. Returns an
  /// empty string when no usable model exists for the provider.
  Future<String> effectiveModel(AiProvider provider) async {
    final selected = _settings.configFor(provider).selectedModel;
    if (provider == AiProvider.memoix) return selected ?? '';
    final list = await _catalog.load(provider);
    return resolveAiModel(selectedModel: selected, list: list).model;
  }

  @override
  Future<AiResponse> sendMessage(AiRequest request) async {
    // When useMemoixHosted is true, inject a virtual memoix config so it can
    // be selected even without a stored key.
    var active = _settings.activeProviders;
    if (_settings.useMemoixHosted &&
        !active.any((c) => c.provider == AiProvider.memoix)) {
      active = [
        const AiProviderConfig(provider: AiProvider.memoix, enabled: true),
        ...active,
      ];
    }

    // No providers enabled + configured → hard stop
    if (active.isEmpty) {
      return const AiResponse.error(
        'No AI providers are enabled. Enable one in Settings → Agents.',
        AiErrorType.disabled,
      );
    }

    // Resolve which provider to use (respects enabled state)
    final provider = request.provider ?? _selectProvider(request, active);

    // When useMemoixHosted is true and memoix was selected, skip key lookup —
    // the hosted endpoint does not require a user-supplied API key.
    final String apiKey;
    if (provider == AiProvider.memoix && _settings.useMemoixHosted) {
      apiKey = '';
    } else {
      final storedKey = await _readKey(provider);
      if (storedKey == null || storedKey.isEmpty) {
        return AiResponse.error(
          'No API key set for ${_providerLabel(provider)}. '
          'Add one in Settings → Agents.',
          AiErrorType.noToken,
        );
      }
      apiKey = storedKey;
    }

    var model = '';
    var systemPrompt = '';
    try {
      systemPrompt =
          request.systemPrompt ?? AiRecipeImporter.buildSystemPrompt();
      model = await effectiveModel(provider);
      if (model.isEmpty && provider != AiProvider.memoix) {
        return AiResponse.error(
          'No usable model is available for ${_providerLabel(provider)}. '
          'Open Settings → Agents and refresh the model list.',
          AiErrorType.unknown,
        );
      }

      final temperature = request.temperature ?? 0.0;
      final json = await _callProvider(
        provider: provider,
        apiKey: apiKey,
        model: model,
        systemPrompt: systemPrompt,
        request: request,
        temperature: temperature,
      );
      return AiResponse.success(json);
    } on Exception catch (e) {
      // The sampling policy missed this model: it rejected `temperature`.
      // Retry exactly once with every sampling parameter omitted, for this
      // call only. Nothing is persisted and the stored model is untouched.
      if (provider != AiProvider.memoix && isTemperatureRejection(e)) {
        return _retryWithoutSampling(
          request,
          provider,
          apiKey,
          model,
          systemPrompt,
        );
      }
      return _failureResponse(e, provider);
    }
  }

  /// Maps a failed call to its user-facing response: timeout, no internet,
  /// or the classified API error.
  AiResponse _failureResponse(Exception e, AiProvider provider) {
    if (e is TimeoutException) {
      return const AiResponse.error(
        'The request timed out. Try again or choose a different provider.',
        AiErrorType.timeout,
      );
    }
    if (e is SocketException) {
      return const AiResponse.error(
        'No internet connection. Check your network and try again.',
        AiErrorType.noInternet,
      );
    }
    return classifyError(e, provider);
  }

  /// The single retry after a temperature rejection. If it fails, that
  /// failure is classified on its own merits: only another temperature /
  /// unsupported-parameter 400 produces the "failed even without temperature"
  /// message; a network drop, 429, 503, 401 and so on keep their own messages.
  Future<AiResponse> _retryWithoutSampling(
    AiRequest request,
    AiProvider provider,
    String apiKey,
    String model,
    String systemPrompt,
  ) async {
    try {
      final json = await _callProvider(
        provider: provider,
        apiKey: apiKey,
        model: model,
        systemPrompt: systemPrompt,
        request: request,
        temperature: request.temperature ?? 0.0,
        omitSampling: true,
      );
      return AiResponse.success(json);
    } on Exception catch (e) {
      return _failureResponse(e, provider);
    }
  }

  Future<Map<String, dynamic>> _callProvider({
    required AiProvider provider,
    required String apiKey,
    required String model,
    required String systemPrompt,
    required AiRequest request,
    required double temperature,
    bool omitSampling = false,
  }) {
    switch (provider) {
      case AiProvider.memoix:
        return MemoixClient(apiKey, model: model)
            .analyzeRecipe(
              systemPrompt: systemPrompt,
              text: request.text,
              imageBytes: request.imageBytes,
              temperature: temperature,
            )
            .timeout(_requestTimeout);
      case AiProvider.openai:
        return OpenAiClient(apiKey, model: model)
            .analyzeRecipe(
              systemPrompt: systemPrompt,
              text: request.text,
              imageBytes: request.imageBytes,
              temperature: temperature,
              omitSampling: omitSampling,
            )
            .timeout(_requestTimeout);
      case AiProvider.claude:
        return ClaudeClient(apiKey, model: model)
            .analyzeRecipe(
              systemPrompt: systemPrompt,
              text: request.text,
              imageBytes: request.imageBytes,
              temperature: temperature,
              omitSampling: omitSampling,
            )
            .timeout(_requestTimeout);
      case AiProvider.gemini:
        return GeminiClient(apiKey, model: model)
            .analyzeRecipe(
              systemPrompt: systemPrompt,
              text: request.text,
              imageBytes: request.imageBytes,
              temperature: temperature,
              omitSampling: omitSampling,
            )
            .timeout(_requestTimeout);
    }
  }

  /// Whether [e] is an HTTP 400 that rejects a sampling parameter: it names
  /// temperature, an unsupported parameter, or an unsupported value. Other
  /// statuses (401, 403, 404, 429, 503, ...) never qualify.
  @visibleForTesting
  static bool isTemperatureRejection(Object e) {
    final msg = e.toString().toLowerCase();
    final status = RegExp(r'error \((\d{3})\)').firstMatch(msg)?.group(1);
    final is400 = status != null
        ? status == '400'
        : msg.contains('400') || msg.contains('invalid_argument');
    return is400 &&
        RegExp(r'temperature|unsupported[ _]parameter|unsupported[ _]value')
            .hasMatch(msg);
  }

  /// Resolve which provider to use.
  ///
  /// Rules (in order):
  /// 1. If auto-select is **off** and the preferred provider is active → use it.
  /// 2. If auto-select is **off** but preferred provider is NOT active →
  ///    fall back to whatever IS active (first match).
  /// 3. If auto-select is **on** → pick the best active provider for the
  ///    request type (vision → Claude, text → OpenAI) but only from the
  ///    active list. If the ideal choice is not active, use the first active.
  AiProvider _selectProvider(
    AiRequest request,
    List<AiProviderConfig> active,
  ) {
    final activeIds = active.map((c) => c.provider).toSet();

    // ── Manual preferred provider ──
    if (!_settings.autoSelectProvider) {
      final preferred = _settings.preferredProvider;
      if (preferred != null && activeIds.contains(preferred)) {
        return preferred;
      }
      // Preferred not active – fall back to first active
      return active.first.provider;
    }

    // ── Auto-select: pick best match from active providers ──
    // When useMemoixHosted is true, memoix is always tried first.
    if (_settings.useMemoixHosted && activeIds.contains(AiProvider.memoix)) {
      return AiProvider.memoix;
    }
    if (request.imageBytes != null) {
      // Vision: prefer Claude > Gemini > OpenAI
      for (final ideal in [AiProvider.claude, AiProvider.gemini, AiProvider.openai]) {
        if (activeIds.contains(ideal)) return ideal;
      }
    } else {
      // Text: prefer OpenAI > Claude > Gemini
      for (final ideal in [AiProvider.openai, AiProvider.claude, AiProvider.gemini]) {
        if (activeIds.contains(ideal)) return ideal;
      }
    }

    // Should never reach here (active is non-empty), but safe fallback
    return active.first.provider;
  }

  /// Turn an opaque [Exception] from a client into a typed [AiResponse].
  @visibleForTesting
  AiResponse classifyError(Exception e, AiProvider provider) {
    final raw = e.toString();
    final msg = raw.toLowerCase();
    final label = _providerLabel(provider);
    // The raw string to hand to the copy button—strips the Dart "Exception: " prefix.
    final rawForClipboard = raw.replaceFirst('Exception: ', '');

    if (msg.contains('404') || msg.contains('not found') || msg.contains('does not exist')) {
      return AiResponse.error(
        'Model not available for your $label key. '
        'Choose a different model in Settings → Agents.',
        AiErrorType.invalidToken,
        rawError: rawForClipboard,
      );
    }
    if (msg.contains('401') || msg.contains('unauthorized')) {
      return AiResponse.error(
        'Invalid API key for $label. '
        'Check or replace it in Settings → Agents.',
        AiErrorType.invalidToken,
        rawError: rawForClipboard,
      );
    }
    if (msg.contains('403') || msg.contains('forbidden')) {
      return AiResponse.error(
        'Access denied by $label. '
        'Your key may lack the required permissions.',
        AiErrorType.invalidToken,
        rawError: rawForClipboard,
      );
    }
    // A 400 that names temperature (or an unsupported parameter / value).
    // The one-time retry has already omitted every sampling parameter by the
    // time this is shown, so the message must not blame temperature.
    if (isTemperatureRejection(e)) {
      return AiResponse.error(
        'This model was unable to handle the request.'
        'Choose a different model in Settings → Agents.',
        AiErrorType.invalidToken,
        rawError: rawForClipboard,
      );
    }
    // 400 can indicate an invalid API key (Gemini: API_KEY_INVALID),
    // an unsupported model, or a malformed request body.
    if (msg.contains('400') ||
        msg.contains('api_key_invalid') ||
        msg.contains('invalid_argument')) {
      return AiResponse.error(
        'Request rejected by $label (400). '
        'Your API key may be invalid or the model may not support this '
        'request type. Check your key in Settings → Agents.',
        AiErrorType.invalidToken,
        rawError: rawForClipboard,
      );
    }
    // Use specific terms to avoid false-positives — the word "generate"
    // (as in "GenerateContent") contains the substring "rate" and would
    // mis-fire here if we used msg.contains('rate').
    if (msg.contains('429') ||
        msg.contains('resource_exhausted') ||
        msg.contains('rate_limit') ||
        msg.contains('quota')) {
      return AiResponse.error(
        '$label is rate-limited. Wait a moment and try again.',
        AiErrorType.rateLimited,
        rawError: rawForClipboard,
      );
    }
    if (msg.contains('503') ||
        msg.contains('unavailable') ||
        msg.contains('overloaded')) {
      final apiMsg = _extractApiMessage(raw);
      return AiResponse.error(
        apiMsg != null
            ? '$label (503): $apiMsg'
            : '$label is temporarily unavailable. Try again in a moment.',
        AiErrorType.unknown,
        rawError: rawForClipboard,
      );
    }
    if (msg.contains('formatexception') || msg.contains('unexpected')) {
      return AiResponse.error(
        'The AI returned an unreadable response. Try again.',
        AiErrorType.malformedResponse,
        rawError: rawForClipboard,
      );
    }
    // Generic fallback: try to surface the API's own message rather than
    // dumping raw JSON at the user.
    final apiMsg = _extractApiMessage(raw);
    final statusMatch = RegExp(r'\((\d{3})\)').firstMatch(raw);
    final status = statusMatch?.group(1);
    return AiResponse.error(
      apiMsg != null
          ? '$label error${status != null ? ' ($status)' : ''}: $apiMsg'
          : 'Unexpected error from $label. Tap the copy icon for details.',
      AiErrorType.unknown,
      rawError: rawForClipboard,
    );
  }

  /// Extract the human-readable message from a raw API error body.
  ///
  /// Handles the JSON shapes used by Gemini, OpenAI, and Claude—all of which
  /// nest the user-facing message under `error.message`.
  /// Returns `null` if the body cannot be parsed.
  static String? _extractApiMessage(String exceptionStr) {
    final jsonStart = exceptionStr.indexOf('{');
    if (jsonStart == -1) return null;
    try {
      final decoded =
          jsonDecode(exceptionStr.substring(jsonStart)) as Map<String, dynamic>;
      final error = decoded['error'];
      if (error is Map) {
        final message = error['message'] as String?;
        if (message != null && message.trim().isNotEmpty) return message.trim();
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  static String _providerLabel(AiProvider p) {
    switch (p) {
      case AiProvider.memoix:
        return 'Memoix';
      case AiProvider.openai:
        return 'OpenAI';
      case AiProvider.claude:
        return 'Claude';
      case AiProvider.gemini:
        return 'Gemini';
    }
  }
}

/// Riverpod provider for the AI service, rebuilt whenever settings change.
final aiServiceProvider = Provider<AiService>((ref) {
  final settings = ref.watch(aiSettingsProvider);
  return MemoixAiService(settings, catalog: ref.watch(aiModelCatalogProvider));
});
