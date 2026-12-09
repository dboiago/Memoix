/// Cooking history for a recipe the user has saved on this device.
///
/// LOCAL ONLY. Built from the local Drift tables, used to rank Walk-in
/// results on the device, and never serialized, logged, sent to Supabase, or
/// included in an AI prompt. It is never read from a Supabase response: the
/// RAG corpus carries no per-user recency.
class LocalRecency {
  final int cookCount;
  final DateTime? lastCookedAt;

  const LocalRecency({required this.cookCount, this.lastCookedAt});
}
