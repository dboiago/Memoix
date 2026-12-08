import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:memoix/features/ai/ai_provider_config.dart';
import 'package:memoix/features/ai/ai_settings.dart';
import 'package:memoix/features/ai/models/ai_response.dart';
import 'package:memoix/features/ai/services/ai_model_catalog.dart';
import 'package:memoix/features/ai/services/ai_service.dart';
import 'package:memoix/features/ai/services/memoix_ai_service.dart';
import 'package:memoix/features/import/ai/ai_provider.dart';
import 'package:memoix/features/import/ai/ai_sampling_policy.dart';
import 'package:memoix/features/import/ai/claude_client.dart';
import 'package:memoix/features/import/ai/gemini_client.dart';
import 'package:memoix/features/import/ai/openai_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _jsonHeaders = {'content-type': 'application/json; charset=utf-8'};

String _openAiBody() => jsonEncode({
      'data': [
        {'id': 'gpt-6', 'created': 900},
        {'id': 'gpt-5.5', 'created': 800},
        {'id': 'gpt-5-mini', 'created': 700},
        {'id': 'gpt-5-chat-latest', 'created': 650},
        {'id': 'o4-mini', 'created': 600},
        {'id': 'o3-mini', 'created': 500},
        {'id': 'o1', 'created': 400},
        {'id': 'gpt-4o', 'created': 300},
        {'id': 'gpt-4.1', 'created': 200},
        {'id': 'gpt-4.1-mini', 'created': 200},
        {'id': 'gpt-3.5-turbo', 'created': 100},
        {'id': 'o1-pro', 'created': 950},
        {'id': 'o3-deep-research', 'created': 950},
        {'id': 'text-embedding-3-small', 'created': 400},
        {'id': 'whisper-1', 'created': 400},
        {'id': 'tts-1', 'created': 400},
        {'id': 'gpt-4o-mini-tts', 'created': 400},
        {'id': 'gpt-4o-audio-preview', 'created': 400},
        {'id': 'gpt-4o-realtime-preview', 'created': 400},
        {'id': 'gpt-image-1', 'created': 400},
        {'id': 'dall-e-3', 'created': 400},
        {'id': 'gpt-4o-transcribe', 'created': 400},
        {'id': 'gpt-3.5-turbo-instruct', 'created': 400},
        {'id': 'ft:gpt-4o:acme::abc123', 'created': 400},
      ],
    });

String _claudeBody() => jsonEncode({
      'data': [
        {
          'type': 'model',
          'id': 'claude-3-5-haiku-20241022',
          'created_at': '2024-10-22T00:00:00Z',
        },
        {
          'type': 'model',
          'id': 'claude-opus-4-1-20250805',
          'created_at': '2025-08-05T00:00:00Z',
        },
        {
          'type': 'model',
          'id': 'claude-sonnet-4-20250514',
          'created_at': '2025-05-14T00:00:00Z',
        },
        {
          'type': 'model',
          'id': 'claude-2.1',
          'created_at': '2023-11-21T00:00:00Z',
        },
        {
          'type': 'model',
          'id': 'claude-instant-1.2',
          'created_at': '2023-08-09T00:00:00Z',
        },
      ],
      'has_more': false,
    });

Map<String, dynamic> _gemini(String name, List<String> methods) => {
      'name': 'models/$name',
      'supportedGenerationMethods': methods,
    };

String _geminiBody() => jsonEncode({
      'models': [
        _gemini('gemini-2.0-flash', ['generateContent', 'countTokens']),
        _gemini('gemini-2.5-pro', ['generateContent']),
        _gemini('gemini-2.5-flash', ['generateContent']),
        _gemini('gemini-2.5-flash-lite', ['generateContent']),
        _gemini('gemini-1.5-pro', ['countTokens']),
        _gemini('gemini-embedding-001', ['embedContent']),
        _gemini('text-embedding-004', ['embedContent']),
        _gemini('gemini-2.5-flash-preview-tts', ['generateContent']),
        _gemini('aqa', ['generateAnswer']),
        _gemini('gemma-3-27b-it', ['generateContent']),
      ],
    });

String _bodyFor(AiProvider provider) {
  switch (provider) {
    case AiProvider.openai:
      return _openAiBody();
    case AiProvider.claude:
      return _claudeBody();
    case AiProvider.gemini:
      return _geminiBody();
    case AiProvider.memoix:
      return '{}';
  }
}

http.Client _liveClient(AiProvider provider, {List<http.BaseRequest>? seen}) {
  return MockClient((request) async {
    seen?.add(request);
    return http.Response(_bodyFor(provider), 200, headers: _jsonHeaders);
  });
}

http.Client _failingClient(Object error) =>
    MockClient((_) async => throw error);

/// Runs one successful call through each client with the given model ids and
/// records each request body.
Future<void> _runClients(
  Map<String, Map<String, dynamic>> bodies,
  Map<String, String> models,
) async {
  const inner = '{"a":1}';

  http.Client server(String name, Object okBody) {
    return MockClient((request) async {
      bodies[name] = jsonDecode(request.body) as Map<String, dynamic>;
      return http.Response(jsonEncode(okBody), 200, headers: _jsonHeaders);
    });
  }

  await http.runWithClient(
    () => OpenAiClient('k', model: models['openai']!)
        .analyzeRecipe(systemPrompt: 's', text: 't'),
    () => server('openai', {
      'choices': [
        {
          'message': {'content': inner},
        },
      ],
    }),
  );
  await http.runWithClient(
    () => ClaudeClient('k', model: models['claude']!)
        .analyzeRecipe(systemPrompt: 's', text: 't'),
    () => server('claude', {
      'content': [
        {'text': inner},
      ],
    }),
  );
  await http.runWithClient(
    () => GeminiClient('k', model: models['gemini']!)
        .analyzeRecipe(systemPrompt: 's', text: 't'),
    () => server('gemini', {
      'candidates': [
        {
          'content': {
            'parts': [
              {'text': inner},
            ],
          },
        },
      ],
    }),
  );
}

AiModelCatalog _catalog(
  http.Client Function() client, {
  DateTime Function()? now,
}) {
  return AiModelCatalog(
    readKey: (_) async => 'test-key',
    clientFactory: client,
    now: now,
  );
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('filtering', () {
    test('OpenAI shows every chat family, reasoning ones included', () {
      // Newest first; embeddings, audio, TTS, image, realtime, fine-tune and
      // completion-only ids are dropped. Nothing is dropped on sampling
      // grounds, and gpt-6 appears with no code change.
      expect(
        parseLiveModels(AiProvider.openai, _openAiBody()),
        [
          'gpt-6',
          'gpt-5.5',
          'gpt-5-mini',
          'gpt-5-chat-latest',
          'o4-mini',
          'o3-mini',
          'o1',
          'gpt-4o',
          'gpt-4.1',
          'gpt-4.1-mini',
          'gpt-3.5-turbo',
        ],
      );
    });

    test('Claude keeps messages-API models and drops legacy ids', () {
      expect(
        parseLiveModels(AiProvider.claude, _claudeBody()),
        [
          'claude-opus-4-1-20250805',
          'claude-sonnet-4-20250514',
          'claude-3-5-haiku-20241022',
        ],
      );
    });

    test('Claude shows 5.x models, none dropped on sampling grounds', () {
      final body = jsonEncode({
        'data': [
          for (final id in [
            'claude-sonnet-5',
            'claude-opus-5',
            'claude-sonnet-5-5',
            'claude-opus-5-5',
            'claude-haiku-5-5',
            'claude-sonnet-4-5-20250929',
          ])
            {'type': 'model', 'id': id},
        ],
      });
      expect(parseLiveModels(AiProvider.claude, body), hasLength(6));
    });

    test('Gemini shows 3.5+ models, none dropped on sampling grounds', () {
      final body = jsonEncode({
        'models': [
          _gemini('gemini-3.6-flash', ['generateContent']),
          _gemini('gemini-3.5-flash-lite', ['generateContent']),
          _gemini('gemini-2.5-flash', ['generateContent']),
        ],
      });
      expect(
        parseLiveModels(AiProvider.gemini, body).toSet(),
        {'gemini-3.6-flash', 'gemini-3.5-flash-lite', 'gemini-2.5-flash'},
      );
    });

    test('Gemini keeps only generateContent models', () {
      expect(
        parseLiveModels(AiProvider.gemini, _geminiBody()),
        [
          'gemini-2.5-flash-lite',
          'gemini-2.5-flash',
          'gemini-2.5-pro',
          'gemini-2.0-flash',
        ],
      );
    });

    test('rejects an unexpected response shape', () {
      expect(
        () => parseLiveModels(AiProvider.openai, '{"nope": []}'),
        throwsFormatException,
      );
    });
  });

  group('stale selected model', () {
    const live = AiModelList(
      provider: AiProvider.openai,
      models: ['gpt-4o', 'gpt-4.1'],
      source: AiModelListSource.live,
    );

    test('is flagged unavailable and calls use the first live model', () {
      final resolution =
          resolveAiModel(selectedModel: 'gpt-retired', list: live);
      expect(resolution.model, 'gpt-4o');
      expect(resolution.selectedUnavailable, isTrue);
    });

    test('with no usable model the resolved model is empty', () {
      const empty = AiModelList(
        provider: AiProvider.openai,
        models: [],
        source: AiModelListSource.fallback,
      );
      final resolution = resolveAiModel(selectedModel: null, list: empty);
      expect(resolution.model, isEmpty);
    });

    test('a listed selection is used as-is', () {
      final resolution = resolveAiModel(selectedModel: 'gpt-4.1', list: live);
      expect(resolution.model, 'gpt-4.1');
      expect(resolution.selectedUnavailable, isFalse);
    });

    test('no selection uses the first model', () {
      expect(resolveAiModel(selectedModel: null, list: live).model, 'gpt-4o');
    });

    test('the fallback list never marks a selection unavailable', () {
      final fallback = AiModelList(
        provider: AiProvider.openai,
        models: aiProviderModels[AiProvider.openai]!,
        source: AiModelListSource.fallback,
      );
      final resolution =
          resolveAiModel(selectedModel: 'gpt-custom', list: fallback);
      expect(resolution.model, 'gpt-custom');
      expect(resolution.selectedUnavailable, isFalse);
    });

    test('MemoixAiService sends the first live model and keeps the choice',
        () async {
      const config = AiProviderConfig(
        provider: AiProvider.openai,
        hasKeyStored: true,
        enabled: true,
        selectedModel: 'gpt-retired',
      );
      final service = MemoixAiService(
        const AiSettings(providers: {AiProvider.openai: config}),
        catalog: _catalog(() => _liveClient(AiProvider.openai)),
      );

      expect(await service.effectiveModel(AiProvider.openai), 'gpt-6');
      expect(config.selectedModel, 'gpt-retired');
    });
  });

  group('sampling policy', () {
    test('OpenAI omits temperature for o-series and GPT-5 / GPT-6 variants',
        () {
      for (final id in [
        'o1',
        'o1-mini',
        'o3',
        'o3-mini',
        'o4-mini',
        'gpt-5',
        'gpt-5-mini',
        'gpt-5-nano',
        'gpt-5.1',
        'gpt-5.5',
        'gpt-5-chat-latest',
        'gpt-6',
        'gpt-6-mini',
      ]) {
        expect(shouldSendTemperature(AiProvider.openai, id), isFalse,
            reason: id);
      }
      for (final id in ['gpt-4o', 'gpt-4.1', 'gpt-4.1-mini', 'gpt-3.5-turbo']) {
        expect(shouldSendTemperature(AiProvider.openai, id), isTrue,
            reason: id);
      }
    });

    test('Claude omits temperature from 4.7 on, parsed from the id', () {
      for (final id in [
        'claude-opus-4-7',
        'claude-opus-4-8',
        'claude-sonnet-4.7',
        'claude-sonnet-5',
        'claude-opus-5',
        'claude-sonnet-5-5',
        'claude-opus-5-5',
        'claude-haiku-5-5',
        'claude-sonnet-5-20261001',
        'claude-sonnet-6',
      ]) {
        expect(shouldSendTemperature(AiProvider.claude, id), isFalse,
            reason: id);
      }
      for (final id in [
        'claude-sonnet-4-20250514', // dated id: 4.0, not minor 20250514
        'claude-opus-4-1-20250805',
        'claude-sonnet-4-5-20250929',
        'claude-haiku-4-5-20251001',
        'claude-opus-4-6',
        'claude-3-7-sonnet-20250219',
        'claude-3-5-haiku-20241022',
      ]) {
        expect(shouldSendTemperature(AiProvider.claude, id), isTrue,
            reason: id);
      }
    });

    test('Claude dated ids read the version, not the date', () {
      // claude-sonnet-4-20250514 is 4.0 (not 4.20), so it still sends.
      expect(
        shouldSendTemperature(AiProvider.claude, 'claude-sonnet-4-20250514'),
        isTrue,
      );
      // claude-sonnet-4-5-20250929 is 4.5, so it still sends.
      expect(
        shouldSendTemperature(
          AiProvider.claude,
          'claude-sonnet-4-5-20250929',
        ),
        isTrue,
      );
      // claude-opus-4-7-20250101 is 4.7, so it omits.
      expect(
        shouldSendTemperature(AiProvider.claude, 'claude-opus-4-7-20250101'),
        isFalse,
      );
    });

    test('Gemini omits temperature from 3.5 on', () {
      for (final id in [
        'gemini-3.5-flash-lite',
        'gemini-3.6-flash',
        'gemini-3.8-flash',
        'gemini-4-pro',
        'gemini-4.0-flash',
      ]) {
        expect(shouldSendTemperature(AiProvider.gemini, id), isFalse,
            reason: id);
      }
      for (final id in [
        'gemini-3-pro-preview',
        'gemini-3.1-pro',
        'gemini-2.5-flash',
        'gemini-2.5-pro',
        'gemini-2.0-flash',
      ]) {
        expect(shouldSendTemperature(AiProvider.gemini, id), isTrue,
            reason: id);
      }
    });

    test('Memoix hosted is unchanged', () {
      expect(shouldSendTemperature(AiProvider.memoix, 'anything'), isTrue);
    });

    test('clients omit the field when the policy says so, and keep the rest',
        () async {
      final bodies = <String, Map<String, dynamic>>{};
      await _runClients(bodies, {
        'openai': 'gpt-5-mini',
        'claude': 'claude-sonnet-5-5',
        'gemini': 'gemini-3.6-flash',
      });

      expect(bodies['openai']!.containsKey('temperature'), isFalse);
      expect(bodies['openai']!['response_format'], {'type': 'json_object'});
      expect(bodies['claude']!.containsKey('temperature'), isFalse);
      expect(bodies['claude']!['system'], 's');
      final geminiConfig =
          bodies['gemini']!['generationConfig'] as Map<String, dynamic>;
      expect(geminiConfig.containsKey('temperature'), isFalse);
      expect(geminiConfig['responseMimeType'], 'application/json');
      // Nothing else sampling-related is added.
      for (final body in [
        bodies['openai']!,
        bodies['claude']!,
        geminiConfig,
      ]) {
        expect(body.keys, isNot(contains('top_p')));
        expect(body.keys, isNot(contains('top_k')));
        expect(body.keys, isNot(contains('topP')));
        expect(body.keys, isNot(contains('topK')));
      }
    });

    test('older models still send temperature 0', () async {
      final bodies = <String, Map<String, dynamic>>{};
      await _runClients(bodies, {
        'openai': 'gpt-4.1',
        'claude': 'claude-3-5-haiku-20241022',
        'gemini': 'gemini-2.5-flash',
      });

      expect(bodies['openai']!['temperature'], 0);
      expect(bodies['claude']!['temperature'], 0);
      expect(bodies['gemini']!['generationConfig']['temperature'], 0);
    });
  });

  group('temperature rejection retry', () {
    const config = AiProviderConfig(
      provider: AiProvider.openai,
      hasKeyStored: true,
      enabled: true,
      selectedModel: 'gpt-4o',
    );

    MemoixAiService service() => MemoixAiService(
          const AiSettings(providers: {AiProvider.openai: config}),
          catalog: _catalog(() => _liveClient(AiProvider.openai)),
          readKey: (_) async => 'test-key',
        );

    const request = AiRequest(
      text: 't',
      systemPrompt: 's',
      provider: AiProvider.openai,
    );

    final chatOk = jsonEncode({
      'choices': [
        {
          'message': {'content': '{"a":1}'},
        },
      ],
    });

    final temperatureError = jsonEncode({
      'error': {
        'message': "Unsupported value: 'temperature' does not support 0 with "
            'this model. Only the default (1) value is supported.',
        'type': 'invalid_request_error',
        'param': 'temperature',
        'code': 'unsupported_value',
      },
    });

    Future<AiResponse> send(
      List<Map<String, dynamic>> bodies,
      http.Response Function(Map<String, dynamic> body) respond,
    ) {
      return http.runWithClient(
        () => service().sendMessage(request),
        () => MockClient((req) async {
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          bodies.add(body);
          return respond(body);
        }),
      );
    }

    http.Response reply(int status, String body) =>
        http.Response(body, status, headers: _jsonHeaders);

    test('a missed model is retried once without temperature and succeeds',
        () async {
      final bodies = <Map<String, dynamic>>[];
      final response = await send(
        bodies,
        (body) => body.containsKey('temperature')
            ? reply(400, temperatureError)
            : reply(200, chatOk),
      );

      expect(response.isSuccess, isTrue);
      expect(bodies, hasLength(2));
      expect(bodies[0]['temperature'], 0);
      expect(bodies[1].containsKey('temperature'), isFalse);
      expect(bodies[1]['response_format'], {'type': 'json_object'});
      // Nothing persisted: the stored model is untouched.
      expect(config.selectedModel, 'gpt-4o');
    });

    test('a retry that fails with a temperature 400 shows the new message',
        () async {
      final bodies = <Map<String, dynamic>>[];
      final response =
          await send(bodies, (_) => reply(400, temperatureError));

      expect(bodies, hasLength(2));
      expect(
        response.errorMessage,
        'This model was unable to handle the request.'
        'Choose a different model in Settings → Agents.',
      );
      expect(response.errorMessage, isNot(contains('non-reasoning')));
    });

    group('retry failure keeps its own message', () {
      /// First call is rejected for temperature; the retry fails with
      /// [retryFailure].
      Future<AiResponse> failRetryWith(
        List<Map<String, dynamic>> bodies,
        http.Response Function() retryFailure,
      ) {
        return send(
          bodies,
          (body) => body.containsKey('temperature')
              ? reply(400, temperatureError)
              : retryFailure(),
        );
      }

      void expectOwnMessage(
        AiResponse response,
        List<Map<String, dynamic>> bodies,
        String startsWith,
      ) {
        expect(bodies, hasLength(2)); // no second retry
        expect(response.errorMessage, startsWith(startsWith));
        expect(
          response.errorMessage,
          isNot(contains('failed even without temperature')),
        );
      }

      test('network drop shows no internet', () async {
        final bodies = <Map<String, dynamic>>[];
        final response = await failRetryWith(
          bodies,
          () => throw const SocketException('offline'),
        );
        expectOwnMessage(response, bodies, 'No internet connection');
      });

      test('timeout shows the timeout message', () async {
        final bodies = <Map<String, dynamic>>[];
        final response = await failRetryWith(
          bodies,
          () => throw TimeoutException('slow'),
        );
        expectOwnMessage(response, bodies, 'The request timed out');
      });

      test('429 shows rate-limited', () async {
        final bodies = <Map<String, dynamic>>[];
        final response = await failRetryWith(
          bodies,
          () => reply(429, '{"error":{"message":"slow down"}}'),
        );
        expectOwnMessage(response, bodies, 'OpenAI is rate-limited');
      });

      test('503 shows temporarily unavailable', () async {
        final bodies = <Map<String, dynamic>>[];
        final response = await failRetryWith(bodies, () => reply(503, '{}'));
        expectOwnMessage(
          response,
          bodies,
          'OpenAI is temporarily unavailable',
        );
      });

      test('401 shows invalid key and 403 shows access denied', () async {
        var bodies = <Map<String, dynamic>>[];
        var response = await failRetryWith(
          bodies,
          () => reply(401, '{"error":{"message":"bad key"}}'),
        );
        expectOwnMessage(response, bodies, 'Invalid API key');

        bodies = <Map<String, dynamic>>[];
        response = await failRetryWith(
          bodies,
          () => reply(403, '{"error":{"message":"denied"}}'),
        );
        expectOwnMessage(response, bodies, 'Access denied');
      });

      test('any other error shows the generic error with the API message',
          () async {
        final bodies = <Map<String, dynamic>>[];
        final response = await failRetryWith(
          bodies,
          () => reply(500, '{"error":{"message":"boom"}}'),
        );
        expectOwnMessage(response, bodies, 'OpenAI error (500): boom');
      });
    });

    test('other errors are never retried', () async {
      for (final status in [401, 403, 404, 429, 503]) {
        final bodies = <Map<String, dynamic>>[];
        await send(
          bodies,
          (_) => reply(status, '{"error":{"message":"nope"}}'),
        );
        expect(bodies, hasLength(1), reason: '$status');
      }
    });

    test('a non-400 is not retried even if its body mentions temperature',
        () async {
      final bodies = <Map<String, dynamic>>[];
      await send(bodies, (_) => reply(429, temperatureError));
      expect(bodies, hasLength(1));
    });

    test('a 400 that is not about sampling gets the generic message, no retry',
        () async {
      final bodies = <Map<String, dynamic>>[];
      final response = await send(
        bodies,
        (_) => reply(400, '{"error":{"message":"Invalid request body"}}'),
      );

      expect(bodies, hasLength(1));
      expect(response.errorMessage, startsWith('Request rejected by OpenAI'));
    });

    test('401 and 404 keep their messages', () async {
      final unauthorized =
          await send([], (_) => reply(401, '{"error":{"message":"bad key"}}'));
      expect(unauthorized.errorMessage, startsWith('Invalid API key'));

      final missing = await send(
        [],
        (_) => reply(404, '{"error":{"message":"The model does not exist"}}'),
      );
      expect(missing.errorMessage, startsWith('Model not available'));
    });
  });

  group('offline fallback', () {
    test('the OpenAI fallback list is empty (no id is invented)', () {
      expect(aiProviderModels[AiProvider.openai], isEmpty);
    });

    test('OpenAI with no cache and no network has no usable model', () async {
      final list = await _catalog(
        () => _failingClient(const SocketException('offline')),
      ).load(AiProvider.openai);

      expect(list.isFallback, isTrue);
      expect(list.models, isEmpty);
    });
  });

  group('catalog', () {
    test('a cache written before versioning is discarded and refetched',
        () async {
      for (final version in <Object?>[null, 1]) {
        SharedPreferences.setMockInitialValues({
          'ai_model_cache_openai': jsonEncode({
            if (version != null) 'version': version,
            'fetchedAt': DateTime.now().toUtc().toIso8601String(),
            'models': ['gpt-4o', 'gpt-4.1'], // allow-list era
          }),
        });

        var calls = 0;
        final list = await _catalog(() {
          calls++;
          return _liveClient(AiProvider.openai);
        }).load(AiProvider.openai);

        expect(calls, 1, reason: 'version $version');
        expect(list.source, AiModelListSource.live);
        expect(list.models, containsAll(['gpt-6', 'gpt-5.5', 'o1']));
      }
    });

    test('a discarded old cache is not reused when the refetch fails',
        () async {
      SharedPreferences.setMockInitialValues({
        'ai_model_cache_openai': jsonEncode({
          'fetchedAt': DateTime.now().toUtc().toIso8601String(),
          'models': ['gpt-4o'],
        }),
      });

      final list = await _catalog(
        () => _failingClient(const SocketException('offline')),
      ).load(AiProvider.openai);

      expect(list.isFallback, isTrue);
      expect(list.failure, AiModelFetchFailure.network);
    });

    test('a current-version cache is served without a refetch', () async {
      SharedPreferences.setMockInitialValues({
        'ai_model_cache_openai': jsonEncode({
          'version': kAiModelCacheVersion,
          'fetchedAt': DateTime.now().toUtc().toIso8601String(),
          'models': ['gpt-6'],
        }),
      });

      var calls = 0;
      final list = await _catalog(() {
        calls++;
        return _liveClient(AiProvider.openai);
      }).load(AiProvider.openai);

      expect(calls, 0);
      expect(list.source, AiModelListSource.cached);
      expect(list.models, ['gpt-6']);
    });

    test('requests use https, the stored key and the right headers', () async {
      final seen = <http.BaseRequest>[];
      for (final provider in [
        AiProvider.openai,
        AiProvider.claude,
        AiProvider.gemini,
      ]) {
        await _catalog(() => _liveClient(provider, seen: seen))
            .load(provider, forceRefresh: true);
      }

      expect(seen.every((r) => r.url.scheme == 'https'), isTrue);
      expect(seen[0].url.toString(), 'https://api.openai.com/v1/models');
      expect(seen[0].headers['Authorization'], 'Bearer test-key');
      expect(seen[1].url.host, 'api.anthropic.com');
      expect(seen[1].url.path, '/v1/models');
      expect(seen[1].headers['x-api-key'], 'test-key');
      expect(seen[1].headers['anthropic-version'], '2023-06-01');
      expect(seen[2].url.host, 'generativelanguage.googleapis.com');
      expect(seen[2].url.path, '/v1beta/models');
      expect(seen[2].url.queryParameters['key'], 'test-key');
    });

    test('a successful fetch is live', () async {
      final list = await _catalog(() => _liveClient(AiProvider.openai))
          .load(AiProvider.openai);

      expect(list.source, AiModelListSource.live);
      expect(list.models.first, 'gpt-6');
      expect(list.failure, isNull);
    });

    test('offline: the cached list is reused', () async {
      await _catalog(() => _liveClient(AiProvider.openai))
          .load(AiProvider.openai);

      final offline = await _catalog(
        () => _failingClient(const SocketException('offline')),
      ).load(AiProvider.openai, forceRefresh: true);

      expect(offline.source, AiModelListSource.cached);
      expect(offline.models.first, 'gpt-6');
      expect(offline.failure, AiModelFetchFailure.network);
    });

    test('a fresh cache is served without a network call', () async {
      await _catalog(() => _liveClient(AiProvider.claude))
          .load(AiProvider.claude);

      var calls = 0;
      final list = await _catalog(() {
        calls++;
        return _liveClient(AiProvider.claude);
      }).load(AiProvider.claude);

      expect(calls, 0);
      expect(list.source, AiModelListSource.cached);
    });

    test('the cache expires after 7 days and is refetched', () async {
      var clock = DateTime(2026, 1, 1);
      var calls = 0;
      http.Client client() {
        calls++;
        return _liveClient(AiProvider.gemini);
      }

      final catalog = _catalog(client, now: () => clock);
      await catalog.load(AiProvider.gemini);
      expect(calls, 1);

      clock = clock.add(const Duration(days: 6, hours: 23));
      await catalog.load(AiProvider.gemini);
      expect(calls, 1);

      clock = clock.add(const Duration(hours: 2));
      final refreshed = await catalog.load(AiProvider.gemini);
      expect(calls, 2);
      expect(refreshed.source, AiModelListSource.live);
    });

    test('an expired cache is still reused when the refetch fails', () async {
      var clock = DateTime(2026, 1, 1);
      await _catalog(() => _liveClient(AiProvider.openai), now: () => clock)
          .load(AiProvider.openai);

      clock = clock.add(const Duration(days: 30));
      final list = await _catalog(
        () => _failingClient(const SocketException('offline')),
        now: () => clock,
      ).load(AiProvider.openai);

      expect(list.source, AiModelListSource.cached);
      expect(list.failure, AiModelFetchFailure.network);
    });

    test('fetch failure with no cache falls back to the hardcoded list',
        () async {
      final list = await _catalog(
        () => _failingClient(const SocketException('offline')),
      ).load(AiProvider.claude);

      expect(list.source, AiModelListSource.fallback);
      expect(list.isFallback, isTrue);
      expect(list.models, aiProviderModels[AiProvider.claude]);
      expect(list.failure, AiModelFetchFailure.network);
    });

    test('a 401 is reported as an invalid key and falls back', () async {
      final list = await _catalog(
        () => MockClient((_) async => http.Response('{}', 401)),
      ).load(AiProvider.openai);

      expect(list.isFallback, isTrue);
      expect(list.failure, AiModelFetchFailure.invalidKey);
    });

    test('a non-JSON response is rejected', () async {
      final list = await _catalog(
        () => MockClient(
          (_) async => http.Response(
            '<html></html>',
            200,
            headers: {'content-type': 'text/html'},
          ),
        ),
      ).load(AiProvider.openai);

      expect(list.isFallback, isTrue);
      expect(list.failure, AiModelFetchFailure.other);
    });

    test('clearing the cache drops the cached list', () async {
      final catalog = _catalog(() => _liveClient(AiProvider.openai));
      await catalog.load(AiProvider.openai);
      await catalog.clearCache(AiProvider.openai);

      final offline = await _catalog(
        () => _failingClient(const SocketException('offline')),
      ).load(AiProvider.openai);
      expect(offline.isFallback, isTrue);
    });
  });
}
