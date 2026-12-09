import 'package:flutter_test/flutter_test.dart';
import 'package:memoix/features/rag/models/local_recency.dart';
import 'package:memoix/features/rag/models/rag_query_result.dart';
import 'package:memoix/features/rag/services/omni_query_classifier.dart';
import 'package:memoix/features/rag/services/walkin_ranker.dart';

import 'walkin_test_support.dart';

void main() {
  const classifier = HeuristicQueryClassifier();
  final now = DateTime(2026, 6, 1);

  List<String> names(List<WalkinMatch> m) => m.map((x) => x.result.name).toList();

  group('hard-filter gate', () {
    test('a high-similarity result over the time ceiling is dropped', () {
      final c = classifier.classify('what should I have for lunch?');
      final out = WalkinRanker.rank([
        walkinResult('Slow stew', time: '3h', score: 0.99),
        walkinResult('Quick soup', course: 'soup', time: '20m', score: 0.6),
      ], c, now: now);
      expect(names(out), ['Quick soup']);
    });

    test('an excluded cuisine is dropped, including by region', () {
      final c = classifier.classify("I don't feel like Asian");
      final out = WalkinRanker.rank([
        walkinResult('Pad thai', cuisine: 'Thai', score: 0.99),
        walkinResult('Ramen', cuisine: 'Japanese', score: 0.98),
        walkinResult('Risotto', cuisine: 'Italian', score: 0.2),
      ], c, now: now);
      expect(names(out), ['Risotto']);
    });

    test('cuisine, course and ingredient filters are enforced', () {
      const c = OmniQueryClassification(
        type: OmniQueryType.suggestion,
        detectedCuisines: ['Italian'],
        detectedCourse: 'mains',
        detectedIngredient: 'lamb',
      );
      final out = WalkinRanker.rank([
        walkinResult('Lamb ragu', cuisine: 'Italian', ingredients: ['Lamb shoulder']),
        walkinResult('Lamb curry', cuisine: 'Indian', ingredients: ['lamb']),
        walkinResult('Lamb tart', course: 'apps', cuisine: 'Italian', ingredients: ['lamb']),
        walkinResult('Beef ragu', cuisine: 'Italian', ingredients: ['beef']),
        walkinResult('Unlabelled lamb', ingredients: ['lamb']),
      ], c, now: now);
      expect(names(out), ['Lamb ragu']);
    });

    test('soup and soups are the same course', () {
      const c = OmniQueryClassification(
        type: OmniQueryType.suggestion,
        detectedCourse: 'soup',
      );
      final out = WalkinRanker.rank([walkinResult('Pho', course: 'soups')], c);
      expect(names(out), ['Pho']);
    });

    test('a vibe query has no gate', () {
      final c = classifier.classify("it's raining out, what should I make");
      expect(c.hasHardFilters, isFalse);
      final out = WalkinRanker.rank([walkinResult('Anything', cuisine: 'Thai')], c);
      expect(out, hasLength(1));
    });
  });

  group('vibe ranking', () {
    test('raining out puts braised, soup and mains first', () {
      final c = classifier.classify("it's raining out, what should I make");
      final out = WalkinRanker.rank([
        walkinResult('Green salad', course: 'salad', time: '15m', score: 0.9),
        walkinResult('Lentil soup', course: 'soup', time: '1h', score: 0.6),
        walkinResult('Short rib', time: '3h', score: 0.6, technique: 'braised'),
      ], c, now: now);
      expect(names(out), ['Short rib', 'Lentil soup', 'Green salad']);
    });

    test('a long-project query keeps everything under 60 minutes below it', () {
      final c = classifier.classify(
        'I have time this weekend to make something that takes more time',
      );
      final out = WalkinRanker.rank([
        walkinResult('Toast', time: '10m', score: 0.99),
        walkinResult('Omelette', time: '20m', score: 0.95),
        walkinResult('Unknown time', score: 0.9),
        walkinResult('Cassoulet', time: '4h', score: 0.5),
        walkinResult('Brisket', time: '1h 30m', score: 0.4),
        walkinResult('Bread', time: '1h', score: 0.3),
      ], c, now: now);
      final top3 = out.take(3).map((m) => m.result.timeMinutes!).toList();
      expect(top3.every((m) => m >= WalkinRanker.longProjectMinMinutes), isTrue);
      expect(names(out).first, 'Cassoulet');
    });

    test('lunch ranks lunch courses above desserts', () {
      final c = classifier.classify('what should I have for lunch?');
      final out = WalkinRanker.rank([
        walkinResult('Cake', course: 'desserts', time: '20m', score: 0.9),
        walkinResult('Club', course: 'sandwiches', time: '15m', score: 0.5),
      ], c, now: now);
      expect(names(out), ['Club', 'Cake']);
    });
  });

  group('recency signal (local only)', () {
    final old = now.subtract(const Duration(days: 200));
    final recent = now.subtract(const Duration(days: 10));
    final c = classifier.classify("what haven't I had in a while");

    ({String name, String course, LocalRecency recency}) saved(
      String name, {
      String course = 'mains',
      int cookCount = 0,
      DateTime? last,
    }) =>
        (
          name: name,
          course: course,
          recency: LocalRecency(cookCount: cookCount, lastCookedAt: last),
        );

    test('a corpus result matching a local recipe cooked often and long ago ranks up', () {
      final out = WalkinRanker.rank(
        [
          walkinResult('Apple tart', course: 'desserts'),
          walkinResult('Low cook, old'),
          walkinResult('High cook, recent'),
          walkinResult('Zucchini bake'),
        ],
        c,
        localRecency: WalkinRanker.indexLocalRecency([
          saved('Low cook, old', cookCount: 1, last: old),
          saved('High cook, recent', cookCount: 9, last: recent),
          saved('Zucchini bake', cookCount: 8, last: old),
        ]),
        now: now,
      );
      expect(out.first.result.name, 'Zucchini bake');
      expect(out.first.localRecency?.cookCount, 8);
      expect(out.first.localReasons.join(), contains('cooked 8 times'));
      expect(
        names(out).indexOf('Zucchini bake'),
        lessThan(names(out).indexOf('Apple tart')),
      );
    });

    test('local reasons stay out of matchReasons, which can reach a prompt', () {
      final out = WalkinRanker.rank(
        [walkinResult('Zucchini bake')],
        c,
        localRecency: WalkinRanker.indexLocalRecency([
          saved('Zucchini bake', cookCount: 8, last: old),
        ]),
        now: now,
      );
      expect(out.single.matchReasons.join(), isNot(contains('cooked')));
      expect(out.single.localReasons, isNotEmpty);
    });

    test('the join matches on name and course, ignoring case and course plurals', () {
      final out = WalkinRanker.rank(
        [
          walkinResult('Zucchini Bake', course: 'soup'),
          walkinResult('Zucchini bake', course: 'desserts'),
        ],
        c,
        localRecency: WalkinRanker.indexLocalRecency([
          saved('zucchini bake', course: 'soups', cookCount: 8, last: old),
        ]),
        now: now,
      );
      final byCourse = {for (final m in out) m.result.courseLabel: m};
      expect(byCourse['soup']!.localRecency, isNotNull);
      expect(byCourse['desserts']!.localRecency, isNull);
    });

    test('a corpus result with no local match is kept and does not rank on recency', () {
      final out = WalkinRanker.rank(
        [
          // A high corpus cookCount must not stand in for local history.
          walkinResult('Corpus favourite', cookCount: 10),
          walkinResult('Other corpus recipe'),
        ],
        c,
        now: now,
      );
      expect(names(out), ['Corpus favourite', 'Other corpus recipe']);
      expect(out.every((m) => m.localRecency == null), isTrue);
      expect(out.every((m) => m.localReasons.isEmpty), isTrue);
      expect(out.first.score, out.last.score);
    });

    test('a local match with no lastCookedAt is never treated as old', () {
      expect(WalkinRanker.forgottenFactor(null, now), 0);
      expect(
        WalkinRanker.forgottenFactor(const LocalRecency(cookCount: 10), now),
        0,
      );
    });

    test('without the signal the same local data gets no recency boost', () {
      final plain = classifier.classify('what should I make');
      final out = WalkinRanker.rank(
        [walkinResult('Alpha'), walkinResult('Beta')],
        plain,
        localRecency: WalkinRanker.indexLocalRecency([
          saved('Alpha', cookCount: 1, last: old),
          saved('Beta', cookCount: 8, last: old),
        ]),
        now: now,
      );
      expect(names(out), ['Alpha', 'Beta']);
      expect(out.every((m) => m.localReasons.isEmpty), isTrue);
    });

    test('the "asian / haven\'t had in a while" query returns no Asian cuisine', () {
      final q = classifier.classify(
        "I don't feel like Asian, what haven't I had in a while",
      );
      final out = WalkinRanker.rank(
        [
          walkinResult('Pad thai', cuisine: 'Thai'),
          walkinResult('Lasagne', cuisine: 'Italian'),
          walkinResult('Tacos', cuisine: 'Mexican'),
        ],
        q,
        localRecency: WalkinRanker.indexLocalRecency([
          saved('Pad thai', cookCount: 9, last: old),
          saved('Lasagne', cookCount: 8, last: old),
          saved('Tacos', cookCount: 1, last: old),
        ]),
        now: now,
      );
      expect(names(out), ['Lasagne', 'Tacos']);
    });
  });

  group('cuisine cap and novelty', () {
    test('no more than three from one cuisine when none is named', () {
      const c = OmniQueryClassification(type: OmniQueryType.suggestion);
      final out = WalkinRanker.rank([
        for (var i = 0; i < 10; i++)
          walkinResult('Italian $i', cuisine: 'Italian', score: 0.9 - i * 0.01),
        walkinResult('Tacos', cuisine: 'Mexican', score: 0.1),
        walkinResult('Unlabelled'),
      ], c, now: now);
      expect(out.where((m) => m.result.cuisine == 'Italian'), hasLength(3));
      expect(names(out), containsAll(['Tacos', 'Unlabelled']));
    });

    test('naming a cuisine lifts the cap', () {
      const c = OmniQueryClassification(
        type: OmniQueryType.collection,
        detectedCuisines: ['Italian'],
      );
      final out = WalkinRanker.rank([
        for (var i = 0; i < 10; i++) walkinResult('Italian $i', cuisine: 'Italian'),
      ], c, now: now);
      expect(out, hasLength(10));
    });

    test('a novelty query prefers cuisines the user has not cooked', () {
      final c = classifier.classify('something I have never made');
      final candidates = [
        walkinResult('Lasagne', cuisine: 'Italian', score: 0.8),
        walkinResult('Tacos', cuisine: 'Mexican', score: 0.7),
      ];
      final out = WalkinRanker.rank(
        candidates, c, triedCuisines: {'italian'}, now: now,
      );
      expect(names(out), ['Tacos', 'Lasagne']);
    });

    test('history is ignored when the query does not signal novelty', () {
      final c = classifier.classify('what should I make');
      final out = WalkinRanker.rank([
        walkinResult('Lasagne', cuisine: 'Italian', score: 0.8),
        walkinResult('Tacos', cuisine: 'Mexican', score: 0.7),
      ], c, triedCuisines: {'italian'}, now: now);
      expect(names(out), ['Lasagne', 'Tacos']);
    });
  });

  group('scores', () {
    test('structured scores are scaled against the batch best', () {
      const c = OmniQueryClassification(type: OmniQueryType.suggestion);
      final out = WalkinRanker.rank([
        walkinResult('Low', score: 8, source: RagMatchSource.structured),
        walkinResult('High', score: 16, source: RagMatchSource.structured),
      ], c, now: now);
      expect(names(out), ['High', 'Low']);
      expect(out.first.matchReasons, ['general match']);
    });

    test('only vector rows carry a similarity band', () {
      const c = OmniQueryClassification(type: OmniQueryType.suggestion);
      final out = WalkinRanker.rank([
        walkinResult('Vec', score: 0.8),
        walkinResult('Sql', score: 12, source: RagMatchSource.structured),
      ], c, now: now);
      final byName = {for (final m in out) m.result.name: m};
      expect(byName['Vec']!.matchReasons, ['vector match: strong']);
      expect(byName['Sql']!.result.similarityBand, isNull);
    });

    test('match reasons name cuisine, course, time and ingredient', () {
      const c = OmniQueryClassification(
        type: OmniQueryType.suggestion,
        detectedCuisines: ['Thai'],
        detectedCourse: 'mains',
        detectedIngredient: 'lime',
        maxTimeMinutes: 40,
      );
      final out = WalkinRanker.rank([
        walkinResult('Larb', cuisine: 'Thai', time: '35m', ingredients: ['lime juice']),
      ], c, now: now);
      expect(out.single.matchReasons, [
        'cuisine: Thai',
        'course: mains',
        'time: 35m, within 40 min',
        'ingredient: lime',
        'vector match: moderate',
      ]);
    });
  });
}
