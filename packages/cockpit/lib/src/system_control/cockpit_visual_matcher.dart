import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

enum CockpitVisualComparisonMode { exact, perceptual }

CockpitVisualComparisonMode parseCockpitVisualComparisonMode(Object? raw) =>
    switch (raw) {
      null || 'exact' => CockpitVisualComparisonMode.exact,
      'perceptual' => CockpitVisualComparisonMode.perceptual,
      _ => throw FormatException(
        'comparisonMode must be exact or perceptual, got "$raw".',
      ),
    };

String parseCockpitVisualCaptureLayer(Object? raw) => switch (raw) {
  null || 'auto' => 'auto',
  'flutter' => 'flutter',
  'native' => 'native',
  _ => throw FormatException(
    'captureLayer must be auto, flutter, or native, got "$raw".',
  ),
};

/// Resolves `assertScreenshot.ignoreRegions` entries into concrete regions.
///
/// Each entry may be a rect object (`x`, `y`, `w`/`width`, `h`/`height`,
/// optional `normalized`) or a selector object delegated to [resolveSelector].
Future<List<CockpitVisualIgnoreRegion>> resolveCockpitVisualIgnoreRegions(
  Object? raw, {
  required Future<CockpitVisualIgnoreRegion> Function(
    Map<String, Object?> selector,
  )
  resolveSelector,
}) async {
  if (raw == null) return const <CockpitVisualIgnoreRegion>[];
  if (raw is! List<Object?>) {
    throw const FormatException('ignoreRegions must be a list of objects.');
  }
  final regions = <CockpitVisualIgnoreRegion>[];
  for (var i = 0; i < raw.length; i += 1) {
    final entry = raw[i];
    if (entry is! Map<Object?, Object?> || entry.isEmpty) {
      throw FormatException(
        'ignoreRegions[$i] must be a non-empty rect or selector object.',
      );
    }
    final map = Map<String, Object?>.from(entry);
    final x = map['x'];
    final y = map['y'];
    final w = map['w'] ?? map['width'];
    final h = map['h'] ?? map['height'];
    if (x != null || y != null || w != null || h != null) {
      if (x is! num || y is! num || w is! num || h is! num) {
        throw FormatException(
          'ignoreRegions[$i] rect requires numeric x, y, w/width, and h/height.',
        );
      }
      if (!x.isFinite ||
          !y.isFinite ||
          !w.isFinite ||
          !h.isFinite ||
          w <= 0 ||
          h <= 0) {
        throw FormatException(
          'ignoreRegions[$i] rect values must be finite with positive size.',
        );
      }
      final normalized = map['normalized'];
      if (normalized != null && normalized is! bool) {
        throw FormatException(
          'ignoreRegions[$i].normalized must be a boolean.',
        );
      }
      regions.add(
        CockpitVisualIgnoreRegion(
          x: x.toDouble(),
          y: y.toDouble(),
          width: w.toDouble(),
          height: h.toDouble(),
          normalized: normalized == true,
        ),
      );
      continue;
    }
    regions.add(await resolveSelector(map));
  }
  return regions;
}

/// Validates and extracts a `{selector: "..."}` ignore-region entry.
///
/// Returns `null` when [map] is a structured locator object instead of a
/// selector string entry. Rejects unknown extra fields and blank selector
/// strings.
String? cockpitExtractIgnoreRegionSelector(Map<String, Object?> map) {
  if (!map.containsKey('selector')) return null;
  if (map.length > 1) {
    final extra = map.keys.where((key) => key != 'selector').toList()..sort();
    throw FormatException(
      'ignoreRegions selector entry cannot include unknown field(s): '
      '${extra.join(', ')}.',
    );
  }
  final raw = map['selector'];
  if (raw is! String || raw.trim().isEmpty) {
    throw const FormatException(
      'ignoreRegions.selector must be a non-empty string.',
    );
  }
  return raw;
}

/// Serializes visual comparison metadata for `CockpitLocatorResolution.matchedSignals`
/// so passed `assertScreenshot` steps carry interactive diff metadata into reports.
Map<String, String> cockpitVisualComparisonSignals(
  CockpitVisualComparison comparison,
) => <String, String>{
  'comparisonMode': comparison.comparisonMode.name,
  'differingPixelRatio': comparison.differingPixelRatio.toString(),
  'actualSize': jsonEncode(<String, int>{
    'width': comparison.width,
    'height': comparison.height,
  }),
  if (comparison.diffRegions.isNotEmpty)
    'diffRegions': jsonEncode(
      comparison.diffRegions
          .map((region) => region.toJson())
          .toList(growable: false),
    ),
};

void _validatePixelTolerance(double pixelTolerance) {
  if (!pixelTolerance.isFinite || pixelTolerance < 0) {
    throw ArgumentError.value(
      pixelTolerance,
      'pixelTolerance',
      'must be a finite non-negative number.',
    );
  }
}

final class CockpitVisualIgnoreRegion {
  const CockpitVisualIgnoreRegion({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    this.normalized = false,
  });

  const CockpitVisualIgnoreRegion.normalized({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
  }) : normalized = true;

  final double x;
  final double y;
  final double width;
  final double height;
  final bool normalized;

  Map<String, Object?> toJson() => <String, Object?>{
    'x': x,
    'y': y,
    'width': width,
    'height': height,
    if (normalized) 'normalized': true,
  };
}

final class CockpitVisualDiffRegion {
  const CockpitVisualDiffRegion({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    required this.differingPixels,
    required this.ratio,
  });

  final int x;
  final int y;
  final int width;
  final int height;
  final int differingPixels;
  final double ratio;

  Map<String, Object?> toJson() => <String, Object?>{
    'x': x,
    'y': y,
    'width': width,
    'height': height,
    'differingPixels': differingPixels,
    'ratio': ratio,
  };
}

final class CockpitVisualTemplateMatch {
  const CockpitVisualTemplateMatch({
    required this.matched,
    required this.similarity,
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    required this.screenshotWidth,
    required this.screenshotHeight,
    required this.templateSourcePath,
  });

  final bool matched;
  final double similarity;
  final int x;
  final int y;
  final int width;
  final int height;
  final int screenshotWidth;
  final int screenshotHeight;
  final String templateSourcePath;
}

final class CockpitVisualComparison {
  const CockpitVisualComparison({
    required this.matched,
    required this.matchingPixelRatio,
    required this.differingPixelRatio,
    required this.differingPixelCount,
    required this.totalPixelCount,
    required this.pixelTolerance,
    required this.maxDifferingPixelRatio,
    required this.width,
    required this.height,
    required this.baselineWidth,
    required this.baselineHeight,
    required this.dimensionMismatch,
    required this.actualPng,
    required this.diffPng,
    required this.baselineSourcePath,
    this.comparisonMode = CockpitVisualComparisonMode.exact,
    this.ignoredPixelCount = 0,
    this.diffRegions = const <CockpitVisualDiffRegion>[],
  });

  final bool matched;
  final double matchingPixelRatio;
  final double differingPixelRatio;
  final int differingPixelCount;
  final int totalPixelCount;
  final double pixelTolerance;
  final double maxDifferingPixelRatio;
  final int width;
  final int height;
  final int baselineWidth;
  final int baselineHeight;
  final bool dimensionMismatch;
  final Uint8List actualPng;
  final Uint8List diffPng;
  final String baselineSourcePath;
  final CockpitVisualComparisonMode comparisonMode;
  final int ignoredPixelCount;
  final List<CockpitVisualDiffRegion> diffRegions;
}

final class CockpitVisualCrop {
  const CockpitVisualCrop({
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
  });

  final double left;
  final double top;
  final double right;
  final double bottom;

  Map<String, Object?> toJson() => <String, Object?>{
    'left': left,
    'top': top,
    'right': right,
    'bottom': bottom,
  };
}

final class CockpitVisualMatcher {
  CockpitVisualMatcher({required String workspaceRoot})
    : _workspaceRoot = p.normalize(p.absolute(workspaceRoot));

  static const List<double> _templateScales = <double>[
    0.75,
    0.875,
    1,
    1.125,
    1.25,
  ];

  final String _workspaceRoot;
  late final Future<String> _canonicalWorkspaceRoot =
      _resolveCanonicalWorkspaceRoot();

  Future<CockpitVisualTemplateMatch> findTemplate({
    required String screenshotPath,
    required String templateReference,
    required double threshold,
  }) async {
    final screenshot = await _decodeFile(
      await _resolveFile(screenshotPath, workspaceRelative: false),
      'screenshot',
    );
    final templateFile = await _resolveFile(
      templateReference,
      workspaceRelative: true,
    );
    final template = await _decodeFile(templateFile, 'visual template');
    _TemplateCandidate? best;
    for (final scale in _templateScales) {
      final width = math.max(1, (template.width * scale).round());
      final height = math.max(1, (template.height * scale).round());
      if (width > screenshot.width || height > screenshot.height) continue;
      final scaled = scale == 1
          ? template
          : img.copyResize(
              template,
              width: width,
              height: height,
              interpolation: img.Interpolation.linear,
            );
      final candidate = _findBestCandidate(screenshot, scaled);
      if (best == null || candidate.similarity > best.similarity) {
        best = candidate;
      }
    }
    if (best == null) {
      throw const FormatException(
        'Visual template is larger than the screenshot at every supported scale.',
      );
    }
    return CockpitVisualTemplateMatch(
      matched: best.similarity >= threshold,
      similarity: best.similarity,
      x: best.x,
      y: best.y,
      width: best.template.width,
      height: best.template.height,
      screenshotWidth: screenshot.width,
      screenshotHeight: screenshot.height,
      templateSourcePath: templateFile.path,
    );
  }

  Future<CockpitVisualComparison> compareScreenshot({
    required String screenshotPath,
    required String baselineReference,
    double pixelTolerance = 0.1,
    double maxDifferingPixelRatio = 0.01,
    CockpitVisualCrop? crop,
    CockpitVisualComparisonMode comparisonMode =
        CockpitVisualComparisonMode.exact,
    List<CockpitVisualIgnoreRegion> ignoreRegions =
        const <CockpitVisualIgnoreRegion>[],
    int maxDiffRegions = 10,
    int diffMergeRadius = 4,
  }) async {
    _validatePixelTolerance(pixelTolerance);
    final screenshotFile = await _resolveFile(
      screenshotPath,
      workspaceRelative: false,
    );
    final baselineFile = await _resolveFile(
      baselineReference,
      workspaceRelative: true,
    );
    return _compareFiles(
      screenshotPath: screenshotFile.path,
      baselinePath: baselineFile.path,
      pixelTolerance: pixelTolerance,
      maxDifferingPixelRatio: maxDifferingPixelRatio,
      crop: crop,
      comparisonMode: comparisonMode,
      ignoreRegions: ignoreRegions,
      maxDiffRegions: maxDiffRegions,
      diffMergeRadius: diffMergeRadius,
    );
  }

  /// Runs screenshot decoding, diffing, region clustering, and PNG encoding in
  /// a background isolate so large captures do not block the caller isolate.
  Future<CockpitVisualComparison> compareScreenshotAsync({
    required String screenshotPath,
    required String baselineReference,
    double pixelTolerance = 0.1,
    double maxDifferingPixelRatio = 0.01,
    CockpitVisualCrop? crop,
    CockpitVisualComparisonMode comparisonMode =
        CockpitVisualComparisonMode.exact,
    List<CockpitVisualIgnoreRegion> ignoreRegions =
        const <CockpitVisualIgnoreRegion>[],
    int maxDiffRegions = 10,
    int diffMergeRadius = 4,
  }) async {
    _validatePixelTolerance(pixelTolerance);
    final screenshotFile = await _resolveFile(
      screenshotPath,
      workspaceRelative: false,
    );
    final baselineFile = await _resolveFile(
      baselineReference,
      workspaceRelative: true,
    );
    final capturedPath = screenshotFile.path;
    final baselinePath = baselineFile.path;
    return Isolate.run(
      () => _compareFiles(
        screenshotPath: capturedPath,
        baselinePath: baselinePath,
        pixelTolerance: pixelTolerance,
        maxDifferingPixelRatio: maxDifferingPixelRatio,
        crop: crop,
        comparisonMode: comparisonMode,
        ignoreRegions: ignoreRegions,
        maxDiffRegions: maxDiffRegions,
        diffMergeRadius: diffMergeRadius,
      ),
    );
  }

  _TemplateCandidate _findBestCandidate(img.Image source, img.Image template) {
    final anchors = _samplePoints(template, maximum: 64);
    if (anchors.isEmpty) {
      throw const FormatException('Visual template has no visible pixels.');
    }
    final searchPositions =
        (source.width - template.width + 1) *
        (source.height - template.height + 1);
    final stride = math.max(
      math.max(1, math.min(template.width, template.height) ~/ 10),
      math.sqrt(searchPositions / 50000).ceil(),
    );
    final candidates = <_TemplateCandidate>[];
    for (var y = 0; y <= source.height - template.height; y += stride) {
      for (var x = 0; x <= source.width - template.width; x += stride) {
        _retainCandidate(
          candidates,
          _TemplateCandidate(
            x: x,
            y: y,
            similarity: _scoreZncc(source, template, x, y, anchors),
            template: template,
          ),
          maximum: 8,
        );
      }
    }
    final refinedSamples = _samplePoints(template, maximum: 1024);
    _TemplateCandidate? best;
    final visited = <int>{};
    for (final candidate in candidates) {
      final minX = math.max(0, candidate.x - stride + 1);
      final maxX = math.min(
        source.width - template.width,
        candidate.x + stride - 1,
      );
      final minY = math.max(0, candidate.y - stride + 1);
      final maxY = math.min(
        source.height - template.height,
        candidate.y + stride - 1,
      );
      for (var y = minY; y <= maxY; y += 1) {
        for (var x = minX; x <= maxX; x += 1) {
          if (!visited.add(y * source.width + x)) continue;
          final refined = _TemplateCandidate(
            x: x,
            y: y,
            similarity: _scoreZncc(source, template, x, y, refinedSamples),
            template: template,
          );
          if (best == null || refined.similarity > best.similarity) {
            best = refined;
          }
        }
      }
    }
    return best ?? candidates.first;
  }

  List<(int, int)> _samplePoints(img.Image image, {required int maximum}) {
    final samples = <(int, int)>[];
    var visibleCount = 0;
    for (var y = 0; y < image.height; y += 1) {
      for (var x = 0; x < image.width; x += 1) {
        if (image.hasAlpha && image.getPixel(x, y).a == 0) continue;
        visibleCount += 1;
        if (samples.length < maximum) {
          samples.add((x, y));
          continue;
        }
        final hash = ((x * 73856093) ^ (y * 19349663)) & 0x7fffffff;
        final slot = hash % visibleCount;
        if (slot < maximum) samples[slot] = (x, y);
      }
    }
    return samples;
  }

  // Zero-Mean Normalized Cross-Correlation across RGB channels with safe
  // zero-variance fallback so flat regions do not false-match textured icons.
  double _scoreZncc(
    img.Image source,
    img.Image template,
    int offsetX,
    int offsetY,
    List<(int, int)> samples,
  ) {
    var weightSum = 0.0;
    var meanTr = 0.0;
    var meanTg = 0.0;
    var meanTb = 0.0;
    var meanSr = 0.0;
    var meanSg = 0.0;
    var meanSb = 0.0;
    for (final (x, y) in samples) {
      final expected = template.getPixel(x, y);
      final actual = source.getPixel(offsetX + x, offsetY + y);
      final weight = template.hasAlpha ? expected.aNormalized.toDouble() : 1.0;
      if (weight <= 0) continue;
      weightSum += weight;
      meanTr += expected.rNormalized * weight;
      meanTg += expected.gNormalized * weight;
      meanTb += expected.bNormalized * weight;
      meanSr += actual.rNormalized * weight;
      meanSg += actual.gNormalized * weight;
      meanSb += actual.bNormalized * weight;
    }
    if (weightSum <= 0) return 0;
    meanTr /= weightSum;
    meanTg /= weightSum;
    meanTb /= weightSum;
    meanSr /= weightSum;
    meanSg /= weightSum;
    meanSb /= weightSum;

    var covariance = 0.0;
    var varT = 0.0;
    var varS = 0.0;
    for (final (x, y) in samples) {
      final expected = template.getPixel(x, y);
      final actual = source.getPixel(offsetX + x, offsetY + y);
      final weight = template.hasAlpha ? expected.aNormalized.toDouble() : 1.0;
      if (weight <= 0) continue;
      final dtr = expected.rNormalized - meanTr;
      final dtg = expected.gNormalized - meanTg;
      final dtb = expected.bNormalized - meanTb;
      final dsr = actual.rNormalized - meanSr;
      final dsg = actual.gNormalized - meanSg;
      final dsb = actual.bNormalized - meanSb;
      covariance += (dtr * dsr + dtg * dsg + dtb * dsb) * weight;
      varT += (dtr * dtr + dtg * dtg + dtb * dtb) * weight;
      varS += (dsr * dsr + dsg * dsg + dsb * dsb) * weight;
    }

    const epsilon = 1e-6;
    if (varT < epsilon) {
      if (varS >= epsilon) return 0;
      final l1 =
          ((meanTr - meanSr).abs() +
              (meanTg - meanSg).abs() +
              (meanTb - meanSb).abs()) /
          3;
      return math.max(0.0, 1 - l1);
    }
    if (varS < epsilon) return 0;
    return (covariance / math.sqrt(varT * varS)).clamp(0.0, 1.0);
  }

  void _retainCandidate(
    List<_TemplateCandidate> candidates,
    _TemplateCandidate candidate, {
    required int maximum,
  }) {
    candidates.add(candidate);
    candidates.sort(
      (left, right) => right.similarity.compareTo(left.similarity),
    );
    if (candidates.length > maximum) candidates.removeLast();
  }

  Future<File> _resolveFile(
    String reference, {
    required bool workspaceRelative,
  }) async {
    final candidate = p.normalize(
      p.isAbsolute(reference) ? reference : p.join(_workspaceRoot, reference),
    );
    if (workspaceRelative &&
        !p.equals(candidate, _workspaceRoot) &&
        !p.isWithin(_workspaceRoot, candidate)) {
      throw const FormatException(
        'Visual asset must stay within the workspace.',
      );
    }
    final file = File(candidate);
    if (!await file.exists()) {
      throw FormatException('Visual asset does not exist: $reference');
    }
    final canonical = p.normalize(await file.resolveSymbolicLinks());
    final canonicalWorkspaceRoot = await _canonicalWorkspaceRoot;
    if (workspaceRelative &&
        !p.equals(canonical, canonicalWorkspaceRoot) &&
        !p.isWithin(canonicalWorkspaceRoot, canonical)) {
      throw const FormatException(
        'Visual asset resolves outside the workspace.',
      );
    }
    return File(canonical);
  }

  Future<String> _resolveCanonicalWorkspaceRoot() async =>
      p.normalize(await Directory(_workspaceRoot).resolveSymbolicLinks());

  Future<img.Image> _decodeFile(File file, String role) async =>
      _decodeBytes(await file.readAsBytes(), role);
}

CockpitVisualComparison _compareFiles({
  required String screenshotPath,
  required String baselinePath,
  required double pixelTolerance,
  required double maxDifferingPixelRatio,
  required CockpitVisualCrop? crop,
  required CockpitVisualComparisonMode comparisonMode,
  required List<CockpitVisualIgnoreRegion> ignoreRegions,
  required int maxDiffRegions,
  required int diffMergeRadius,
}) {
  final captured = _decodeBytes(
    File(screenshotPath).readAsBytesSync(),
    'screenshot',
  );
  final actual = crop == null ? captured : _crop(captured, crop);
  final baseline = _decodeBytes(
    File(baselinePath).readAsBytesSync(),
    'screenshot baseline',
  );
  final width = actual.width;
  final height = actual.height;
  final ignoreMask = _buildIgnoreMask(width, height, ignoreRegions);
  var ignoredPixelCount = 0;
  for (var i = 0; i < ignoreMask.length; i += 1) {
    ignoredPixelCount += ignoreMask[i];
  }
  final activePixelCount = width * height - ignoredPixelCount;

  if (width != baseline.width || height != baseline.height) {
    final diff = img.Image(width: width, height: height);
    img.fill(diff, color: img.ColorRgb8(255, 0, 255));
    final regions = maxDiffRegions > 0 && activePixelCount > 0
        ? <CockpitVisualDiffRegion>[
            CockpitVisualDiffRegion(
              x: 0,
              y: 0,
              width: width,
              height: height,
              differingPixels: activePixelCount,
              ratio: 1,
            ),
          ]
        : const <CockpitVisualDiffRegion>[];
    return CockpitVisualComparison(
      matched: false,
      matchingPixelRatio: 0,
      differingPixelRatio: activePixelCount == 0 ? 0 : 1,
      differingPixelCount: activePixelCount,
      totalPixelCount: activePixelCount,
      pixelTolerance: pixelTolerance,
      maxDifferingPixelRatio: maxDifferingPixelRatio,
      width: width,
      height: height,
      baselineWidth: baseline.width,
      baselineHeight: baseline.height,
      dimensionMismatch: true,
      actualPng: img.encodePng(actual),
      diffPng: img.encodePng(diff),
      baselineSourcePath: baselinePath,
      comparisonMode: comparisonMode,
      ignoredPixelCount: ignoredPixelCount,
      diffRegions: regions,
    );
  }

  final diff = img.Image(width: width, height: height);
  final diffMask = Uint8List(width * height);
  final rgbToleranceSquared = pixelTolerance * pixelTolerance * 3;
  final deltaEThreshold = pixelTolerance == 0 ? 0.0 : pixelTolerance * 25.0;
  final isPerceptual = comparisonMode == CockpitVisualComparisonMode.perceptual;
  var differingPixelCount = 0;

  for (var y = 0; y < height; y += 1) {
    for (var x = 0; x < width; x += 1) {
      final index = y * width + x;
      final right = baseline.getPixel(x, y);
      if (ignoreMask[index] == 1) {
        final lum = _luminance(right) * 0.22;
        diff.setPixelRgba(
          x,
          y,
          (lum * 0.75).round(),
          (lum * 0.9).round(),
          (lum * 1.45).round().clamp(0, 255),
          255,
        );
        continue;
      }

      final left = actual.getPixel(x, y);
      final differs = isPerceptual
          ? _differsPerceptually(
              actual: actual,
              baseline: baseline,
              x: x,
              y: y,
              left: left,
              right: right,
              deltaEThreshold: deltaEThreshold,
              alphaTolerance: pixelTolerance,
            )
          : _differsExactly(
              left: left,
              right: right,
              rgbToleranceSquared: rgbToleranceSquared,
              alphaTolerance: pixelTolerance,
            );

      if (differs) {
        diffMask[index] = 1;
        differingPixelCount += 1;
        diff.setPixelRgba(x, y, 255, 32, 32, 255);
      } else {
        final luminance = (_luminance(right) * 0.28).round();
        diff.setPixelRgba(x, y, luminance, luminance, luminance, 255);
      }
    }
  }

  final differingPixelRatio = activePixelCount == 0
      ? 0.0
      : differingPixelCount / activePixelCount;
  final regions = maxDiffRegions > 0 && differingPixelCount > 0
      ? _clusterDiffRegions(
          diffMask: diffMask,
          width: width,
          height: height,
          activePixelCount: activePixelCount,
          mergeRadius: math.max(0, diffMergeRadius),
          maxRegions: maxDiffRegions,
        )
      : const <CockpitVisualDiffRegion>[];

  return CockpitVisualComparison(
    matched: differingPixelRatio <= maxDifferingPixelRatio,
    matchingPixelRatio: 1 - differingPixelRatio,
    differingPixelRatio: differingPixelRatio,
    differingPixelCount: differingPixelCount,
    totalPixelCount: activePixelCount,
    pixelTolerance: pixelTolerance,
    maxDifferingPixelRatio: maxDifferingPixelRatio,
    width: width,
    height: height,
    baselineWidth: baseline.width,
    baselineHeight: baseline.height,
    dimensionMismatch: false,
    actualPng: img.encodePng(actual),
    diffPng: img.encodePng(diff),
    baselineSourcePath: baselinePath,
    comparisonMode: comparisonMode,
    ignoredPixelCount: ignoredPixelCount,
    diffRegions: regions,
  );
}

bool _differsExactly({
  required img.Pixel left,
  required img.Pixel right,
  required double rgbToleranceSquared,
  required double alphaTolerance,
}) {
  final red = left.rNormalized - right.rNormalized;
  final green = left.gNormalized - right.gNormalized;
  final blue = left.bNormalized - right.bNormalized;
  final alpha = left.aNormalized - right.aNormalized;
  if (alpha.abs() > alphaTolerance) return true;
  return (red * red + green * green + blue * blue) > rgbToleranceSquared;
}

bool _differsPerceptually({
  required img.Image actual,
  required img.Image baseline,
  required int x,
  required int y,
  required img.Pixel left,
  required img.Pixel right,
  required double deltaEThreshold,
  required double alphaTolerance,
}) {
  final lr = left.rNormalized.toDouble();
  final lg = left.gNormalized.toDouble();
  final lb = left.bNormalized.toDouble();
  final la = left.aNormalized.toDouble();
  final rr = right.rNormalized.toDouble();
  final rg = right.gNormalized.toDouble();
  final rb = right.bNormalized.toDouble();
  final ra = right.aNormalized.toDouble();
  if (lr == rr && lg == rg && lb == rb && la == ra) return false;

  final directAlphaOk = (la - ra).abs() <= alphaTolerance;
  final leftLab = _rgbToLab(lr, lg, lb);
  final rightLab = _rgbToLab(rr, rg, rb);
  if (directAlphaOk && _deltaE2000(leftLab, rightLab) <= deltaEThreshold) {
    return false;
  }

  // 1px edge anti-aliasing tolerance: only applies when baseline has a high
  // contrast edge inside the 3x3 neighborhood AND actual matches either a
  // 1px neighbor or a linear blend between the edge's contrasting endpoints.
  final minX = math.max(0, x - 1);
  final maxX = math.min(baseline.width - 1, x + 1);
  final minY = math.max(0, y - 1);
  final maxY = math.min(baseline.height - 1, y + 1);

  final neighborLin = <(double, double, double, double)>[];
  var maxPairDeltaE = 0.0;
  var matchedNeighbor = false;
  var darkLin = (_srgbToLinear(rr), _srgbToLinear(rg), _srgbToLinear(rb), ra);
  var brightLin = darkLin;
  var minLum = _linearLum(darkLin.$1, darkLin.$2, darkLin.$3);
  var maxLum = minLum;
  var minLab = rightLab;
  var maxLab = rightLab;

  for (var ny = minY; ny <= maxY; ny += 1) {
    for (var nx = minX; nx <= maxX; nx += 1) {
      final n = baseline.getPixel(nx, ny);
      final nr = n.rNormalized.toDouble();
      final ng = n.gNormalized.toDouble();
      final nb = n.bNormalized.toDouble();
      final na = n.aNormalized.toDouble();
      final nLab = _rgbToLab(nr, ng, nb);
      if (!matchedNeighbor &&
          (la - na).abs() <= alphaTolerance &&
          _deltaE2000(leftLab, nLab) <= deltaEThreshold) {
        matchedNeighbor = true;
      }
      final lin = (_srgbToLinear(nr), _srgbToLinear(ng), _srgbToLinear(nb), na);
      neighborLin.add(lin);
      final lum = _linearLum(lin.$1, lin.$2, lin.$3);
      if (lum < minLum) {
        minLum = lum;
        darkLin = lin;
        minLab = nLab;
      }
      if (lum > maxLum) {
        maxLum = lum;
        brightLin = lin;
        maxLab = nLab;
      }
    }
  }

  // Also check chroma-only high-contrast edges (same luminance, opposite hue).
  maxPairDeltaE = _deltaE2000(minLab, maxLab);
  if (maxPairDeltaE < 10.0) {
    for (var i = 0; i < neighborLin.length && maxPairDeltaE < 10.0; i += 1) {
      for (var j = i + 1; j < neighborLin.length; j += 1) {
        final pi = neighborLin[i];
        final pj = neighborLin[j];
        final d = _deltaE2000(
          _linearRgbToLab(pi.$1, pi.$2, pi.$3),
          _linearRgbToLab(pj.$1, pj.$2, pj.$3),
        );
        if (d > maxPairDeltaE) {
          maxPairDeltaE = d;
          darkLin = pi;
          brightLin = pj;
        }
      }
    }
  }
  if (maxPairDeltaE < 10.0) return true;
  if (matchedNeighbor) return false;

  // Check if actual lies on the linear RGB blend segment [darkLin, brightLin].
  final ar = _srgbToLinear(lr);
  final ag = _srgbToLinear(lg);
  final ab = _srgbToLinear(lb);
  final dr = brightLin.$1 - darkLin.$1;
  final dg = brightLin.$2 - darkLin.$2;
  final db = brightLin.$3 - darkLin.$3;
  final denom = dr * dr + dg * dg + db * db;
  if (denom > 1e-8) {
    final t =
        (((ar - darkLin.$1) * dr +
                    (ag - darkLin.$2) * dg +
                    (ab - darkLin.$3) * db) /
                denom)
            .clamp(0.0, 1.0);
    final br = darkLin.$1 + dr * t;
    final bg = darkLin.$2 + dg * t;
    final bb = darkLin.$3 + db * t;
    final ba = darkLin.$4 + (brightLin.$4 - darkLin.$4) * t;
    if ((la - ba).abs() <= alphaTolerance &&
        _deltaE2000(leftLab, _linearRgbToLab(br, bg, bb)) <= deltaEThreshold) {
      return false;
    }
  }
  return true;
}

double _luminance(img.Pixel pixel) =>
    (pixel.rNormalized * 0.2126 +
        pixel.gNormalized * 0.7152 +
        pixel.bNormalized * 0.0722) *
    255;

double _linearLum(double r, double g, double b) =>
    r * 0.2126 + g * 0.7152 + b * 0.0722;

double _srgbToLinear(double c) =>
    c <= 0.04045 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4).toDouble();

(double, double, double) _rgbToLab(double r, double g, double b) =>
    _linearRgbToLab(_srgbToLinear(r), _srgbToLinear(g), _srgbToLinear(b));

(double, double, double) _linearRgbToLab(double r, double g, double b) {
  final x = (0.4124564 * r + 0.3575761 * g + 0.1804375 * b) / 0.95047;
  final y = 0.2126729 * r + 0.7151522 * g + 0.0721750 * b;
  final z = (0.0193339 * r + 0.1191920 * g + 0.9503041 * b) / 1.08883;
  final fx = _labF(x);
  final fy = _labF(y);
  final fz = _labF(z);
  return (116 * fy - 16, 500 * (fx - fy), 200 * (fy - fz));
}

double _labF(double t) => t > 0.008856451679035631
    ? math.pow(t, 1.0 / 3.0).toDouble()
    : (7.787037037037037 * t + 16.0 / 116.0);

double _deltaE2000((double, double, double) c1, (double, double, double) c2) {
  final (l1, a1, b1) = c1;
  final (l2, a2, b2) = c2;
  final c1Mag = math.sqrt(a1 * a1 + b1 * b1);
  final c2Mag = math.sqrt(a2 * a2 + b2 * b2);
  final cBar = (c1Mag + c2Mag) * 0.5;
  final cBar7 = math.pow(cBar, 7).toDouble();
  final g = 0.5 * (1 - math.sqrt(cBar7 / (cBar7 + 6103515625.0)));

  final a1p = (1 + g) * a1;
  final a2p = (1 + g) * a2;
  final c1p = math.sqrt(a1p * a1p + b1 * b1);
  final c2p = math.sqrt(a2p * a2p + b2 * b2);

  final h1p = _hueDeg(b1, a1p);
  final h2p = _hueDeg(b2, a2p);

  final dLp = l2 - l1;
  final dCp = c2p - c1p;
  double dhp;
  if (c1p * c2p == 0) {
    dhp = 0;
  } else {
    final diff = h2p - h1p;
    if (diff.abs() <= 180) {
      dhp = diff;
    } else if (diff > 180) {
      dhp = diff - 360;
    } else {
      dhp = diff + 360;
    }
  }
  final dHp = 2 * math.sqrt(c1p * c2p) * math.sin(_degToRad(dhp * 0.5));

  final lBarP = (l1 + l2) * 0.5;
  final cBarP = (c1p + c2p) * 0.5;
  double hBarP;
  if (c1p * c2p == 0) {
    hBarP = h1p + h2p;
  } else if ((h1p - h2p).abs() <= 180) {
    hBarP = (h1p + h2p) * 0.5;
  } else if (h1p + h2p < 360) {
    hBarP = (h1p + h2p + 360) * 0.5;
  } else {
    hBarP = (h1p + h2p - 360) * 0.5;
  }

  final t =
      1 -
      0.17 * math.cos(_degToRad(hBarP - 30)) +
      0.24 * math.cos(_degToRad(2 * hBarP)) +
      0.32 * math.cos(_degToRad(3 * hBarP + 6)) -
      0.20 * math.cos(_degToRad(4 * hBarP - 63));
  final dTheta = 30 * math.exp(-math.pow((hBarP - 275) / 25, 2));
  final cBarP7 = math.pow(cBarP, 7).toDouble();
  final rC = 2 * math.sqrt(cBarP7 / (cBarP7 + 6103515625.0));
  final lDiffSq = (lBarP - 50) * (lBarP - 50);
  final sL = 1 + (0.015 * lDiffSq) / math.sqrt(20 + lDiffSq);
  final sC = 1 + 0.045 * cBarP;
  final sH = 1 + 0.015 * cBarP * t;
  final rT = -math.sin(_degToRad(2 * dTheta)) * rC;

  final tL = dLp / sL;
  final tC = dCp / sC;
  final tH = dHp / sH;
  return math.sqrt(math.max(0.0, tL * tL + tC * tC + tH * tH + rT * tC * tH));
}

double _hueDeg(double b, double a) {
  if (b == 0 && a == 0) return 0;
  final deg = math.atan2(b, a) * (180 / math.pi);
  return deg >= 0 ? deg : deg + 360;
}

double _degToRad(double deg) => deg * (math.pi / 180);

Uint8List _buildIgnoreMask(
  int width,
  int height,
  List<CockpitVisualIgnoreRegion> regions,
) {
  final mask = Uint8List(width * height);
  for (final region in regions) {
    final x0 = (region.normalized ? region.x * width : region.x).floor().clamp(
      0,
      width,
    );
    final y0 = (region.normalized ? region.y * height : region.y).floor().clamp(
      0,
      height,
    );
    final x1 =
        (region.normalized
                ? (region.x + region.width) * width
                : region.x + region.width)
            .ceil()
            .clamp(x0, width);
    final y1 =
        (region.normalized
                ? (region.y + region.height) * height
                : region.y + region.height)
            .ceil()
            .clamp(y0, height);
    for (var y = y0; y < y1; y += 1) {
      final row = y * width;
      for (var x = x0; x < x1; x += 1) {
        mask[row + x] = 1;
      }
    }
  }
  return mask;
}

List<CockpitVisualDiffRegion> _clusterDiffRegions({
  required Uint8List diffMask,
  required int width,
  required int height,
  required int activePixelCount,
  required int mergeRadius,
  required int maxRegions,
}) {
  final visited = Uint8List(width * height);
  final queue = Int32List(width * height);
  final boxes = <_MutableBox>[];

  for (var y = 0; y < height; y += 1) {
    final rowOffset = y * width;
    for (var x = 0; x < width; x += 1) {
      final start = rowOffset + x;
      if (diffMask[start] == 0 || visited[start] == 1) continue;
      visited[start] = 1;
      var head = 0;
      var tail = 0;
      queue[tail++] = start;
      var minX = x;
      var maxX = x;
      var minY = y;
      var maxY = y;
      var count = 0;
      while (head < tail) {
        final idx = queue[head++];
        final cy = idx ~/ width;
        final cx = idx - cy * width;
        count += 1;
        if (cx < minX) minX = cx;
        if (cx > maxX) maxX = cx;
        if (cy < minY) minY = cy;
        if (cy > maxY) maxY = cy;

        final nMinY = cy > 0 ? cy - 1 : 0;
        final nMaxY = cy + 1 < height ? cy + 1 : height - 1;
        final nMinX = cx > 0 ? cx - 1 : 0;
        final nMaxX = cx + 1 < width ? cx + 1 : width - 1;
        for (var ny = nMinY; ny <= nMaxY; ny += 1) {
          final nRow = ny * width;
          for (var nx = nMinX; nx <= nMaxX; nx += 1) {
            final nIdx = nRow + nx;
            if (diffMask[nIdx] == 1 && visited[nIdx] == 0) {
              visited[nIdx] = 1;
              queue[tail++] = nIdx;
            }
          }
        }
      }
      boxes.add(_MutableBox(minX, minY, maxX, maxY, count));
    }
  }

  // Merge nearby bounding boxes within mergeRadius using a Y-sorted sweep.
  if (boxes.length > 1) {
    boxes.sort((a, b) => a.minY.compareTo(b.minY));
    var merged = true;
    while (merged && boxes.length > 1) {
      merged = false;
      for (var i = 0; i < boxes.length; i += 1) {
        final a = boxes[i];
        for (var j = i + 1; j < boxes.length; j += 1) {
          final b = boxes[j];
          if (b.minY > a.maxY + mergeRadius) break;
          if (a.overlapsExpanded(b, mergeRadius)) {
            a.absorb(b);
            boxes.removeAt(j);
            j -= 1;
            merged = true;
          }
        }
      }
      if (merged) boxes.sort((a, b) => a.minY.compareTo(b.minY));
    }
  }

  boxes.sort((a, b) {
    final byCount = b.count.compareTo(a.count);
    if (byCount != 0) return byCount;
    final byY = a.minY.compareTo(b.minY);
    if (byY != 0) return byY;
    return a.minX.compareTo(b.minX);
  });

  final limit = math.min(maxRegions, boxes.length);
  return <CockpitVisualDiffRegion>[
    for (var i = 0; i < limit; i += 1)
      CockpitVisualDiffRegion(
        x: boxes[i].minX,
        y: boxes[i].minY,
        width: boxes[i].maxX - boxes[i].minX + 1,
        height: boxes[i].maxY - boxes[i].minY + 1,
        differingPixels: boxes[i].count,
        ratio: activePixelCount == 0 ? 0 : boxes[i].count / activePixelCount,
      ),
  ];
}

final class _MutableBox {
  _MutableBox(this.minX, this.minY, this.maxX, this.maxY, this.count);

  int minX;
  int minY;
  int maxX;
  int maxY;
  int count;

  bool overlapsExpanded(_MutableBox other, int radius) =>
      minX - radius <= other.maxX &&
      maxX + radius >= other.minX &&
      minY - radius <= other.maxY &&
      maxY + radius >= other.minY;

  void absorb(_MutableBox other) {
    if (other.minX < minX) minX = other.minX;
    if (other.minY < minY) minY = other.minY;
    if (other.maxX > maxX) maxX = other.maxX;
    if (other.maxY > maxY) maxY = other.maxY;
    count += other.count;
  }
}

img.Image _crop(img.Image source, CockpitVisualCrop crop) {
  final left = (crop.left * source.width).floor().clamp(0, source.width);
  final top = (crop.top * source.height).floor().clamp(0, source.height);
  final right = (crop.right * source.width).ceil().clamp(left, source.width);
  final bottom = (crop.bottom * source.height).ceil().clamp(top, source.height);
  if (right == left || bottom == top) {
    throw const FormatException('Screenshot crop region is empty.');
  }
  return img.copyCrop(
    source,
    x: left,
    y: top,
    width: right - left,
    height: bottom - top,
  );
}

img.Image _decodeBytes(Uint8List bytes, String role) {
  final decoded = img.decodeImage(bytes);
  if (decoded == null || decoded.width <= 0 || decoded.height <= 0) {
    throw FormatException('$role could not be decoded as an image.');
  }
  return decoded;
}

final class _TemplateCandidate {
  const _TemplateCandidate({
    required this.x,
    required this.y,
    required this.similarity,
    required this.template,
  });

  final int x;
  final int y;
  final double similarity;
  final img.Image template;
}
