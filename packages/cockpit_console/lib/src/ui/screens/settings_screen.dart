import 'package:cockpit_console/i18n/strings.g.dart';
import 'package:cockpit_console/src/providers/agent_presets.dart';
import 'package:cockpit_console/src/providers/core_providers.dart';
import 'package:cockpit_console/src/providers/preferences_store.dart';
import 'package:cockpit_console/src/theme/console_colors.dart';
import 'package:cockpit_console/src/theme/console_shapes.dart';
import 'package:cockpit_console/src/ui/navigation/console_nav.dart';
import 'package:cockpit_console/src/ui/widgets/console_form_controls.dart';
import 'package:cockpit_console/src/ui/widgets/screen_scaffold.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

/// Settings screen exposing all persisted Cockpit Console preference groups:
/// appearance & locale, daemon authorization policy, workspace history, and
/// ACP assistant defaults.
final class SettingsScreen extends HookConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = context.consoleColors;
    final themeMode = ref.watch(themeProvider);
    final localeMode = ref.watch(consoleLocaleProvider);
    final fontScale = ref.watch(fontScaleProvider);
    final sidebarCollapsed = ref.watch(sidebarCollapsedProvider);
    final daemon = ref.watch(daemonProvider);
    final workspaceId = ref.watch(selectedWorkspaceIdProvider);
    final prefsAsync = ref.watch(preferencesProvider);
    final prefs = prefsAsync.value;
    final prefsRevision = useState(0);
    final strings = context.t.settings;

    Future<void> updatePrefs(
      Future<void> Function(PreferencesStore store) action,
    ) async {
      final store = await ref.read(preferencesProvider.future);
      await action(store);
      if (context.mounted) prefsRevision.value++;
    }

    return ScreenScaffold(
      title: strings.title,
      subtitle: strings.subtitle,
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 780),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _SettingsSection(
                  icon: LucideIcons.palette,
                  title: strings.appearanceTitle,
                  description: strings.appearanceDescription,
                  children: [
                    _SettingRow(
                      label: strings.themeLabel,
                      control: SegmentedButton<ThemeMode>(
                        showSelectedIcon: false,
                        segments: [
                          ButtonSegment(
                            value: ThemeMode.system,
                            label: Text(strings.themeSystem),
                          ),
                          ButtonSegment(
                            value: ThemeMode.light,
                            label: Text(strings.themeLight),
                          ),
                          ButtonSegment(
                            value: ThemeMode.dark,
                            label: Text(strings.themeDark),
                          ),
                        ],
                        selected: {themeMode},
                        onSelectionChanged: (selection) => ref
                            .read(themeProvider.notifier)
                            .set(selection.first),
                      ),
                    ),
                    Divider(height: 1, color: theme.dividerColor),
                    _SettingRow(
                      label: strings.languageLabel,
                      control: SizedBox(
                        width: 220,
                        child: ConsoleDropdownField<ConsoleLocaleMode>(
                          key: ValueKey(localeMode),
                          initialValue: localeMode,
                          items: [
                            DropdownMenuItem(
                              value: ConsoleLocaleMode.system,
                              child: Text(context.t.language.system),
                            ),
                            DropdownMenuItem(
                              value: ConsoleLocaleMode.english,
                              child: Text(context.t.language.english),
                            ),
                            DropdownMenuItem(
                              value: ConsoleLocaleMode.simplifiedChinese,
                              child: Text(context.t.language.simplifiedChinese),
                            ),
                          ],
                          onChanged: (mode) {
                            if (mode != null) {
                              ref
                                  .read(consoleLocaleProvider.notifier)
                                  .set(mode);
                            }
                          },
                        ),
                      ),
                    ),
                    Divider(height: 1, color: theme.dividerColor),
                    _SettingRow(
                      label: strings.fontScaleLabel(
                        percent: (fontScale * 100).round(),
                      ),
                      control: SizedBox(
                        width: 240,
                        child: Slider(
                          key: const ValueKey('settings-font-scale'),
                          value: fontScale,
                          min: 0.85,
                          max: 1.3,
                          divisions: 9,
                          label: '${(fontScale * 100).round()}%',
                          onChanged: ref.read(fontScaleProvider.notifier).set,
                        ),
                      ),
                    ),
                    Divider(height: 1, color: theme.dividerColor),
                    SwitchListTile(
                      key: const ValueKey('settings-sidebar-collapsed'),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 4,
                      ),
                      title: Text(
                        strings.sidebarCollapsedTitle,
                        style: theme.textTheme.bodyMedium,
                      ),
                      subtitle: Text(
                        strings.sidebarCollapsedDescription,
                        style: theme.textTheme.bodySmall,
                      ),
                      value: sidebarCollapsed,
                      onChanged: ref
                          .read(sidebarCollapsedProvider.notifier)
                          .set,
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                _SettingsSection(
                  icon: LucideIcons.shieldAlert,
                  title: strings.daemonTitle,
                  description: strings.daemonDescription,
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Wrap(
                            spacing: 12,
                            runSpacing: 8,
                            alignment: WrapAlignment.spaceBetween,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              SegmentedButton<CockpitAuthorizationMode>(
                                key: const ValueKey('settings-daemon-policy'),
                                showSelectedIcon: false,
                                segments: [
                                  ButtonSegment(
                                    value: CockpitAuthorizationMode.restricted,
                                    label: Text(strings.policyRestricted),
                                  ),
                                  ButtonSegment(
                                    value: CockpitAuthorizationMode.yolo,
                                    label: Text(strings.policyYolo),
                                  ),
                                ],
                                selected: {
                                  daemon.effectiveRequestedAuthorizationMode,
                                },
                                onSelectionChanged: (selection) => ref
                                    .read(daemonProvider.notifier)
                                    .setAuthorizationMode(selection.first),
                              ),
                              FilledButton.icon(
                                key: const ValueKey('settings-daemon-apply'),
                                onPressed: daemon.busy
                                    ? null
                                    : () => daemon.running
                                          ? ref
                                                .read(daemonProvider.notifier)
                                                .restart(
                                                  authorizationMode: daemon
                                                      .effectiveRequestedAuthorizationMode,
                                                )
                                          : ref
                                                .read(daemonProvider.notifier)
                                                .start(
                                                  authorizationMode: daemon
                                                      .effectiveRequestedAuthorizationMode,
                                                ),
                                icon: daemon.busy
                                    ? const SizedBox.square(
                                        dimension: 14,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      )
                                    : Icon(
                                        daemon.running
                                            ? LucideIcons.rotateCw
                                            : LucideIcons.play,
                                        size: 14,
                                      ),
                                label: Text(
                                  daemon.running
                                      ? strings.restartWithPolicy
                                      : strings.startWithPolicy,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Container(
                            padding: const EdgeInsets.all(10),
                            decoration: ConsoleShapes.decoration(
                              color:
                                  daemon.effectiveRequestedAuthorizationMode ==
                                      CockpitAuthorizationMode.yolo
                                  ? colors.warningSubtle
                                  : colors.surface2,
                              borderColor:
                                  daemon.effectiveRequestedAuthorizationMode ==
                                      CockpitAuthorizationMode.yolo
                                  ? colors.warning.withValues(alpha: 0.3)
                                  : theme.dividerColor,
                              radius: ConsoleShapes.smallRadius,
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  daemon.effectiveRequestedAuthorizationMode ==
                                          CockpitAuthorizationMode.yolo
                                      ? strings.policyYoloHint
                                      : strings.policyRestrictedHint,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color:
                                        daemon.effectiveRequestedAuthorizationMode ==
                                            CockpitAuthorizationMode.yolo
                                        ? colors.warningFg
                                        : colors.inkSecondary,
                                  ),
                                ),
                                if (daemon.hasPendingAuthorizationMode) ...[
                                  const SizedBox(height: 6),
                                  Text(
                                    key: const ValueKey(
                                      'settings-daemon-pending-notice',
                                    ),
                                    strings.pendingPolicyNotice(
                                      live:
                                          daemon.authorizationMode ==
                                              CockpitAuthorizationMode.yolo
                                          ? strings.policyYolo
                                          : strings.policyRestricted,
                                      pending:
                                          daemon.pendingAuthorizationMode ==
                                              CockpitAuthorizationMode.yolo
                                          ? strings.policyYolo
                                          : strings.policyRestricted,
                                    ),
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: colors.warningFg,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          if (daemon.error case final error?) ...[
                            const SizedBox(height: 8),
                            Text(
                              error,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.error,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                _SettingsSection(
                  icon: LucideIcons.folderClock,
                  title: strings.workspaceTitle,
                  description: strings.workspaceDescription,
                  children: [
                    _SettingRow(
                      label: strings.activeWorkspaceLabel,
                      control: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            workspaceId ?? context.t.common.notSet,
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontFamily: workspaceId == null
                                  ? null
                                  : 'monospace',
                            ),
                          ),
                          const SizedBox(width: 8),
                          TextButton(
                            onPressed: () => ref
                                .read(navProvider.notifier)
                                .go(ConsoleNavDestination.workspaces),
                            child: Text(context.t.nav.projects),
                          ),
                        ],
                      ),
                    ),
                    Divider(height: 1, color: theme.dividerColor),
                    _SettingRow(
                      label: strings.recentDocumentsLabel(
                        count: prefs?.recentDocuments.length ?? 0,
                      ),
                      control: Text(
                        prefs == null || prefs.recentDocuments.isEmpty
                            ? strings.noneRecorded
                            : prefs.recentDocuments.first,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontFamily: 'monospace',
                          color: colors.inkSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                _SettingsSection(
                  icon: LucideIcons.sparkles,
                  title: strings.acpTitle,
                  description: strings.acpDescription,
                  children: [
                    SwitchListTile(
                      key: const ValueKey('settings-auto-attach-mcp'),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 4,
                      ),
                      title: Text(
                        strings.autoAttachMcpTitle,
                        style: theme.textTheme.bodyMedium,
                      ),
                      subtitle: Text(
                        strings.autoAttachMcpDescription,
                        style: theme.textTheme.bodySmall,
                      ),
                      value: prefs?.autoAttachCockpitMcp ?? true,
                      onChanged: prefs == null
                          ? null
                          : (value) => updatePrefs(
                              (store) => store.setAutoAttachCockpitMcp(value),
                            ),
                    ),
                    Divider(height: 1, color: theme.dividerColor),
                    _SettingRow(
                      label: strings.defaultAgentLabel,
                      control: SizedBox(
                        width: 220,
                        child: ConsoleDropdownField<String>(
                          key: ValueKey(prefs?.lastAgentId),
                          initialValue: findAgentPreset(prefs?.lastAgentId)?.id,
                          hintText: context.t.ai.chooseAgent,
                          items: [
                            for (final preset in agentPresets)
                              DropdownMenuItem(
                                value: preset.id,
                                child: Text(preset.name),
                              ),
                          ],
                          onChanged: prefs == null
                              ? null
                              : (id) => updatePrefs(
                                  (store) => store.setLastAgentId(id),
                                ),
                        ),
                      ),
                    ),
                    Divider(height: 1, color: theme.dividerColor),
                    _SettingRow(
                      label: strings.lastWorkingDirLabel,
                      control: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 320),
                        child: Text(
                          prefs?.lastSessionCwd ?? context.t.common.notSet,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.end,
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontFamily: prefs?.lastSessionCwd == null
                                ? null
                                : 'monospace',
                            color: colors.inkSecondary,
                          ),
                        ),
                      ),
                    ),
                    Divider(height: 1, color: theme.dividerColor),
                    _SettingRow(
                      label: strings.chatHistoryLabel(
                        count: prefs?.chatHistory.length ?? 0,
                      ),
                      control: OutlinedButton.icon(
                        key: const ValueKey('settings-clear-chat-history'),
                        onPressed: prefs == null || prefs.chatHistory.isEmpty
                            ? null
                            : () async {
                                await updatePrefs(
                                  (store) => store.clearChatHistory(),
                                );
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(strings.chatHistoryCleared),
                                    ),
                                  );
                                }
                              },
                        icon: const Icon(LucideIcons.trash2, size: 14),
                        label: Text(strings.clearChatHistory),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

final class _SettingsSection extends StatelessWidget {
  const _SettingsSection({
    required this.icon,
    required this.title,
    required this.description,
    required this.children,
  });

  final IconData icon;
  final String title;
  final String description;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(icon, size: 15, color: theme.colorScheme.onSurfaceVariant),
            const SizedBox(width: 8),
            Text(
              title,
              style: theme.textTheme.titleSmall?.copyWith(fontSize: 13),
            ),
          ],
        ),
        const SizedBox(height: 3),
        Text(
          description,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 8),
        Material(
          color: theme.colorScheme.surfaceContainerLow,
          shape: ConsoleShapes.border(
            side: BorderSide(color: theme.dividerColor),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        ),
      ],
    );
  }
}

final class _SettingRow extends StatelessWidget {
  const _SettingRow({required this.label, required this.control});

  final String label;
  final Widget control;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth < 460) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: Theme.of(context).textTheme.bodyMedium),
                const SizedBox(height: 8),
                control,
              ],
            );
          }
          return Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ),
              const SizedBox(width: 16),
              control,
            ],
          );
        },
      ),
    );
  }
}
