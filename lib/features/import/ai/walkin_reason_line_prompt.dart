import '../../../features/rag/services/walkin_ranker.dart';

/// Prompt builder for the walk-in section BYOK reason-line generation pass.
///
/// All methods are pure static helpers — no state, no I/O.
class WalkinReasonLinePrompt {
  WalkinReasonLinePrompt._();

  static const List<String> _bannedWords = [
    'delicious', 'amazing', 'perfect', 'great', 'wonderful', 'tasty',
    'comforting', 'flavorful',
  ];

  /// Phrases that claim pantry state. Only allowed when the query itself
  /// names an ingredient.
  static const List<String> _pantryPhrases = [
    'already have', 'in your pantry', 'in your fridge', 'you have',
    'you already', 'on hand',
  ];

  static const int _maxReasonWords = 12;

  /// Returns [reason] trimmed, or null when it breaks the reason-line rules:
  /// empty, over twelve words, a banned word, or an invented pantry claim.
  static String? sanitize(String reason, {required String query}) {
    final text = reason.trim();
    if (text.isEmpty) return null;
    if (text.split(RegExp(r'\s+')).length > _maxReasonWords) return null;

    final lower = text.toLowerCase();
    for (final word in _bannedWords) {
      if (RegExp('\\b$word\\b').hasMatch(lower)) return null;
    }

    final queryNamesIngredient =
        RegExp(r'\b(?:with|use up|using|got)\s+[a-z]+', caseSensitive: false)
            .hasMatch(query);
    if (!queryNamesIngredient && _pantryPhrases.any(lower.contains)) {
      return null;
    }
    return text;
  }

  static String buildSystemPrompt() {
    return r'''You are a culinary assistant embedded in Memoix. Given a user query and retrieved recipe candidates, write one short observation explaining the match for each candidate.

Voice and tone — match these examples exactly:
"This one's been waiting."
"Marked as a favourite. Apparently forgotten."
"Saved for a reason. Presumably."
"Made this before. Results unclear."
"No strong opinion on this one. Could be worse."
"Frozen grapes."
"Uses the fennel before it dies."
"Already have the mushrooms for this."

The last two examples apply only when the query explicitly mentions an ingredient or a time constraint on produce. Do not infer pantry state.

Rules:
- Dry, specific, deadpan
- Observational, not promotional
- Never enthusiastic or emotionally supportive
- Shorter is better — four to eight words is ideal, twelve is the ceiling
- Reference actual ingredients, cuisine, or technique when the match is strong enough to warrant it
- If the match is weak or the query is vague, prefer understated ambiguity over invented reasoning
- Do not invent user history, preferences, or pantry state unless explicitly present in the query or provided metadata
- Never claim the user has an ingredient unless the query names that ingredient
- Never use: delicious, amazing, perfect, great, wonderful, tasty, comforting, flavorful
- Output valid JSON only. No markdown, commentary, headings, or trailing text

Response format:
{
  "reasons": [
    { "name": "Recipe Name", "reason": "Reason here." }
  ]
}''';
  }

  static String buildUserMessage(String query, List<WalkinMatch> matches) {
    final buffer = StringBuffer();
    buffer.writeln('Query: $query');
    buffer.writeln();
    buffer.writeln('Candidates:');
    for (final m in matches) {
      final r = m.result;
      final cuisine = r.cuisine ?? '—';
      final time = r.time ?? '—';
      final ingredients = r.ingredientNames.join(', ');
      buffer.writeln(
        '${r.name} | ${r.courseLabel} | $cuisine | $time | $ingredients | '
        'matched on: ${m.matchReasons.join('; ')}',
      );
    }
    return buffer.toString();
  }
}
