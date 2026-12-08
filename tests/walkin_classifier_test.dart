import 'package:flutter_test/flutter_test.dart';
import 'package:memoix/features/rag/services/omni_query_classifier.dart';

void main() {
  const classifier = HeuristicQueryClassifier();

  group('long project', () {
    test('"I have time this weekend" prefers long recipes and sets no ceiling', () {
      final c = classifier.classify(
        'I have time this weekend to make something that takes more time',
      );
      expect(c.prefersLongProject, isTrue);
      expect(c.maxTimeMinutes, isNull);
      expect(c.hasHardFilters, isFalse);
    });

    test('each long-project phrase is recognised', () {
      for (final q in [
        'long weekend, what should I make',
        'a weekend project',
        'it is my day off',
        'I am taking my time today',
      ]) {
        expect(classifier.classify(q).prefersLongProject, isTrue, reason: q);
      }
    });

    test('lifts the default meal-time ceiling', () {
      final c = classifier.classify('I have time, what should I have for lunch?');
      expect(c.mealContext, MealContext.lunch);
      expect(c.maxTimeMinutes, isNull);
    });
  });

  group('comfort vibe', () {
    test('raining out prefers mains and soup and slow cooking, not a hard filter', () {
      final c = classifier.classify("it's raining out, what should I make");
      expect(c.preferredCourses, containsAll(['mains', 'soup']));
      expect(c.prefersSlowCooked, isTrue);
      expect(c.detectedCourse, isNull);
      expect(c.hasHardFilters, isFalse);
      expect(c.isUnmappable, isFalse);
    });

    test('cozy, warm and comfort carry the same preference', () {
      for (final q in ['something cozy', 'something warm', 'comfort food']) {
        final c = classifier.classify(q);
        expect(c.preferredCourses, containsAll(['mains', 'soup']), reason: q);
        expect(c.prefersSlowCooked, isTrue, reason: q);
        expect(c.hasHardFilters, isFalse, reason: q);
      }
    });

    test('a plain query has no slow-cooked preference', () {
      expect(classifier.classify('what should I make').prefersSlowCooked, isFalse);
    });
  });

  group('meal-time defaults', () {
    test('lunch 40, breakfast 30, snack 15', () {
      expect(classifier.classify('what should I have for lunch?').maxTimeMinutes, 40);
      expect(classifier.classify('what should I have for breakfast?').maxTimeMinutes, 30);
      expect(classifier.classify('I want a snack').maxTimeMinutes, 15);
    });

    test('an explicit time beats the default', () {
      expect(classifier.classify('lunch in 20 min').maxTimeMinutes, 20);
    });
  });

  group('cuisine exclusion', () {
    test('"I don\'t feel like Asian" excludes the region', () {
      final c = classifier.classify(
        "I don't feel like Asian, what haven't I had in a while",
      );
      expect(c.excludeCuisine, 'asian');
      expect(c.hasHardFilters, isTrue);
      expect(c.excludedCuisineNames, containsAll(['japanese', 'thai', 'korean']));
      expect(c.excludedCuisineNames, isNot(contains('italian')));
    });

    test('"sick of Italian" excludes and never also requires Italian', () {
      final c = classifier.classify('sick of Italian');
      expect(c.excludeCuisine, 'italian');
      expect(c.detectedCuisines ?? const <String>[], isEmpty);
    });

    test('"tired of Thai food" excludes Thai', () {
      expect(classifier.classify('tired of Thai food').excludeCuisine, 'thai');
    });

    test('a non-cuisine after "no" excludes nothing', () {
      expect(classifier.classify('no dairy please').excludeCuisine, isNull);
    });

    test('cuisineMatchesTerm handles names and regions', () {
      expect(cuisineMatchesTerm('Japanese', 'asian'), isTrue);
      expect(cuisineMatchesTerm('Thai', 'thai'), isTrue);
      expect(cuisineMatchesTerm('Italian', 'asian'), isFalse);
      expect(cuisineMatchesTerm(null, 'asian'), isFalse);
    });
  });

  group('recency signal', () {
    test('forgotten phrases set wantsForgotten and not wantsUntried', () {
      for (final q in [
        "what haven't I had in a while",
        "something I haven't made in a while",
        'show me something forgotten',
      ]) {
        final c = classifier.classify(q);
        expect(c.wantsForgotten, isTrue, reason: q);
        expect(c.wantsUntried, isFalse, reason: q);
      }
    });

    test('untried phrases set wantsUntried and not wantsForgotten', () {
      final c = classifier.classify('something I have never made');
      expect(c.wantsUntried, isTrue);
      expect(c.wantsForgotten, isFalse);
    });

    test('a plain query surfaces no recency signal', () {
      expect(classifier.classify('what should I make').wantsForgotten, isFalse);
    });
  });
}
