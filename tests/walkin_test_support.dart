import 'package:memoix/features/rag/models/rag_query_result.dart';

/// Builds a [RagQueryResult] with only the fields a test cares about.
RagQueryResult walkinResult(
  String name, {
  String course = 'mains',
  String? cuisine,
  String? time,
  int cookCount = 0,
  DateTime? lastCookedAt,
  double score = 0.5,
  RagMatchSource source = RagMatchSource.vector,
  List<String> ingredients = const [],
  String? technique,
  List<String> tags = const [],
}) {
  return RagQueryResult(
    name: name,
    courseLabel: course,
    isFavourite: false,
    cookCount: cookCount,
    isMemoix: false,
    similarityScore: score,
    lastCookedAt: lastCookedAt,
    time: time,
    cuisine: cuisine,
    ingredientNames: ingredients,
    technique: technique,
    tags: tags,
    source: source,
  );
}
