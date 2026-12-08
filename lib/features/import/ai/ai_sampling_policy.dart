import 'ai_provider.dart';

/// Whether a request to [provider] / [model] should include a `temperature`
/// field. This is the only place that decision is made; the provider clients
/// call it and nothing else about sampling is decided here.
///
/// When this returns `false` the field is omitted entirely, never replaced by
/// a different value. Determinism of recipe output comes from structured JSON
/// output and the system prompt; temperature is sent only where the model
/// still accepts it.
///
/// Rules are version-based so a new model family needs no list update. A
/// future model that slips past them is caught by the one-time retry in
/// `MemoixAiService`.
bool shouldSendTemperature(AiProvider provider, String model) {
  final id = model.toLowerCase();
  switch (provider) {
    case AiProvider.openai:
      return !_openAiOmitsTemperature.hasMatch(id);
    case AiProvider.claude:
      return !_claudeOmitsTemperature(id);
    case AiProvider.gemini:
      return !_geminiOmitsTemperature(id);
    case AiProvider.memoix:
      return true;
  }
}

/// OpenAI reasoning models (o1, o3, o4 and the GPT-5 / GPT-6 generations,
/// including suffixed variants such as o3-mini, gpt-5-mini and gpt-5.1) only
/// accept the default temperature of 1, and reject any other value with a 400.
final RegExp _openAiOmitsTemperature = RegExp(r'^(o1|o3|o4|gpt-5|gpt-6)');

/// Anthropic's migration guides reject non-default `temperature` (with
/// `top_p` and `top_k`) on Claude 4.7 and later, so it is omitted for
/// claude-(opus|sonnet|haiku)-<major>[-<minor>] at 4.7 or above.
///
/// The minor part is one or two digits, so a dated id such as
/// claude-sonnet-4-20250514 reads as 4.0, not 4.20250514. Older naming
/// (claude-3-5-sonnet-...) does not match and keeps sending temperature.
bool _claudeOmitsTemperature(String id) {
  final match =
      RegExp(r'^claude-(?:opus|sonnet|haiku)-(\d+)(?:[.-](\d{1,2})(?!\d))?')
          .firstMatch(id);
  if (match == null) return false;
  final major = int.parse(match.group(1)!);
  final minor = int.tryParse(match.group(2) ?? '') ?? 0;
  return major > 4 || (major == 4 && minor >= 7);
}

/// Google deprecates `temperature`, `top_p` and `top_k` from Gemini 3.6 Flash
/// and 3.5 Flash-Lite: they are ignored now and will return an HTTP 400 in
/// future generations. So it is omitted from Gemini 3.5 onwards, and still
/// sent for Gemini 3.1 and earlier (including 2.5 Flash / Pro).
bool _geminiOmitsTemperature(String id) {
  final match = RegExp(r'^gemini-(\d+)(?:\.(\d+))?').firstMatch(id);
  if (match == null) return false;
  final major = int.parse(match.group(1)!);
  final minor = int.tryParse(match.group(2) ?? '') ?? 0;
  return major > 3 || (major == 3 && minor >= 5);
}
