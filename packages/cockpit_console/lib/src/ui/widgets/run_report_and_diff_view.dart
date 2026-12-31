import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:cockpit_console/i18n/strings.g.dart';
import 'package:cockpit_console/src/theme/console_colors.dart';
import 'package:cockpit_console/src/theme/console_shapes.dart';
import 'package:cockpit_console/src/ui/widgets/console_form_controls.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

/// Four interactive comparison modes matching Cockpit's VisualMatcher v2 report.
enum DualImageDiffMode { sideBySide, curtain, onionSkin, diff }

/// A baseline/actual screenshot artifact pair discovered inside a run's artifacts.
final class ScreenshotComparisonPair {
  const ScreenshotComparisonPair({
    required this.name,
    required this.baseline,
    required this.actual,
    this.diff,
  });

  final String name;
  final CockpitArtifactResource baseline;
  final CockpitArtifactResource actual;
  final CockpitArtifactResource? diff;
}

bool isImageArtifact(CockpitArtifactResource artifact) =>
    artifact.mediaType.startsWith('image/');

/// Pairs baseline/expected and actual screenshot artifacts by normalized stem
/// name. Explicit `diff` artifacts with a matching stem attach automatically.
List<ScreenshotComparisonPair> findScreenshotComparisonPairs(
  List<CockpitArtifactResource> artifacts,
) {
  final images = artifacts.where(isImageArtifact).toList(growable: false);
  final baselines = <String, CockpitArtifactResource>{};
  final actuals = <String, CockpitArtifactResource>{};
  final diffs = <String, CockpitArtifactResource>{};

  for (final artifact in images) {
    final fileName = artifact.relativePath.split('/').last;
    final stem = _stripExtension(fileName).toLowerCase();
    final baselineKey = _stripSuffix(stem, const [
      '-baseline',
      '_baseline',
      '.baseline',
      '-expected',
      '_expected',
      '.expected',
      '-golden',
      '_golden',
      '.golden',
    ]);
    if (baselineKey != null) {
      baselines.putIfAbsent(baselineKey, () => artifact);
      continue;
    }
    final actualKey = _stripSuffix(stem, const [
      '-actual',
      '_actual',
      '.actual',
      '-current',
      '_current',
      '.current',
    ]);
    if (actualKey != null) {
      actuals.putIfAbsent(actualKey, () => artifact);
      continue;
    }
    final diffKey = _stripSuffix(stem, const ['-diff', '_diff', '.diff']);
    if (diffKey != null) {
      diffs.putIfAbsent(diffKey, () => artifact);
    }
  }

  final pairs = <ScreenshotComparisonPair>[];
  for (final entry in baselines.entries) {
    final actual = actuals[entry.key];
    if (actual == null) continue;
    pairs.add(
      ScreenshotComparisonPair(
        name: entry.key,
        baseline: entry.value,
        actual: actual,
        diff: diffs[entry.key],
      ),
    );
  }
  return List<ScreenshotComparisonPair>.unmodifiable(pairs);
}

String _stripExtension(String fileName) {
  final dot = fileName.lastIndexOf('.');
  return dot <= 0 ? fileName : fileName.substring(0, dot);
}

String? _stripSuffix(String stem, List<String> suffixes) {
  for (final suffix in suffixes) {
    if (stem.endsWith(suffix) && stem.length > suffix.length) {
      return stem.substring(0, stem.length - suffix.length);
    }
  }
  return null;
}

/// Structured suite report view showing summary counts, optional shard info,
/// and expandable per-case attempt breakdowns.
final class RunReportPanel extends StatelessWidget {
  const RunReportPanel({required this.report, super.key});

  final CockpitTestSuiteReport report;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = context.consoleColors;
    final counts = report.counts;
    final strings = context.t.runs.report;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _ReportBadge(
              label: strings.total,
              value: '${counts.total}',
              color: colors.info,
            ),
            _ReportBadge(
              label: strings.passed,
              value: '${counts.passed}',
              color: colors.success,
            ),
            _ReportBadge(
              label: strings.failed,
              value: '${counts.failed}',
              color: counts.failed > 0 ? colors.errorColor : colors.inkTertiary,
            ),
            if (counts.blocked > 0)
              _ReportBadge(
                label: strings.blocked,
                value: '${counts.blocked}',
                color: colors.warning,
              ),
            if (counts.skipped > 0)
              _ReportBadge(
                label: strings.skipped,
                value: '${counts.skipped}',
                color: colors.inkSecondary,
              ),
            _ReportBadge(
              label: strings.duration,
              value: '${report.durationMs}ms',
              color: colors.inkSecondary,
            ),
            if (report.shard case final shard?)
              _ReportBadge(
                label: strings.shard,
                value: '${shard.index}/${shard.total}',
                color: colors.accent,
              ),
          ],
        ),
        const SizedBox(height: 16),
        if (report.cases.isEmpty)
          Container(
            padding: const EdgeInsets.all(20),
            decoration: ConsoleShapes.decoration(
              color: theme.colorScheme.surfaceContainerLow,
              borderColor: theme.dividerColor,
            ),
            child: Text(
              strings.noCases,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.inkSecondary,
              ),
            ),
          )
        else
          for (final testCase in report.cases) ...[
            _CaseReportCard(testCase: testCase),
            const SizedBox(height: 8),
          ],
      ],
    );
  }
}

final class _ReportBadge extends StatelessWidget {
  const _ReportBadge({
    required this.label,
    required this.value,
    required this.color,
  });

  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: ConsoleShapes.decoration(
        color: color.withValues(alpha: 0.1),
        borderColor: color.withValues(alpha: 0.25),
        radius: ConsoleShapes.smallRadius,
      ),
      child: Text(
        '$label $value',
        style: Theme.of(context).textTheme.labelSmall?.copyWith(color: color),
      ),
    );
  }
}

final class _CaseReportCard extends StatelessWidget {
  const _CaseReportCard({required this.testCase});

  final CockpitTestCaseReport testCase;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = context.consoleColors;
    final strings = context.t.runs.report;
    final outcomeColor = switch (testCase.outcome) {
      CockpitRunOutcome.passed => colors.success,
      CockpitRunOutcome.failed => theme.colorScheme.error,
      CockpitRunOutcome.blocked => colors.warning,
      _ => colors.inkSecondary,
    };

    return Container(
      decoration: ConsoleShapes.decoration(
        color: theme.colorScheme.surfaceContainerLow,
        borderColor: theme.dividerColor,
      ),
      child: ExpansionTile(
        initiallyExpanded: testCase.outcome != CockpitRunOutcome.passed,
        tilePadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
        childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        leading: Icon(
          testCase.outcome == CockpitRunOutcome.passed
              ? LucideIcons.checkCircle2
              : testCase.outcome == CockpitRunOutcome.failed
              ? LucideIcons.xCircle
              : LucideIcons.minusCircle,
          size: 16,
          color: outcomeColor,
        ),
        title: Text(
          testCase.caseId,
          style: theme.textTheme.labelLarge?.copyWith(fontFamily: 'monospace'),
        ),
        subtitle: Text(
          '${testCase.targetId} · ${testCase.outcome.name} · '
          '${strings.attempts(n: testCase.attempts.length)}',
          style: theme.textTheme.labelSmall?.copyWith(
            color: colors.inkSecondary,
          ),
        ),
        children: [
          for (final attempt in testCase.attempts)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Container(
                padding: const EdgeInsets.all(10),
                decoration: ConsoleShapes.decoration(
                  color: theme.colorScheme.surfaceContainerLowest,
                  borderColor: theme.dividerColor,
                  radius: ConsoleShapes.smallRadius,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          strings.attemptNumber(n: attempt.number),
                          style: theme.textTheme.labelMedium,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '${attempt.outcome.name} · ${attempt.durationMs}ms',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colors.inkSecondary,
                          ),
                        ),
                      ],
                    ),
                    if (attempt.failure case final failure?) ...[
                      const SizedBox(height: 6),
                      SelectableText(
                        '${failure.primary.code}: ${failure.primary.message}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.error,
                          fontFamily: 'monospace',
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Interactive dual-image comparison widget supporting Side-by-side, Curtain
/// slider, Onion-skin opacity, and pixel-level RGB Diff views.
final class DualImageDiffView extends HookWidget {
  const DualImageDiffView({
    required this.imageArtifacts,
    required this.loadBytes,
    this.initialPairs = const <ScreenshotComparisonPair>[],
    super.key,
  });

  final List<CockpitArtifactResource> imageArtifacts;
  final Future<Uint8List> Function(CockpitArtifactResource artifact) loadBytes;
  final List<ScreenshotComparisonPair> initialPairs;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = context.consoleColors;
    final strings = context.t.runs.diff;
    final mode = useState(DualImageDiffMode.sideBySide);
    final sliderValue = useState(0.5);
    final defaultBaselineId = initialPairs.isNotEmpty
        ? initialPairs.first.baseline.artifactId
        : imageArtifacts.isNotEmpty
        ? imageArtifacts.first.artifactId
        : null;
    final defaultActualId = initialPairs.isNotEmpty
        ? initialPairs.first.actual.artifactId
        : imageArtifacts.length >= 2
        ? imageArtifacts[1].artifactId
        : null;
    final baselineId = useState<String?>(defaultBaselineId);
    final actualId = useState<String?>(defaultActualId);

    final baselineArtifact =
        imageArtifacts
            .where((artifact) => artifact.artifactId == baselineId.value)
            .firstOrNull ??
        imageArtifacts
            .where((artifact) => artifact.artifactId == defaultBaselineId)
            .firstOrNull ??
        imageArtifacts.firstOrNull;
    final actualArtifact =
        imageArtifacts
            .where((artifact) => artifact.artifactId == actualId.value)
            .firstOrNull ??
        imageArtifacts
            .where((artifact) => artifact.artifactId == defaultActualId)
            .firstOrNull ??
        (imageArtifacts.length >= 2 ? imageArtifacts[1] : null);
    final effectiveBaselineId = baselineArtifact?.artifactId;
    final effectiveActualId = actualArtifact?.artifactId;
    final matchedPair = initialPairs
        .where(
          (pair) =>
              pair.baseline.artifactId == effectiveBaselineId &&
              pair.actual.artifactId == effectiveActualId,
        )
        .firstOrNull;
    final diffCache =
        useRef<
          Map<(String, String), ({Uint8List pngBytes, double changedFraction})>
        >(<(String, String), ({Uint8List pngBytes, double changedFraction})>{});

    useEffect(() {
      if (baselineId.value != effectiveBaselineId) {
        baselineId.value = effectiveBaselineId;
      }
      if (actualId.value != effectiveActualId) {
        actualId.value = effectiveActualId;
      }
      return null;
    }, [effectiveBaselineId, effectiveActualId]);

    final baselineBytes = useState<Uint8List?>(null);
    final actualBytes = useState<Uint8List?>(null);
    final diffBytes = useState<Uint8List?>(null);
    final diffRatio = useState<double?>(null);
    final loading = useState(false);
    final error = useState<String?>(null);

    useEffect(() {
      var cancelled = false;
      if (baselineArtifact == null || actualArtifact == null) {
        baselineBytes.value = null;
        actualBytes.value = null;
        diffBytes.value = null;
        diffRatio.value = null;
        error.value = null;
        return null;
      }
      loading.value = true;
      error.value = null;
      unawaited(() async {
        try {
          final loadedBaseline = await loadBytes(baselineArtifact);
          final loadedActual = await loadBytes(actualArtifact);
          Uint8List? loadedDiff;
          double? computedRatio;
          if (matchedPair?.diff case final explicitDiff?) {
            loadedDiff = await loadBytes(explicitDiff);
          } else {
            final cacheKey = (
              baselineArtifact.artifactId,
              actualArtifact.artifactId,
            );
            final cached = diffCache.value[cacheKey];
            if (cached != null) {
              loadedDiff = cached.pngBytes;
              computedRatio = cached.changedFraction;
            } else {
              final computed = await computeImageDiffPng(
                loadedBaseline,
                loadedActual,
              );
              if (computed != null) {
                diffCache.value[cacheKey] = computed;
                loadedDiff = computed.pngBytes;
                computedRatio = computed.changedFraction;
              }
            }
          }
          if (cancelled || !context.mounted) return;
          baselineBytes.value = loadedBaseline;
          actualBytes.value = loadedActual;
          diffBytes.value = loadedDiff;
          diffRatio.value = computedRatio;
        } on Object catch (loadError) {
          if (cancelled || !context.mounted) return;
          error.value = '$loadError';
        } finally {
          if (!cancelled && context.mounted) {
            loading.value = false;
          }
        }
      }());
      return () => cancelled = true;
    }, [effectiveBaselineId, effectiveActualId, matchedPair?.diff?.artifactId]);

    if (imageArtifacts.length < 2) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            strings.needTwoImages,
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.inkSecondary,
            ),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Wrap(
            spacing: 12,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SegmentedButton<DualImageDiffMode>(
                key: const ValueKey('dual-image-diff-mode'),
                showSelectedIcon: false,
                segments: [
                  ButtonSegment(
                    value: DualImageDiffMode.sideBySide,
                    label: Text(strings.sideBySide),
                  ),
                  ButtonSegment(
                    value: DualImageDiffMode.curtain,
                    label: Text(strings.curtain),
                  ),
                  ButtonSegment(
                    value: DualImageDiffMode.onionSkin,
                    label: Text(strings.onionSkin),
                  ),
                  ButtonSegment(
                    value: DualImageDiffMode.diff,
                    label: Text(strings.diff),
                  ),
                ],
                selected: {mode.value},
                onSelectionChanged: (selection) => mode.value = selection.first,
              ),
              SizedBox(
                width: 200,
                child: ConsoleDropdownField<String>(
                  key: ValueKey(
                    'diff-baseline-${baselineArtifact?.artifactId}',
                  ),
                  initialValue: baselineArtifact?.artifactId,
                  label: strings.baseline,
                  items: [
                    for (final artifact in imageArtifacts)
                      DropdownMenuItem(
                        value: artifact.artifactId,
                        child: Text(
                          artifact.relativePath.split('/').last,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: (value) => baselineId.value = value,
                ),
              ),
              SizedBox(
                width: 200,
                child: ConsoleDropdownField<String>(
                  key: ValueKey('diff-actual-${actualArtifact?.artifactId}'),
                  initialValue: actualArtifact?.artifactId,
                  label: strings.actual,
                  items: [
                    for (final artifact in imageArtifacts)
                      DropdownMenuItem(
                        value: artifact.artifactId,
                        child: Text(
                          artifact.relativePath.split('/').last,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: (value) => actualId.value = value,
                ),
              ),
              if (diffRatio.value case final ratio?)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: ConsoleShapes.decoration(
                    color: ratio == 0
                        ? colors.successSubtle
                        : colors.warningSubtle,
                    radius: ConsoleShapes.smallRadius,
                  ),
                  child: Text(
                    strings.changedPixels(
                      percent: (ratio * 100).toStringAsFixed(2),
                    ),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: ratio == 0 ? colors.successFg : colors.warningFg,
                    ),
                  ),
                ),
            ],
          ),
        ),
        if (mode.value == DualImageDiffMode.curtain ||
            mode.value == DualImageDiffMode.onionSkin)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Text(
                  mode.value == DualImageDiffMode.curtain
                      ? strings.splitPosition
                      : strings.opacity,
                  style: theme.textTheme.labelSmall,
                ),
                Expanded(
                  child: Slider(
                    key: const ValueKey('dual-image-diff-slider'),
                    value: sliderValue.value,
                    onChanged: (value) => sliderValue.value = value,
                  ),
                ),
                Text(
                  '${(sliderValue.value * 100).round()}%',
                  style: theme.textTheme.labelSmall?.copyWith(
                    fontFamily: 'monospace',
                  ),
                ),
              ],
            ),
          ),
        Divider(height: 1, color: theme.dividerColor),
        Expanded(
          child: loading.value
              ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
              : error.value != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      error.value!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.error,
                      ),
                    ),
                  ),
                )
              : baselineBytes.value == null || actualBytes.value == null
              ? const SizedBox.shrink()
              : Padding(
                  padding: const EdgeInsets.all(16),
                  child: _ComparisonCanvas(
                    mode: mode.value,
                    position: sliderValue.value,
                    baseline: baselineBytes.value!,
                    actual: actualBytes.value!,
                    diff: diffBytes.value,
                    baselineLabel: strings.baseline,
                    actualLabel: strings.actual,
                    diffUnavailableLabel: strings.diffUnavailable,
                  ),
                ),
        ),
      ],
    );
  }
}

final class _ComparisonCanvas extends StatelessWidget {
  const _ComparisonCanvas({
    required this.mode,
    required this.position,
    required this.baseline,
    required this.actual,
    required this.diff,
    required this.baselineLabel,
    required this.actualLabel,
    required this.diffUnavailableLabel,
  });

  final DualImageDiffMode mode;
  final double position;
  final Uint8List baseline;
  final Uint8List actual;
  final Uint8List? diff;
  final String baselineLabel;
  final String actualLabel;
  final String diffUnavailableLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return switch (mode) {
      DualImageDiffMode.sideBySide => Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: _LabeledImageFrame(label: baselineLabel, bytes: baseline),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: _LabeledImageFrame(label: actualLabel, bytes: actual),
          ),
        ],
      ),
      DualImageDiffMode.curtain => LayoutBuilder(
        builder: (context, constraints) {
          final splitX = constraints.maxWidth * position;
          return Stack(
            fit: StackFit.expand,
            children: [
              Image.memory(baseline, fit: BoxFit.contain),
              ClipRect(
                clipper: _HorizontalSplitClipper(position),
                child: Image.memory(actual, fit: BoxFit.contain),
              ),
              Positioned(
                left: splitX - 1,
                top: 0,
                bottom: 0,
                child: Container(width: 2, color: theme.colorScheme.primary),
              ),
            ],
          );
        },
      ),
      DualImageDiffMode.onionSkin => Stack(
        fit: StackFit.expand,
        children: [
          Image.memory(baseline, fit: BoxFit.contain),
          Opacity(
            opacity: position,
            child: Image.memory(actual, fit: BoxFit.contain),
          ),
        ],
      ),
      DualImageDiffMode.diff =>
        diff == null
            ? Center(
                child: Text(
                  diffUnavailableLabel,
                  style: theme.textTheme.bodySmall,
                ),
              )
            : Image.memory(diff!, fit: BoxFit.contain),
    };
  }
}

final class _LabeledImageFrame extends StatelessWidget {
  const _LabeledImageFrame({required this.label, required this.bytes});

  final String label;
  final Uint8List bytes;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      decoration: ConsoleShapes.decoration(
        color: theme.colorScheme.surfaceContainerLowest,
        borderColor: theme.dividerColor,
      ),
      padding: const EdgeInsets.all(8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(label, style: theme.textTheme.labelSmall),
          const SizedBox(height: 6),
          Expanded(child: Image.memory(bytes, fit: BoxFit.contain)),
        ],
      ),
    );
  }
}

final class _HorizontalSplitClipper extends CustomClipper<Rect> {
  const _HorizontalSplitClipper(this.fraction);

  final double fraction;

  @override
  Rect getClip(Size size) =>
      Rect.fromLTWH(0, 0, size.width * fraction.clamp(0.0, 1.0), size.height);

  @override
  bool shouldReclip(covariant _HorizontalSplitClipper oldClipper) =>
      oldClipper.fraction != fraction;
}

/// Decodes two images using `dart:ui` and renders an RGBA pixel-diff PNG where
/// matching pixels stay dimmed and differing pixels highlight in magenta.
Future<({Uint8List pngBytes, double changedFraction})?> computeImageDiffPng(
  Uint8List baselineBytes,
  Uint8List actualBytes,
) async {
  ui.Image? baseImage;
  ui.Image? actualImage;
  ui.Image? diffImage;
  try {
    final baseCodec = await ui.instantiateImageCodec(baselineBytes);
    final actualCodec = await ui.instantiateImageCodec(actualBytes);
    try {
      baseImage = (await baseCodec.getNextFrame()).image;
      actualImage = (await actualCodec.getNextFrame()).image;
    } finally {
      baseCodec.dispose();
      actualCodec.dispose();
    }
    final baseWidth = baseImage.width;
    final baseHeight = baseImage.height;
    final actualWidth = actualImage.width;
    final actualHeight = actualImage.height;
    final baseData = await baseImage.toByteData(
      format: ui.ImageByteFormat.rawRgba,
    );
    final actualData = await actualImage.toByteData(
      format: ui.ImageByteFormat.rawRgba,
    );
    if (baseData == null || actualData == null) return null;
    final basePixels = baseData.buffer.asUint8List(
      baseData.offsetInBytes,
      baseData.lengthInBytes,
    );
    final actualPixels = actualData.buffer.asUint8List(
      actualData.offsetInBytes,
      actualData.lengthInBytes,
    );
    final diffPixels = await Isolate.run(
      () => _computeDiffPixels(
        basePixels,
        baseWidth,
        baseHeight,
        actualPixels,
        actualWidth,
        actualHeight,
      ),
    );

    final completer = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      diffPixels.rgba,
      diffPixels.width,
      diffPixels.height,
      ui.PixelFormat.rgba8888,
      completer.complete,
    );
    diffImage = await completer.future;
    final encoded = await diffImage.toByteData(format: ui.ImageByteFormat.png);
    if (encoded == null) return null;
    return (
      pngBytes: encoded.buffer.asUint8List(),
      changedFraction: diffPixels.changedFraction,
    );
  } on Object {
    return null;
  } finally {
    baseImage?.dispose();
    actualImage?.dispose();
    diffImage?.dispose();
  }
}

({Uint8List rgba, int width, int height, double changedFraction})
_computeDiffPixels(
  Uint8List basePixels,
  int baseWidth,
  int baseHeight,
  Uint8List actualPixels,
  int actualWidth,
  int actualHeight,
) {
  final width = baseWidth > actualWidth ? baseWidth : actualWidth;
  final height = baseHeight > actualHeight ? baseHeight : actualHeight;
  final out = Uint8List(width * height * 4);
  var changed = 0;
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final outIdx = (y * width + x) * 4;
      final inBase = x < baseWidth && y < baseHeight;
      final inActual = x < actualWidth && y < actualHeight;
      if (!inBase || !inActual) {
        out[outIdx] = 255;
        out[outIdx + 1] = 45;
        out[outIdx + 2] = 149;
        out[outIdx + 3] = 255;
        changed++;
        continue;
      }
      final bIdx = (y * baseWidth + x) * 4;
      final aIdx = (y * actualWidth + x) * 4;
      final dr = (basePixels[bIdx] - actualPixels[aIdx]).abs();
      final dg = (basePixels[bIdx + 1] - actualPixels[aIdx + 1]).abs();
      final db = (basePixels[bIdx + 2] - actualPixels[aIdx + 2]).abs();
      final da = (basePixels[bIdx + 3] - actualPixels[aIdx + 3]).abs();
      if (dr + dg + db + da > 0) {
        out[outIdx] = 255;
        out[outIdx + 1] = 45;
        out[outIdx + 2] = 149;
        out[outIdx + 3] = 255;
        changed++;
      } else {
        final luma =
            ((basePixels[bIdx] * 30 +
                    basePixels[bIdx + 1] * 59 +
                    basePixels[bIdx + 2] * 11) ~/
                100) ~/
            2;
        out[outIdx] = luma;
        out[outIdx + 1] = luma;
        out[outIdx + 2] = luma;
        out[outIdx + 3] = 255;
      }
    }
  }
  final total = width * height;
  return (
    rgba: out,
    width: width,
    height: height,
    changedFraction: total == 0 ? 0.0 : changed / total,
  );
}
