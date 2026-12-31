import 'dart:io';

import 'package:cockpit_console/i18n/strings.g.dart';
import 'package:cockpit_console/src/providers/interaction_recorder_provider.dart';
import 'package:cockpit_console/src/theme/console_colors.dart';
import 'package:cockpit_console/src/theme/console_shapes.dart';
import 'package:cockpit_console/src/ui/widgets/console_copy_button.dart';
import 'package:cockpit_console/src/ui/widgets/console_form_controls.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

/// Command area of the recorder page: start/pause/resume/stop with the
/// optional recording name, the live status line, and inline errors.
///
/// Enablement follows the recorder phase matrix; every command additionally
/// requires a live recorder connection and no command in flight.
final class InteractionRecorderControls extends StatefulWidget {
  const InteractionRecorderControls({
    required this.state,
    required this.onStart,
    required this.onPause,
    required this.onResume,
    required this.onStop,
    this.onCaptureWorldChanged,
    this.onGenerateAssertionsChanged,
    super.key,
  });

  final InteractionRecorderState state;
  final ValueChanged<String?> onStart;
  final VoidCallback onPause;
  final VoidCallback onResume;
  final VoidCallback onStop;
  final ValueChanged<bool>? onCaptureWorldChanged;
  final ValueChanged<bool>? onGenerateAssertionsChanged;

  @override
  State<InteractionRecorderControls> createState() =>
      _InteractionRecorderControlsState();
}

final class _InteractionRecorderControlsState
    extends State<InteractionRecorderControls> {
  final TextEditingController _nameController = TextEditingController();

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final theme = Theme.of(context);
    final colors = context.consoleColors;
    final connected = state.connected;
    final interactive = connected && !state.commandBusy;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton.icon(
                onPressed: state.canStart && interactive
                    ? () => widget.onStart(
                        _nameController.text.trim().isEmpty
                            ? null
                            : _nameController.text.trim(),
                      )
                    : null,
                icon: const Icon(LucideIcons.play, size: 14),
                label: Text(context.t.recorder.start),
              ),
              OutlinedButton.icon(
                onPressed: state.canPause && interactive
                    ? widget.onPause
                    : null,
                icon: const Icon(LucideIcons.pause, size: 14),
                label: Text(context.t.recorder.pause),
              ),
              OutlinedButton.icon(
                onPressed: state.canResume && interactive
                    ? widget.onResume
                    : null,
                icon: const Icon(LucideIcons.play, size: 14),
                label: Text(context.t.recorder.resume),
              ),
              OutlinedButton.icon(
                onPressed: state.canStop && interactive ? widget.onStop : null,
                icon: const Icon(LucideIcons.square, size: 14),
                label: Text(context.t.recorder.stop),
              ),
              if (state.canStart)
                SizedBox(
                  width: 220,
                  child: ConsoleTextField(
                    controller: _nameController,
                    label: context.t.recorder.nameLabel,
                  ),
                ),
            ],
          ),
          if (widget.onCaptureWorldChanged != null ||
              widget.onGenerateAssertionsChanged != null) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                if (widget.onCaptureWorldChanged case final onChanged?)
                  FilterChip(
                    key: const ValueKey('recorder-capture-world'),
                    label: Text(context.t.recorder.captureWorld),
                    selected: state.captureWorld,
                    onSelected: state.commandBusy ? null : onChanged,
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                if (widget.onGenerateAssertionsChanged case final onChanged?)
                  FilterChip(
                    key: const ValueKey('recorder-generate-assertions'),
                    label: Text(context.t.recorder.generateAssertions),
                    selected: state.generateAssertions,
                    onSelected: state.commandBusy ? null : onChanged,
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
              ],
            ),
          ],
          const SizedBox(height: 10),
          Text(
            context.t.recorder.statusLine(
              phase: _phaseLabel(context, state.phase),
              steps: context.t.recorder.stepCount(n: state.stepCount),
              unresolved: context.t.recorder.unresolvedCount(
                n: state.unresolvedCount,
              ),
            ),
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.inkSecondary,
            ),
          ),
          if (state.connectionError != null) ...[
            const SizedBox(height: 6),
            Text(
              state.connectionError!,
              style: theme.textTheme.bodySmall?.copyWith(color: colors.errorFg),
            ),
          ],
          if (state.commandError != null) ...[
            const SizedBox(height: 6),
            Text(
              state.commandError!,
              style: theme.textTheme.bodySmall?.copyWith(color: colors.errorFg),
            ),
          ],
        ],
      ),
    );
  }
}

/// Live step list, newest last and auto-scrolled to the newest step.
final class InteractionRecorderTimeline extends StatefulWidget {
  const InteractionRecorderTimeline({required this.steps, super.key});

  final List<CockpitInteractionStep> steps;

  @override
  State<InteractionRecorderTimeline> createState() =>
      _InteractionRecorderTimelineState();
}

final class _InteractionRecorderTimelineState
    extends State<InteractionRecorderTimeline> {
  final ScrollController _scrollController = ScrollController();
  int _observedStepCount = 0;

  @override
  void didUpdateWidget(covariant InteractionRecorderTimeline oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.steps.length > _observedStepCount) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scrollController.hasClients) return;
        _scrollController.position.jumpTo(
          _scrollController.position.maxScrollExtent,
        );
        // A lazily built list settles its extent one frame after the jump;
        // follow once more so the newest step is actually in view.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_scrollController.hasClients) return;
          _scrollController.position.jumpTo(
            _scrollController.position.maxScrollExtent,
          );
        });
      });
    }
    _observedStepCount = widget.steps.length;
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = context.consoleColors;
    if (widget.steps.isEmpty) {
      return Center(
        child: Text(
          context.t.recorder.timelineEmpty,
          style: theme.textTheme.bodySmall?.copyWith(color: colors.inkTertiary),
        ),
      );
    }
    return ListView.builder(
      controller: _scrollController,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      itemCount: widget.steps.length,
      itemBuilder: (context, index) {
        final step = widget.steps[index];
        final settledAfterMs = step.settledAfterMs;
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            children: [
              _KindBadge(kind: step.kind),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      step.locatorCandidates.isEmpty
                          ? context.t.recorder.unresolvedStep
                          : step.locatorCandidates.first.selector,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontFamily: 'monospace',
                        color: step.locatorCandidates.isEmpty
                            ? colors.inkTertiary
                            : colors.inkPrimary,
                      ),
                    ),
                    if (step.annotation != null)
                      Text(
                        step.annotation!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.inkSecondary,
                        ),
                      ),
                  ],
                ),
              ),
              if (settledAfterMs != null) ...[
                const SizedBox(width: 8),
                Text(
                  context.t.recorder.settledAfter(ms: settledAfterMs),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colors.successFg,
                  ),
                ),
              ],
              const SizedBox(width: 8),
              Text(
                step.stepId,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: colors.inkTertiary,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

enum _ExportTab { caseYaml, worldYaml }

/// Export area: preview of the case YAML (and optional Recorder 2.0 world YAML)
/// with copy, save, and replay-command actions.
final class InteractionRecorderExportPane extends StatefulWidget {
  const InteractionRecorderExportPane({
    required this.document,
    required this.canExport,
    required this.exporting,
    required this.fileName,
    required this.onExport,
    this.worldDocument,
    this.worldFileName,
    this.generatedAssertionCount = 0,
    super.key,
  });

  final String? document;
  final String? worldDocument;
  final String? worldFileName;
  final int generatedAssertionCount;
  final bool canExport;
  final bool exporting;
  final String? fileName;
  final VoidCallback onExport;

  @override
  State<InteractionRecorderExportPane> createState() =>
      _InteractionRecorderExportPaneState();
}

final class _InteractionRecorderExportPaneState
    extends State<InteractionRecorderExportPane> {
  _ExportTab _tab = _ExportTab.caseYaml;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = context.consoleColors;
    final hasWorld = widget.worldDocument != null;
    final activeTab = hasWorld ? _tab : _ExportTab.caseYaml;
    final activeDocument = activeTab == _ExportTab.worldYaml
        ? widget.worldDocument
        : widget.document;
    final activeFileName = activeTab == _ExportTab.worldYaml
        ? (widget.worldFileName ?? 'recorded-flow.world.yaml')
        : (widget.fileName ?? 'recorded-flow.yaml');
    final copyLabel = activeTab == _ExportTab.worldYaml
        ? context.t.recorder.copyWorldYaml
        : context.t.recorder.copyYaml;
    final copiedLabel = activeTab == _ExportTab.worldYaml
        ? context.t.recorder.worldYamlCopied
        : context.t.recorder.yamlCopied;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Wrap(
            spacing: 4,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            alignment: WrapAlignment.spaceBetween,
            children: [
              Text(
                context.t.recorder.exportTitle,
                style: theme.textTheme.labelLarge,
              ),
              if (widget.generatedAssertionCount > 0)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: ConsoleShapes.decoration(
                    color: colors.successSubtle,
                    radius: ConsoleShapes.smallRadius,
                  ),
                  child: Text(
                    context.t.recorder.assertionsBadge(
                      n: widget.generatedAssertionCount,
                    ),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colors.successFg,
                    ),
                  ),
                ),
              OutlinedButton.icon(
                onPressed: widget.canExport && !widget.exporting
                    ? widget.onExport
                    : null,
                icon: widget.exporting
                    ? const SizedBox.square(
                        dimension: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(LucideIcons.fileDown, size: 14),
                label: Text(context.t.recorder.export),
              ),
              if (activeDocument != null) ...[
                ConsoleCopyButton(
                  text: activeDocument,
                  copyLabel: copyLabel,
                  copiedLabel: copiedLabel,
                  variant: ConsoleCopyButtonVariant.labeled,
                ),
                OutlinedButton.icon(
                  onPressed: () => _save(
                    context,
                    document: activeDocument,
                    fileName: activeFileName,
                  ),
                  icon: const Icon(LucideIcons.save, size: 14),
                  label: Text(context.t.recorder.save),
                ),
              ],
            ],
          ),
        ),
        if (hasWorld)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: SegmentedButton<_ExportTab>(
              key: const ValueKey('recorder-export-tabs'),
              showSelectedIcon: false,
              segments: [
                ButtonSegment(
                  value: _ExportTab.caseYaml,
                  label: Text(context.t.recorder.caseYamlTab),
                ),
                ButtonSegment(
                  value: _ExportTab.worldYaml,
                  label: Text(context.t.recorder.worldYamlTab),
                ),
              ],
              selected: {activeTab},
              onSelectionChanged: (selection) =>
                  setState(() => _tab = selection.first),
            ),
          ),
        Divider(height: 1, color: theme.dividerColor),
        Expanded(
          child: activeDocument == null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      context.t.recorder.exportHint,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.inkTertiary,
                      ),
                    ),
                  ),
                )
              : SingleChildScrollView(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SelectableText(
                        activeDocument,
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 12,
                        ),
                      ),
                      if (activeTab == _ExportTab.caseYaml) ...[
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.all(8),
                          decoration: ConsoleShapes.decoration(
                            color: colors.surface2,
                            radius: ConsoleShapes.smallRadius,
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  context.t.recorder.verifyCommand(
                                    file: activeFileName,
                                  ),
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    fontFamily: 'monospace',
                                    color: colors.inkSecondary,
                                  ),
                                ),
                              ),
                              ConsoleCopyButton(
                                text: 'cockpit verify --case $activeFileName',
                                copyLabel: context.t.common.copy,
                                copiedLabel: context.t.recorder.yamlCopied,
                                iconSize: 13,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
        ),
      ],
    );
  }

  /// Mirrors the runs screen artifact save: native save panel, then an
  /// inline-adjacent confirmation through the shell's snackbar.
  Future<void> _save(
    BuildContext context, {
    required String document,
    required String fileName,
  }) async {
    final destination = await FilePicker.saveFile(
      dialogTitle: context.t.recorder.saveDocument,
      fileName: fileName,
    );
    if (destination == null || !context.mounted) return;
    try {
      await File(destination).writeAsString('$document\n', flush: true);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(context.t.recorder.documentSaved(path: destination)),
          ),
        );
      }
    } on Object catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              context.t.recorder.saveFailed(error: error.toString()),
            ),
          ),
        );
      }
    }
  }
}

final class _KindBadge extends StatelessWidget {
  const _KindBadge({required this.kind});

  final CockpitInteractionStepKind kind;

  @override
  Widget build(BuildContext context) {
    final colors = context.consoleColors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: ConsoleShapes.decoration(
        color: colors.surface2,
        radius: ConsoleShapes.smallRadius,
      ),
      child: Text(
        _kindLabel(context, kind),
        style: Theme.of(
          context,
        ).textTheme.labelSmall?.copyWith(color: colors.inkSecondary),
      ),
    );
  }
}

String _kindLabel(BuildContext context, CockpitInteractionStepKind kind) =>
    switch (kind) {
      CockpitInteractionStepKind.tap => context.t.recorder.kind.tap,
      CockpitInteractionStepKind.longPress => context.t.recorder.kind.longPress,
      CockpitInteractionStepKind.text => context.t.recorder.kind.text,
      CockpitInteractionStepKind.scroll => context.t.recorder.kind.scroll,
      CockpitInteractionStepKind.routeChange =>
        context.t.recorder.kind.routeChange,
      CockpitInteractionStepKind.back => context.t.recorder.kind.back,
      CockpitInteractionStepKind.marker => context.t.recorder.kind.marker,
      CockpitInteractionStepKind.note => context.t.recorder.kind.note,
    };

String _phaseLabel(BuildContext context, CockpitRecorderPhase phase) =>
    switch (phase) {
      CockpitRecorderPhase.idle => context.t.recorder.phase.idle,
      CockpitRecorderPhase.recording => context.t.recorder.phase.recording,
      CockpitRecorderPhase.paused => context.t.recorder.phase.paused,
      CockpitRecorderPhase.stopped => context.t.recorder.phase.stopped,
    };
