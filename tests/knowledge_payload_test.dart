import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:memoix/core/models/knowledge_payload.dart';
import 'package:memoix/features/recipes/models/recipe.dart';

void main() {
  test('a KnowledgePayload never carries lastCookedAt, even when it is set locally', () {
    final recipe = Recipe.create(
      uuid: 'local-uuid',
      name: 'Braised short ribs',
      course: 'mains',
      isFavourite: true,
      rating: 4,
      cookCount: 8,
      lastCookedAt: DateTime(2026, 1, 15),
    );
    final payload = KnowledgePayload(
      recipe: recipe,
      metadata: const {'deviceLocale': 'en_CA', 'appVersion': 'test'},
      lineageHash: 'lineage',
      contentHash: 'content',
      pairedRecipes: const [],
    );

    final json = payload.toJson();
    final body = json['recipe'] as Map<String, dynamic>;

    expect(body.containsKey('lastCookedAt'), isFalse);
    expect(body.containsKey('last_cooked_at'), isFalse);
    final encoded = jsonEncode(json).toLowerCase();
    expect(encoded.contains('lastcookedat'), isFalse);
    expect(encoded.contains('last_cooked_at'), isFalse);
    expect(encoded.contains('2026-01-15'), isFalse);

    // The signals the corpus does carry are unchanged.
    expect(body['cookCount'], 8);
    expect(body['isFavourite'], isTrue);
    expect(body['rating'], 4);
  });
}
