enum AiProvider {
  memoix,
  openai,
  claude,
  gemini,
}

/// OFFLINE FALLBACK ONLY — not a source of truth for available models.
///
/// The live model list is fetched from each provider with the user's own key
/// (see `AiModelCatalog`). This list is used only when that fetch fails and
/// there is no cached live list. It is the only place model ids may be
/// hardcoded, and any UI showing it must label it as a fallback.
///
/// Models are ordered from most capable / recommended to least, and the order
/// is also the tiebreak when sorting live results.
const Map<AiProvider, List<String>> aiProviderModels = {
  AiProvider.memoix: [],
  // Empty on purpose. Every OpenAI id that was listed here was a GPT-5-class
  // reasoning model, which rejects temperature 0 (Memoix always sends 0 for
  // deterministic JSON). No non-reasoning id is hardcoded in its place, so the
  // OpenAI "no usable model" state shows until the live list is fetched.
  AiProvider.openai: [],
  AiProvider.claude: [
    'claude-sonnet-4-20250514',
    'claude-3-7-sonnet-20250219',
    'claude-3-5-sonnet-20241022',
    'claude-3-5-haiku-20241022',
  ],
  AiProvider.gemini: [
    'gemini-2.5-flash-lite',
    'gemini-2.5-flash',
    'gemini-2.5-flash-preview-05-20',
    'gemini-2.5-pro-preview-05-06',
  ],
};
