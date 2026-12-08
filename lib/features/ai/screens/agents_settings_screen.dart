import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/widgets/memoix_snackbar.dart';
import '../ai_models_provider.dart';
import '../ai_settings_provider.dart';
import '../../import/ai/ai_provider.dart';
import '../ai_provider_config.dart';
import '../services/ai_model_catalog.dart';';
import '../ai_provider_config.dart';

class AgentsSettingsScreen extends ConsumerWidget {
  const AgentsSettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(aiSettingsProvider);
    final notifier = ref.read(aiSettingsProvider.notifier);
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Agents'),
      ),
      body: ListView(
        children: [
          const SizedBox(height: 8),

          // Auto-select section
          const _SectionHeader(title: 'Behaviour'),
          SwitchListTile(
            secondary: const Icon(Icons.auto_awesome),
            title: const Text('Auto-select Provider'),
            subtitle: const Text(
              'Choose the best AI automatically based on input type',
            ),
            value: settings.autoSelectProvider,
            onChanged: notifier.setAutoSelectProvider,
          ),

          if (!settings.autoSelectProvider)
            ListTile(
              leading: const Icon(Icons.star_outline),
              title: const Text('Preferred Provider'),
              subtitle: Text(
                settings.preferredProvider != null
                    ? _providerLabel(settings.preferredProvider!)
                    : 'Not set',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _pickPreferredProvider(
                context,
                settings,
                notifier,
              ),
            ),

          const Divider(),

          // Providers section
          const _SectionHeader(title: 'Providers'),

          // NOTE: AiProvider.memoix hidden until on-device pipeline is ready
          for (final provider in AiProvider.values.where((p) => p != AiProvider.memoix)) ...[
            _ProviderTile(
              provider: provider,
              config: settings.configFor(provider),
              onToggle: (enabled) =>
                  notifier.setProviderEnabled(provider, enabled),
              onEditKey: () => _editApiKey(
                context,
                ref,
                provider,
                settings.configFor(provider),
                notifier,
              ),
            ),
            // Model selector – shown only when the provider has a key
            if (settings.configFor(provider).hasKeyStored)
              _ModelSelector(
                provider: provider,
                config: settings.configFor(provider),
                onChanged: (model) => notifier.setModel(provider, model),
              ),
          ],

          const SizedBox(height: 16),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              'Long-press a provider to edit its API key. '
              'Keys are stored securely on your device and never sent anywhere except the provider\'s own API.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),

          const SizedBox(height: 24),
        ],
      ),
    );
  }

  static String _providerLabel(AiProvider provider) {
    switch (provider) {
      case AiProvider.memoix:
        return 'Memoix';
      case AiProvider.openai:
        return 'ChatGPT (OpenAI)';
      case AiProvider.claude:
        return 'Claude (Anthropic)';
      case AiProvider.gemini:
        return 'Gemini (Google)';
    }
  }

  Future<void> _pickPreferredProvider(
    BuildContext context,
    settings,
    notifier,
  ) async {
    final selected = await showDialog<AiProvider>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Preferred Provider'),
        children: [
          RadioGroup<AiProvider>(
            groupValue: settings.preferredProvider,
            onChanged: (v) => Navigator.pop(ctx, v),
            child: Column(
              children: AiProvider.values
                  .where((p) => p != AiProvider.memoix)
                  .map((p) {
                return RadioListTile<AiProvider>(
                  title: Text(_providerLabel(p)),
                  value: p,
                );
              }).toList(),
            ),
          ),
        ],
      ),
    );

    if (selected != null) {
      notifier.setPreferredProvider(selected);
    }
  }

  Future<void> _editApiKey(
    BuildContext context,
    WidgetRef ref,
    AiProvider provider,
    AiProviderConfig config,
    AiSettingsNotifier notifier,
  ) async {
    final controller = TextEditingController();

    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${_providerLabel(provider)} API Key'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: controller,
              obscureText: true,
              decoration: InputDecoration(
                labelText: config.hasKeyStored
                    ? 'Enter new key (leave blank to keep current)'
                    : 'API Key',
              ),
            ),
            if (config.hasKeyStored) ...[
              const SizedBox(height: 8),
              Text(
                'A key is already stored.',
                style: Theme.of(ctx).textTheme.bodySmall,
              ),
            ],
          ],
        ),
        actions: [
          if (config.hasKeyStored)
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'remove'),
              child: const Text('Remove Key'),
            ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'cancel'),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'save'),
            child: const Text('Save'),
          ),
        ],
      ),
    );

    if (result == 'save') {
      final key = controller.text.trim();
      if (key.isNotEmpty) {
        await notifier.setApiKey(provider, key);
        MemoixSnackBar.showSuccess('API key saved');
        // Fetch the live model list with the new key; not awaited so the
        // screen stays responsive offline.
        unawaited(ref.read(aiModelsProvider.notifier).onKeySaved(provider));
      } else if (!config.hasKeyStored) {
        MemoixSnackBar.show('No key entered');
      }
    } else if (result == 'remove') {
      await notifier.clearApiKey(provider);
      unawaited(ref.read(aiModelsProvider.notifier).onKeyRemoved(provider));
      MemoixSnackBar.show('API key removed');
    }
  }
}

class _ProviderTile extends StatelessWidget {
  final AiProvider provider;
  final AiProviderConfig config;
  final ValueChanged<bool> onToggle;
  final VoidCallback onEditKey;

  const _ProviderTile({
    required this.provider,
    required this.config,
    required this.onToggle,
    required this.onEditKey,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onLongPress: onEditKey,
      child: SwitchListTile(
        secondary: const Icon(Icons.smart_toy_outlined),
        title: Text(_label(provider)),
        subtitle: Text(
          config.hasKeyStored
              ? 'API key configured'
              : 'No API key set — long-press to add',
        ),
        value: config.enabled,
        onChanged: onToggle,
      ),
    );
  }

  static String _label(AiProvider provider) {
    switch (provider) {
      case AiProvider.memoix:
        return 'Memoix';
      case AiProvider.openai:
        return 'ChatGPT (OpenAI)';
      case AiProvider.claude:
        return 'Claude';
      case AiProvider.gemini:
        return 'Gemini';
    }
  }
}

class _SectionHeader extends StatelessWidget {
  final String title;

  const _SectionHeader({required this.title});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      child: Text(
        title.toUpperCase(),
        style: Theme.of(context).textTheme.labelMedium?.copyWith(
              fontWeight: FontWeight.bold,
              color: Theme.of(context).colorScheme.primary,
            ),
      ),
    );
  }
}

/// Dropdown for selecting a model within a provider.
///
/// Displayed directly below the provider tile when a key is stored.
class _ModelSelector extends ConsumerStatefulWidget {
  final AiProvider provider;
  final AiProviderConfig config;
  final ValueChanged<String?> onChanged;

  const _ModelSelector({
    required this.provider,
    required this.config,
    required this.onChanged,
  });

  @override
  ConsumerState<_ModelSelector> createState() => _ModelSelectorState();
}

class _ModelSelectorState extends ConsumerState<_ModelSelector> {
  @override
  void initState() {
    super.initState();
    // Reads the cache and refetches only when it is missing or older than
    // 7 days.
    Future.microtask(
      () => ref.read(aiModelsProvider.notifier).load(widget.provider),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final modelsState = ref.watch(aiModelsProvider)[widget.provider];
    final list = modelsState?.list;
    const padding = EdgeInsets.only(left: 56, right: 16, bottom: 8);
    final mutedStyle = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );

    if (list == null) {
      return Padding(
        padding: padding,
        child: Text('Loading models…', style: mutedStyle),
      );
    }

    final models = list.models;
    final loading = modelsState?.loading ?? false;
    final selected = widget.config.selectedModel;
    final resolution = resolveAiModel(selectedModel: selected, list: list);
    final unavailable = resolution.selectedUnavailable;

    final refreshButton = Align(
      alignment: Alignment.centerRight,
      child: TextButton(
        onPressed: loading
            ? null
            : () => ref
                .read(aiModelsProvider.notifier)
                .load(widget.provider, forceRefresh: true),
        child: const Text('Refresh models'),
      ),
    );

    // No usable model (e.g. OpenAI offline with no cached list: the fallback
    // list is empty because every hardcoded OpenAI id was a reasoning model).
    if (models.isEmpty) {
      return Padding(
        padding: padding,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              loading
                  ? 'Refreshing models…'
                  : 'No usable model available. Refresh to load the live '
                      'list from the provider.',
              style: mutedStyle,
            ),
            if (unavailable)
              Text(
                '"$selected" cannot be used. Pick a replacement once the '
                'list loads.',
                style:
                    mutedStyle?.copyWith(color: theme.colorScheme.secondary),
              ),
            refreshButton,
          ],
        ),
      );
    }

    final current = unavailable ? selected! : resolution.model;

    // The stored choice stays selectable (and visible) even when the
    // provider no longer lists it.
    final items = <DropdownMenuItem<String>>[
      for (final m in models)
        DropdownMenuItem(
          value: m,
          child: Text(m, overflow: TextOverflow.ellipsis),
        ),
      if (!models.contains(current))
        DropdownMenuItem(
          value: current,
          child: Text(
            unavailable ? '$current (unavailable)' : current,
            overflow: TextOverflow.ellipsis,
            style: unavailable
                ? TextStyle(color: theme.colorScheme.secondary)
                : null,
          ),
        ),
    ];

    final status = <String>[
      if (loading)
        'Refreshing models…'
      else
        switch (list.source) {
          AiModelListSource.live => 'Live list from the provider.',
          AiModelListSource.cached =>
            'Cached list from ${_formatDate(list.fetchedAt!)}.',
          AiModelListSource.fallback =>
            'Fallback list, not a live list from the provider.',
        },
      if (!loading && list.failure != null)
        switch (list.failure!) {
          AiModelFetchFailure.invalidKey =>
            'The provider rejected this key. Replace it to load the live list.',
          AiModelFetchFailure.network =>
            'Could not reach the provider to refresh.',
          AiModelFetchFailure.other => 'Could not refresh the live list.',
        },
    ];

    return Padding(
      padding: padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          DropdownButtonFormField<String>(
            key: ValueKey(
              '${widget.provider.name}|${list.source.name}|${models.length}|'
              '$current|$unavailable',
            ),
            initialValue: current,
            decoration: InputDecoration(
              labelText: 'Model',
              isDense: true,
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            style: theme.textTheme.bodyMedium,
            isExpanded: true,
            items: items,
            onChanged: (value) {
              if (value == null) return;
              // If the user picks the default, store null to track "default"
              widget.onChanged(value == models.first ? null : value);
            },
          ),
          const SizedBox(height: 4),
          Text(status.join(' '), style: mutedStyle),
          if (unavailable)
            Text(
              '"$selected" is not offered for your key, or does not support '
              'temperature 0. Calls use ${resolution.model} until you pick a '
              'replacement.',
              style: mutedStyle?.copyWith(color: theme.colorScheme.secondary),
            ),
          refreshButton,
        ],
      ),
    );
  }

  static String _formatDate(DateTime date) {
    final d = date.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)}';
  }
}
