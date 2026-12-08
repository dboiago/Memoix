import 'package:flutter_test/flutter_test.dart';
import 'package:memoix/features/import/ai/walkin_reason_line_prompt.dart';
import 'package:memoix/features/rag/models/rag_query_result.dart';
import 'package:memoix/features/rag/services/walkin_ranker.dart';

import 'walkin_test_support.dart';

void main() {
  const vibe = "it's raining out, what should I make";

  group('sanitize', () {
    test('keeps a dry, short line', () {
      expect(
        WalkinReasonLinePrompt.sanitize("This one's been waiting.", query: vibe),
        "This one's been waiting.",
      );
    });

    test('rejects banned words', () {
      for (final w in [
        'delicious', 'amazing', 'perfect', 'great', 'wonderful', 'tasty',
        'comforting', 'flavorful',
      ]) {
        expect(
          WalkinReasonLinePrompt.sanitize('A $w braise.', query: vibe),
          isNull,
          reason: w,
        );
      }
    });

    test('rejects more than twelve words', () {
      const thirteen = 'one two three four five six seven eight nine ten eleven twelve thirteen';
      expect(WalkinReasonLinePrompt.sanitize(thirteen, query: vibe), isNull);
    });

    test('rejects a pantry claim the query did not make', () {
      expect(
        WalkinReasonLinePrompt.sanitize('Already have the mushrooms for this.', query: vibe),
        isNull,
      );
    });

    test('allows a pantry-style line when the query names the ingredient', () {
      expect(
        WalkinReasonLinePrompt.sanitize(
          'Already have the mushrooms for this.',
          query: 'something with mushrooms',
        ),
        'Already have the mushrooms for this.',
      );
    });

    test('rejects an empty line', () {
      expect(WalkinReasonLinePrompt.sanitize('  ', query: vibe), isNull);
    });
  });

  group('prompt', () {
    test('forbids invented pantry claims', () {
      expect(
        WalkinReasonLinePrompt.buildSystemPrompt(),
        contains('Never claim the user has an ingredient'),
      );
    });

    test('user message carries match reasons, and a band only for vector rows', () {
      final matches = [
        WalkinMatch(
          result: walkinResult('Short rib', cuisine: 'French', time: '3h'),
          score: 1,
          matchReasons: const ['vector match: strong'],
        ),
        WalkinMatch(
          result: walkinResult(
            'Pho',
            course: 'soup',
            source: RagMatchSource.structured,
            score: 14,
          ),
          score: 1,
          matchReasons: const ['course: soup'],
        ),
      ];
      final text = WalkinReasonLinePrompt.buildUserMessage(vibe, matches);
      expect(text, contains('Short rib | mains | French | 3h |'));
      expect(text, contains('matched on: vector match: strong'));
      expect(text, contains('matched on: course: soup'));
      expect(text, isNot(contains('match: weak')));
    });
  });
}
