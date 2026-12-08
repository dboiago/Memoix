import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import '../import/ai/ai_provider.dart';
import 'services/ai_model_catalog.dart';

final aiModelCatalogProvider = Provider<AiModelCatalog>((ref) {
  return AiModelCatalog();
});

class AiModelsState {
  /// `null` until the first load for the provider completes.
  final AiModelList? list;
  final bool loading;

  const AiModelsState({this.list, this.loading = false});
}

/// Model lists for the Settings → Agents screen, keyed by provider.
final aiModelsProvider = StateNotifierProvider<AiModelsNotifier,
    Map<AiProvider, AiModelsState>>((ref) {
  return AiModelsNotifier(ref.watch(aiModelCatalogProvider));
});

class AiModelsNotifier extends StateNotifier<Map<AiProvider, AiModelsState>> {
  AiModelsNotifier(this._catalog) : super(const {});

  final AiModelCatalog _catalog;
  final Map<AiProvider, int> _generation = {};

  /// Loads the list for [provider] from cache, refetching when it is missing
  /// or older than 7 days. [forceRefresh] always refetches.
  Future<void> load(AiProvider provider, {bool forceRefresh = false}) async {
    final current = state[provider];
    if (current?.loading ?? false) {
      if (!forceRefresh) return;
    }

    final generation = (_generation[provider] ?? 0) + 1;
    _generation[provider] = generation;
    state = {
      ...state,
      provider: AiModelsState(list: current?.list, loading: true),
    };

    final list = await _catalog.load(provider, forceRefresh: forceRefresh);
    if (!mounted || _generation[provider] != generation) return;
    state = {...state, provider: AiModelsState(list: list)};
  }

  /// Call after a new key is saved: the previous key's list is discarded and
  /// the list is fetched with the new key.
  Future<void> onKeySaved(AiProvider provider) async {
    await _catalog.clearCache(provider);
    if (!mounted) return;
    state = {...state}..remove(provider);
    await load(provider, forceRefresh: true);
  }

  /// Call after a key is removed.
  Future<void> onKeyRemoved(AiProvider provider) async {
    _generation[provider] = (_generation[provider] ?? 0) + 1;
    await _catalog.clearCache(provider);
    if (!mounted) return;
    state = {...state}..remove(provider);
  }
}
