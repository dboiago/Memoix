import 'package:flutter_test/flutter_test.dart';
import 'package:memoix/features/rag/clients/rag_retrieval_client.dart';
import 'package:memoix/features/rag/models/rag_query_result.dart';
import 'package:memoix/features/rag/services/omni_query_classifier.dart';
import 'package:memoix/features/rag/services/rag_retrieval_service.dart';

import 'walkin_test_support.dart';

class _FakeClient extends RagRetrievalClient {
  List<RagQueryResult>? vector;
  List<RagQueryResult>? structured;
  List<RagQueryResult> discoverRows = const [];
  bool discoverFails = false;

  int vectorCalls = 0;
  int sqlFilterCalls = 0;
  int discoverCalls = 0;
  int? lastMaxTime;
  bool? lastPrefersLongProject;
  List<String>? lastExcluded;
  String? lastQueryText;

  _FakeClient({this.vector, this.structured});

  @override
  Future<List<RagQueryResult>> query(
    String query, {
    int limit = 10,
    String? cuisine,
    String? course,
  }) async {
    vectorCalls++;
    final rows = vector;
    if (rows == null) throw Exception('vector unavailable');
    return rows;
  }

  @override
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
  }) async {
    sqlFilterCalls++;
    lastQueryText = query;
    lastMaxTime = maxTimeMinutes;
    lastPrefersLongProject = prefersLongProject;
    lastExcluded = excludeCuisines;
    final rows = structured;
    if (rows == null) throw Exception('sql unavailable');
    return rows;
  }

  @override
  Future<List<RagQueryResult>> sqlDiscover({int limit = 20}) async {
    discoverCalls++;
    if (discoverFails) throw Exception('discover unavailable');
    return discoverRows;
  }
}

RagQueryResult _sql(String name,
        {String course = 'mains',
        String? cuisine,
        String? time,
        double score = 5,
        int cookCount = 0}) =>
    walkinResult(
      name,
      course: course,
      cuisine: cuisine,
      time: time,
      score: score,
      cookCount: cookCount,
      source: RagMatchSource.structured,
    );

void main() {
  const classifier = HeuristicQueryClassifier();
  final now = DateTime(2026, 6, 1);

  List<String> names(WalkinSearchResponse r) =>
      r.matches.map((m) => m.result.name).toList();

  group('structured gate with vector ranking', () {
    test('a high-similarity vector hit that breaks the time ceiling is never returned', () async {
      final client = _FakeClient(
        vector: [
          walkinResult('Slow stew', time: '3h', score: 0.99),
          walkinResult('Quick soup', course: 'soup', time: '20m', score: 0.6),
        ],
        structured: [_sql('Quick soup', course: 'soup', time: '20m')],
      );
      final res = await RagRetrievalService(client).search(
        'what should I have for lunch?',
        classifier.classify('what should I have for lunch?'),
        useVector: true,
        now: now,
      );
      expect(names(res), ['Quick soup']);
      expect(res.usedVector, isTrue);
      expect(client.lastMaxTime, 40);
      // Found by both layers: structured row, vector similarity.
      expect(res.matches.single.matchReasons, contains('vector match: moderate'));
    });

    test('vector-only discoveries that pass the gate widen the set', () async {
      final client = _FakeClient(
        vector: [walkinResult('Found by vector', course: 'soup', time: '25m')],
        structured: [_sql('Found by sql', time: '30m')],
      );
      final res = await RagRetrievalService(client).search(
        'what should I have for lunch?',
        classifier.classify('what should I have for lunch?'),
        useVector: true,
        now: now,
      );
      expect(names(res), unorderedEquals(['Found by vector', 'Found by sql']));
    });

    test('an excluded cuisine is removed from the SQL and vector paths', () async {
      const query = "I don't feel like Asian, what haven't I had in a while";
      final c = classifier.classify(query);
      final client = _FakeClient(
        vector: [
          walkinResult('Pad thai', cuisine: 'Thai', score: 0.95),
          walkinResult('Lasagne', cuisine: 'Italian', score: 0.5),
        ],
        structured: [
          _sql('Ramen', cuisine: 'Japanese', score: 9),
          _sql('Tacos', cuisine: 'Mexican', score: 4),
        ],
      );
      final service = RagRetrievalService(client);

      final blended = await service.search(query, c, useVector: true, now: now);
      expect(names(blended), unorderedEquals(['Lasagne', 'Tacos']));

      final sqlOnly = await service.search(query, c, useVector: false, now: now);
      expect(names(sqlOnly), ['Tacos']);
      expect(client.lastExcluded, containsAll(['asian', 'japanese', 'thai']));
    });

    test('with SQL down, the vector rows are still gated', () async {
      const c = OmniQueryClassification(
        type: OmniQueryType.collection,
        detectedCuisines: ['Italian'],
      );
      final client = _FakeClient(vector: [
        walkinResult('Lasagne', cuisine: 'Italian'),
        walkinResult('Pad thai', cuisine: 'Thai', score: 0.99),
      ]);
      final res = await RagRetrievalService(client)
          .search('italian', c, useVector: true, now: now);
      expect(names(res), ['Lasagne']);
    });
  });

  group('vibe queries', () {
    test('a query with no hard filters is served by vector ranking alone', () async {
      const query = "it's raining out, what should I make";
      final client = _FakeClient(vector: [
        walkinResult('Green salad', course: 'salad', time: '15m', score: 0.9),
        walkinResult('Short rib', time: '3h', score: 0.6, technique: 'braised'),
      ]);
      final res = await RagRetrievalService(client)
          .search(query, classifier.classify(query), useVector: true, now: now);
      expect(client.sqlFilterCalls, 0);
      expect(names(res).first, 'Short rib');
    });

    test('without a key, a weekend query asks SQL for long recipes with no time ceiling', () async {
      const query =
          'I have time this weekend to make something that takes more time';
      final client = _FakeClient(structured: [
        _sql('Toast', time: '10m', score: 9),
        _sql('Cassoulet', time: '4h', score: 3),
        _sql('Bread', time: '1h', score: 2),
      ]);
      final res = await RagRetrievalService(client)
          .search(query, classifier.classify(query), useVector: false, now: now);
      expect(client.vectorCalls, 0);
      expect(client.lastPrefersLongProject, isTrue);
      expect(client.lastMaxTime, isNull);
      expect(client.lastQueryText, isNull);
      expect(res.matches.take(2).every((m) => m.result.timeMinutes! >= 60), isTrue);
    });
  });

  group('cuisine cap', () {
    test('ten rows from one cuisine become three', () async {
      final client = _FakeClient(structured: [
        for (var i = 0; i < 10; i++) _sql('Italian $i', cuisine: 'Italian', score: 10.0 - i),
        _sql('Tacos', cuisine: 'Mexican', score: 1),
      ]);
      const c = OmniQueryClassification(
        type: OmniQueryType.suggestion,
        preferredCourses: ['mains'],
      );
      final res = await RagRetrievalService(client)
          .search('something', c, useVector: false, now: now);
      expect(res.matches.where((m) => m.result.cuisine == 'Italian'), hasLength(3));
      expect(names(res), contains('Tacos'));
    });

    test('discover is capped per cuisine too', () async {
      final client = _FakeClient()
        ..discoverRows = [
          for (var i = 0; i < 8; i++) _sql('Italian $i', cuisine: 'Italian'),
          _sql('Tacos', cuisine: 'Mexican'),
        ];
      final res = await RagRetrievalService(client).discover();
      expect(res, hasLength(4));
    });
  });

  group('unmappable queries with a key', () {
    for (final query in ['surprise me', 'something good']) {
      test('"$query" has nothing to map', () {
        expect(classifier.classify(query).isUnmappable, isTrue);
      });
    }

    test('an empty vector result falls back to the discover set', () async {
      const query = 'surprise me';
      final client = _FakeClient(vector: [])
        ..discoverRows = [
          _sql('Top pick', score: 9),
          _sql('Second pick', score: 5),
        ];
      final res = await RagRetrievalService(client)
          .search(query, classifier.classify(query), useVector: true, now: now);
      expect(client.vectorCalls, 1);
      expect(client.discoverCalls, 1);
      expect(client.sqlFilterCalls, 0);
      expect(res.discoverFallback, isTrue);
      expect(res.usedVector, isFalse);
      expect(names(res), ['Top pick', 'Second pick']);
      expect(res.matches.first.matchReasons, ['unfiltered selection']);
    });

    test('the discover fallback is capped per cuisine', () async {
      const query = 'something good';
      final client = _FakeClient(vector: [])
        ..discoverRows = [
          for (var i = 0; i < 8; i++) _sql('Italian $i', cuisine: 'Italian'),
          _sql('Tacos', cuisine: 'Mexican'),
        ];
      final res = await RagRetrievalService(client)
          .search(query, classifier.classify(query), useVector: true, now: now);
      expect(res.matches, hasLength(4));
    });

    test('vector results are kept and discover is not called', () async {
      const query = 'surprise me';
      final client = _FakeClient(vector: [walkinResult('Vec hit', score: 0.8)])
        ..discoverRows = [_sql('Top pick')];
      final res = await RagRetrievalService(client)
          .search(query, classifier.classify(query), useVector: true, now: now);
      expect(client.discoverCalls, 0);
      expect(res.discoverFallback, isFalse);
      expect(res.usedVector, isTrue);
      expect(names(res), ['Vec hit']);
    });

    test('empty vector and empty discover returns an empty response', () async {
      const query = 'something good';
      final client = _FakeClient(vector: []);
      final res = await RagRetrievalService(client)
          .search(query, classifier.classify(query), useVector: true, now: now);
      expect(client.discoverCalls, 1);
      expect(res.discoverFallback, isTrue);
      expect(res.matches, isEmpty);
    });

    test('empty vector and a failed discover throws so the UI can say so', () async {
      const query = 'something good';
      final client = _FakeClient(vector: [])..discoverFails = true;
      await expectLater(
        RagRetrievalService(client)
            .search(query, classifier.classify(query), useVector: true),
        throwsA(isA<WalkinSearchException>()),
      );
    });

    test('a failed vector call still uses the existing fallback, once', () async {
      const query = 'surprise me';
      final client = _FakeClient()..discoverRows = [_sql('Top pick')];
      final res = await RagRetrievalService(client)
          .search(query, classifier.classify(query), useVector: true, now: now);
      expect(client.discoverCalls, 1);
      expect(res.vectorFellBack, isTrue);
      expect(res.discoverFallback, isFalse);
      expect(names(res), ['Top pick']);
    });

    test('without a key the vector layer is never called', () async {
      const query = 'surprise me';
      final client = _FakeClient(vector: [])..discoverRows = [_sql('Top pick')];
      final res = await RagRetrievalService(client)
          .search(query, classifier.classify(query), useVector: false, now: now);
      expect(client.vectorCalls, 0);
      expect(res.discoverFallback, isFalse);
      expect(names(res), ['Top pick']);
    });
  });

  group('mappable queries do not take the unmappable fallback', () {
    test('an empty vector result stays empty for a vibe query', () async {
      const query = "it's raining out, what should I make";
      final client = _FakeClient(vector: [])
        ..discoverRows = [_sql('Top pick')];
      final res = await RagRetrievalService(client)
          .search(query, classifier.classify(query), useVector: true, now: now);
      expect(classifier.classify(query).isUnmappable, isFalse);
      expect(client.vectorCalls, 1);
      expect(client.discoverCalls, 0);
      expect(client.sqlFilterCalls, 0);
      expect(res.discoverFallback, isFalse);
      expect(res.matches, isEmpty);
    });

    test('an empty vector result stays empty for a gated query', () async {
      const query = 'what should I have for lunch?';
      final client = _FakeClient(vector: [])
        ..structured = []
        ..discoverRows = [_sql('Top pick')];
      final res = await RagRetrievalService(client)
          .search(query, classifier.classify(query), useVector: true, now: now);
      expect(client.discoverCalls, 0);
      expect(res.discoverFallback, isFalse);
      expect(res.matches, isEmpty);
    });
  });

  group('failure handling', () {
    test('a failed vector call falls back to SQL with the same result shape', () async {
      const query = "it's raining out, what should I make";
      final client = _FakeClient(
        vector: null,
        structured: [_sql('Short rib', time: '3h')],
      );
      final res = await RagRetrievalService(client)
          .search(query, classifier.classify(query), useVector: true, now: now);
      expect(client.vectorCalls, 1);
      expect(client.sqlFilterCalls, 1);
      expect(res.vectorFellBack, isTrue);
      expect(res.usedVector, isFalse);
      expect(names(res), ['Short rib']);
      expect(res.matches.single.matchReasons, isNotEmpty);
    });

    test('a failed SQL call with no key throws a typed exception', () async {
      final client = _FakeClient();
      await expectLater(
        RagRetrievalService(client).search(
          'lunch',
          classifier.classify('what should I have for lunch?'),
          useVector: false,
        ),
        throwsA(isA<WalkinSearchException>()),
      );
    });

    test('both layers failing throws rather than returning silently', () async {
      final client = _FakeClient();
      await expectLater(
        RagRetrievalService(client).search(
          'lunch',
          classifier.classify('what should I have for lunch?'),
          useVector: true,
        ),
        throwsA(isA<WalkinSearchException>()),
      );
    });
  });
}
