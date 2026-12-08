import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:memoix/features/ai/ai_provider_config.dart';
import 'package:memoix/features/ai/ai_settings.dart';
import 'package:memoix/features/ai/services/ai_model_catalog.dart';
import 'package:memoix/features/ai/services/memoix_ai_service.dart';
import 'package:memoix/features/import/ai/ai_provider.dart';
import 'package:memoix/features/import/ai/claude_client.dart';
import 'package:memoix/features/import/ai/gemini_client.dart';
import 'package:memoix/features/import/ai/openai_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _jsonHeaders = {'content-type': 'application/json; charset=utf-8'};

String _openAiBody() => jsonEncode({
      'data': [
        {'id': 'gpt-4.1', 'created': 200},
        {'id': 'gpt-4.1-mini', 'created': 200},
        {'id': 'gpt-4o', 'created': 300},
        {'id': 'gpt-3.5-turbo', 'created': 100},
        // Reasoning models: only accept temperature 1.
        {'id': 'o1', 'created': 500},
        {'id': 'o1-mini', 'created': 500},
        {'id': 'o3-mini', 'created': 500},
        {'id': 'o4-mini', 'created': 500},
        {'id': 'gpt-5', 'created': 500},
        {'id': 'gpt-5-mini', 'created': 500},
        {'id': 'gpt-5-nano', 'created': 500},
        {'id': 'gpt-5-chat-latest', 'created': 500},
        {'id': 'gpt-5.1', 'created': 500},
        {'id': 'gpt-5.4-mini', 'created': 500},
        {'id': 'gpt-5.5', 'created': 500},
        // A future family is not offered until it has been checked.
        {'id': 'gpt-6', 'created': 600},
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
    test('OpenAI keeps non-reasoning chat models, newest first', () {
      // Reasoning ids (o-series, gpt-5*) and the unchecked gpt-6 are dropped;
      // ties on `created` fall back to id order (the OpenAI fallback is empty).
      expect(
        parseLiveModels(AiProvider.openai, _openAiBody()),
        ['gpt-4o', 'gpt-4.1', 'gpt-4.1-mini', 'gpt-3.5-turbo'],
      );
    });

    test('OpenAI reasoning prefix rule covers suffixed variants', () {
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
        'gpt-5-chat-latest',
        'gpt-5.5',
      ]) {
        expect(isOpenAiReasoningModel(id), isTrue, reason: id);
      }
      for (final id in ['gpt-4o', 'gpt-4.1', 'gpt-4.1-mini', 'gpt-3.5-turbo']) {
        expect(isOpenAiReasoningModel(id), isFalse, reason: id);
      }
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

    test('Claude and Gemini models are not filtered on temperature grounds '
        'unless a provider doc says they reject it', () {
      final claude = jsonEncode({
        'data': [
          {'type': 'model', 'id': 'claude-sonnet-4-5-20250929'},
          {'type': 'model', 'id': 'claude-haiku-4-5-20251001'},
          {'type': 'model', 'id': 'claude-3-7-sonnet-20250219'},
          // Documented to reject temperature (Anthropic 5.5 migration guides).
          {'type': 'model', 'id': 'claude-sonnet-5-5'},
          {'type': 'model', 'id': 'claude-opus-5-5'},
          {'type': 'model', 'id': 'claude-haiku-5-5'},
        ],
      });
      expect(
        parseLiveModels(AiProvider.claude, claude).toSet(),
        {
          'claude-sonnet-4-5-20250929',
          'claude-haiku-4-5-20251001',
          'claude-3-7-sonnet-20250219',
        },
      );

      // Google documents temperature as ignored (not an error) for 3.x.
      final gemini = jsonEncode({
        'models': [
          _gemini('gemini-2.5-flash', ['generateContent']),
          _gemini('gemini-2.5-pro', ['generateContent']),
          _gemini('gemini-3.6-flash', ['generateContent']),
        ],
      });
      expect(
        parseLiveModels(AiProvider.gemini, gemini).toSet(),
        {'gemini-2.5-flash', 'gemini-2.5-pro', 'gemini-3.6-flash'},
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

    test('a stored reasoning model is unavailable and falls back', () {
      for (final id in ['gpt-5-mini', 'o3-mini', 'gpt-5.5']) {
        final resolution = resolveAiModel(selectedModel: id, list: live);
        expect(resolution.model, 'gpt-4o', reason: id);
        expect(resolution.selectedUnavailable, isTrue, reason: id);
      }

      // Also when only a fallback list is available.
      const fallback = AiModelList(
        provider: AiProvider.openai,
        models: ['gpt-4o'],
        source: AiModelListSource.fallback,
      );
      final resolution =
          resolveAiModel(selectedModel: 'gpt-5-nano', list: fallback);
      expect(resolution.model, 'gpt-4o');
      expect(resolution.selectedUnavailable, isTrue);
    });

    test('a stored reasoning model with no usable model resolves to empty', () {
      const empty = AiModelList(
        provider: AiProvider.openai,
        models: [],
        source: AiModelListSource.fallback,
      );
      final resolution = resolveAiModel(selectedModel: 'o1', list: empty);
      expect(resolution.model, isEmpty);
      expect(resolution.selectedUnavailable, isTrue);
    });

    test('a listed selection is used as-is', () {
      final resolution = resolveAiModel(selectedModel: 'gpt-4.1', list: live);
      expect(resolution.model, 'gpt-4.1');
      expect(resolution.selectedUnavailable, isFalse);
    });

    test('no selection uses the first model', () {
      expect(resolveAiModel(selectedModel: null, list: live).model, 'gpt-4o');
    });

    test('the fallback list never marks a non-reasoning selection unavailable',
        () {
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
      for (final stored in ['gpt-retired', 'gpt-5.1']) {
        final config = AiProviderConfig(
          provider: AiProvider.openai,
          hasKeyStored: true,
          enabled: true,
          selectedModel: stored,
        );
        final service = MemoixAiService(
          AiSettings(providers: {AiProvider.openai: config}),
          catalog: _catalog(() => _liveClient(AiProvider.openai)),
        );

        expect(await service.effectiveModel(AiProvider.openai), 'gpt-4o');
        expect(config.selectedModel, stored);
      }
    });
  });

  group('temperature', () {
    test('the OpenAI fallback list holds no reasoning model', () {
      final fallback = aiProviderModels[AiProvider.openai]!;
      expect(fallback.where(isOpenAiReasoningModel), isEmpty);
    });

    test('OpenAI with no cache and no network has no usable model', () async {
      final list = await _catalog(
        () => _failingClient(const SocketException('offline')),
      ).load(AiProvider.openai);

      expect(list.isFallback, isTrue);
      expect(list.models, isEmpty);
    });

    test('a list cached before the filter existed drops reasoning models',
        () async {
      SharedPreferences.setMockInitialValues({
        'ai_model_cache_openai': jsonEncode({
          'fetchedAt': DateTime.now().toUtc().toIso8601String(),
          'models': ['gpt-5.5', 'gpt-5-mini', 'gpt-4o'],
        }),
      });

      final list = await _catalog(
        () => _failingClient(const SocketException('offline')),
      ).load(AiProvider.openai);

      expect(list.source, AiModelListSource.cached);
      expect(list.models, ['gpt-4o']);
    });

    test('a temperature 400 gets the specific message, other 400s do not', () {
      final service = MemoixAiService(const AiSettings(providers: {}));

      final temperature = service.classifyError(
        Exception(
          'OpenAI error (400): {"error":{"message":"Unsupported value: '
          '\'temperature\' does not support 0 with this model. Only the '
          'default (1) value is supported.","type":"invalid_request_error",'
          '"param":"temperature","code":"unsupported_value"}}',
        ),
        AiProvider.openai,
      );
      expect(
        temperature.errorMessage,
        'This model does not support temperature 0. '
        'Choose a non-reasoning model in Settings → Agents.',
      );

      final generic = service.classifyError(
        Exception(
          'Gemini error (400): {"error":{"message":"API key not valid.",'
          '"status":"INVALID_ARGUMENT"}}',
        ),
        AiProvider.gemini,
      );
      expect(generic.errorMessage, startsWith('Request rejected by Gemini'));

      final notFound = service.classifyError(
        Exception('OpenAI error (404): The model does not exist'),
        AiProvider.openai,
      );
      expect(notFound.errorMessage, startsWith('Model not available'));
    });

    test('clients still send temperature 0 and do not retry a 400', () async {
      final bodies = <String, Map<String, dynamic>>{};
      var calls = 0;

      http.Client client(String name, String okBody, {int status = 200}) {
        return MockClient((request) async {
          calls++;
          bodies[name] = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response(okBody, status, headers: _jsonHeaders);
        });
      }

      const inner = '{"a":1}';
      await http.runWithClient(
        () => OpenAiClient('k', model: 'm')
            .analyzeRecipe(systemPrompt: 's', text: 't'),
        () => client(
          'openai',
          jsonEncode({
            'choices': [
              {
                'message': {'content': inner},
              },
            ],
          }),
        ),
      );
      await http.runWithClient(
        () => ClaudeClient('k', model: 'm')
            .analyzeRecipe(systemPrompt: 's', text: 't'),
        () => client(
          'claude',
          jsonEncode({
            'content': [
              {'text': inner},
            ],
          }),
        ),
      );
      await http.runWithClient(
        () => GeminiClient('k', model: 'm')
            .analyzeRecipe(systemPrompt: 's', text: 't'),
        () => client(
          'gemini',
          jsonEncode({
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
        ),
      );

      expect(bodies['openai']!['temperature'], 0);
      expect(bodies['claude']!['temperature'], 0);
      expect(bodies['gemini']!['generationConfig']['temperature'], 0);

      calls = 0;
      bodies.clear();
      await expectLater(
        http.runWithClient(
          () => OpenAiClient('k', model: 'm')
              .analyzeRecipe(systemPrompt: 's', text: 't'),
          () => client('openai', '{}', status: 400),
        ),
        throwsException,
      );
      expect(calls, 1);
      expect(bodies['openai']!['temperature'], 0);
    });
  });

  group('catalog', () {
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
      expect(list.models.first, 'gpt-4o');
      expect(list.failure, isNull);
    });

    test('offline: the cached list is reused', () async {
      await _catalog(() => _liveClient(AiProvider.openai))
          .load(AiProvider.openai);

      final offline = await _catalog(
        () => _failingClient(const SocketException('offline')),
      ).load(AiProvider.openai, forceRefresh: true);

      expect(offline.source, AiModelListSource.cached);
      expect(offline.models.first, 'gpt-4o');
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
