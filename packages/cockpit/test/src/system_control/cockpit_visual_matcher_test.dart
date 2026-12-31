import 'dart:io';

import 'package:cockpit/src/system_control/cockpit_visual_matcher.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory workspace;

  setUp(() async {
    workspace = await Directory.systemTemp.createTemp('cockpit-visual-');
  });

  tearDown(() async {
    await workspace.delete(recursive: true);
  });

  test(
    'finds a 16-bit transparent template in an 8-bit screenshot across scales',
    () async {
      final sourceTemplate = img.Image(width: 20, height: 16, numChannels: 4);
      for (var y = 2; y < 14; y += 1) {
        for (var x = 2; x < 18; x += 1) {
          sourceTemplate.setPixelRgba(
            x,
            y,
            (x * 13) % 256,
            (y * 19) % 256,
            ((x + y) * 11) % 256,
            255,
          );
        }
      }
      final template = sourceTemplate.convert(format: img.Format.uint16);
      final scaled = img.copyResize(
        template,
        width: 23,
        height: 18,
        interpolation: img.Interpolation.linear,
      );
      final screenshot = img.Image(width: 120, height: 80, numChannels: 4);
      img.fill(screenshot, color: img.ColorRgba8(22, 28, 35, 255));
      _copyImage(scaled, screenshot, x: 41, y: 27);
      await _writePng(workspace, 'assets/template.png', template);
      final screenshotFile = await _writePng(
        workspace,
        'actual/screenshot.png',
        screenshot,
      );

      final result = await CockpitVisualMatcher(workspaceRoot: workspace.path)
          .findTemplate(
            screenshotPath: screenshotFile.path,
            templateReference: 'assets/template.png',
            threshold: 0.98,
          );

      expect(
        result.matched,
        isTrue,
        reason:
            'similarity=${result.similarity}, '
            'bounds=${result.x},${result.y},${result.width},${result.height}',
      );
      expect(result.similarity, greaterThanOrEqualTo(0.98));
      expect(result.x, 41);
      expect(result.y, 27);
      expect(result.width, 23);
      expect(result.height, 18);
    },
  );

  test('compares complete screenshots and emits an offline diff', () async {
    final baseline = img.Image(width: 32, height: 24, numChannels: 4);
    img.fill(baseline, color: img.ColorRgba8(40, 80, 120, 255));
    final actual = img.copyResize(baseline, width: 32, height: 24);
    for (var y = 4; y < 12; y += 1) {
      for (var x = 8; x < 20; x += 1) {
        actual.setPixelRgba(x, y, 220, 30, 50, 255);
      }
    }
    await _writePng(workspace, 'baselines/home.png', baseline);
    final actualFile = await _writePng(workspace, 'actual/home.png', actual);

    final result = await CockpitVisualMatcher(workspaceRoot: workspace.path)
        .compareScreenshot(
          screenshotPath: actualFile.path,
          baselineReference: 'baselines/home.png',
          pixelTolerance: 0.05,
          maxDifferingPixelRatio: 0.1,
        );

    expect(result.matched, isFalse);
    expect(result.differingPixelRatio, greaterThan(0.1));
    expect(result.differingPixelCount, 96);
    expect(result.totalPixelCount, 768);
    expect(img.decodePng(result.diffPng), isNotNull);
    expect(
      result.baselineSourcePath,
      await File(
        p.join(workspace.path, 'baselines/home.png'),
      ).resolveSymbolicLinks(),
    );
  });

  test('compares a locator-scoped screenshot crop without resizing', () async {
    final screenshot = img.Image(width: 100, height: 80, numChannels: 4);
    img.fill(screenshot, color: img.ColorRgba8(12, 18, 24, 255));
    for (var y = 20; y < 60; y += 1) {
      for (var x = 25; x < 75; x += 1) {
        screenshot.setPixelRgba(x, y, 40, 90, 160, 255);
      }
    }
    final baseline = img.copyCrop(
      screenshot,
      x: 25,
      y: 20,
      width: 50,
      height: 40,
    );
    final screenshotFile = await _writePng(
      workspace,
      'actual/cropped.png',
      screenshot,
    );
    await _writePng(workspace, 'baselines/cropped.png', baseline);

    final result = await CockpitVisualMatcher(workspaceRoot: workspace.path)
        .compareScreenshot(
          screenshotPath: screenshotFile.path,
          baselineReference: 'baselines/cropped.png',
          pixelTolerance: 0,
          maxDifferingPixelRatio: 0,
          crop: const CockpitVisualCrop(
            left: 0.25,
            top: 0.25,
            right: 0.75,
            bottom: 0.75,
          ),
        );

    expect(result.matched, isTrue);
    expect(result.width, 50);
    expect(result.height, 40);
    expect(result.differingPixelCount, 0);
  });

  test('compares equivalent mixed-bit-depth screenshots', () async {
    final actual = img.Image(width: 2, height: 1, numChannels: 4);
    actual
      ..setPixelRgba(0, 0, 40, 90, 160, 255)
      ..setPixelRgba(1, 0, 220, 30, 50, 255);
    final baseline = actual.convert(format: img.Format.uint16);
    final actualFile = await _writePng(
      workspace,
      'actual/mixed-depth.png',
      actual,
    );
    await _writePng(workspace, 'baselines/mixed-depth.png', baseline);

    final result = await CockpitVisualMatcher(workspaceRoot: workspace.path)
        .compareScreenshot(
          screenshotPath: actualFile.path,
          baselineReference: 'baselines/mixed-depth.png',
          pixelTolerance: 0,
          maxDifferingPixelRatio: 0,
        );

    expect(result.matched, isTrue);
    expect(result.differingPixelCount, 0);
    expect(result.matchingPixelRatio, 1);
  });

  test('excludes ignoreRegions from both diff count and denominator', () async {
    final baseline = img.Image(width: 40, height: 30, numChannels: 4);
    img.fill(baseline, color: img.ColorRgba8(240, 240, 240, 255));
    final actual = img.copyResize(baseline, width: 40, height: 30);
    // Mutate simulated status bar (top 6 rows).
    for (var y = 0; y < 6; y += 1) {
      for (var x = 0; x < 40; x += 1) {
        actual.setPixelRgba(x, y, 20, 20, 20, 255);
      }
    }
    await _writePng(workspace, 'baselines/status.png', baseline);
    final actualFile = await _writePng(workspace, 'actual/status.png', actual);

    final result = await CockpitVisualMatcher(workspaceRoot: workspace.path)
        .compareScreenshot(
          screenshotPath: actualFile.path,
          baselineReference: 'baselines/status.png',
          pixelTolerance: 0,
          maxDifferingPixelRatio: 0,
          ignoreRegions: const <CockpitVisualIgnoreRegion>[
            CockpitVisualIgnoreRegion(x: 0, y: 0, width: 40, height: 6),
          ],
        );

    expect(result.matched, isTrue);
    expect(result.ignoredPixelCount, 240);
    expect(result.totalPixelCount, 960);
    expect(result.differingPixelCount, 0);
    expect(result.diffRegions, isEmpty);
  });

  test(
    'perceptual mode tolerates 1px AA shift but catches 4px shift with diffRegions',
    () async {
      final baseline = img.Image(width: 60, height: 40, numChannels: 4);
      img.fill(baseline, color: img.ColorRgba8(255, 255, 255, 255));
      for (var y = 10; y < 30; y += 1) {
        for (var x = 16; x < 36; x += 1) {
          baseline.setPixelRgba(x, y, 20, 40, 200, 255);
        }
      }
      await _writePng(workspace, 'baselines/shift.png', baseline);

      // 1px edge shift (simulating anti-aliasing / subpixel edge jitter).
      final shifted1 = img.Image(width: 60, height: 40, numChannels: 4);
      img.fill(shifted1, color: img.ColorRgba8(255, 255, 255, 255));
      for (var y = 10; y < 30; y += 1) {
        for (var x = 17; x < 37; x += 1) {
          shifted1.setPixelRgba(x, y, 20, 40, 200, 255);
        }
      }
      final shift1File = await _writePng(
        workspace,
        'actual/shift1.png',
        shifted1,
      );

      final exact1 = await CockpitVisualMatcher(workspaceRoot: workspace.path)
          .compareScreenshot(
            screenshotPath: shift1File.path,
            baselineReference: 'baselines/shift.png',
            pixelTolerance: 0.05,
            maxDifferingPixelRatio: 0,
          );
      expect(exact1.matched, isFalse);

      final perceptual1 =
          await CockpitVisualMatcher(
            workspaceRoot: workspace.path,
          ).compareScreenshot(
            screenshotPath: shift1File.path,
            baselineReference: 'baselines/shift.png',
            pixelTolerance: 0.1,
            maxDifferingPixelRatio: 0,
            comparisonMode: CockpitVisualComparisonMode.perceptual,
          );
      expect(perceptual1.matched, isTrue);
      expect(perceptual1.differingPixelCount, 0);

      // 4px layout shift must fail and emit diffRegions.
      final shifted4 = img.Image(width: 60, height: 40, numChannels: 4);
      img.fill(shifted4, color: img.ColorRgba8(255, 255, 255, 255));
      for (var y = 10; y < 30; y += 1) {
        for (var x = 20; x < 40; x += 1) {
          shifted4.setPixelRgba(x, y, 20, 40, 200, 255);
        }
      }
      final shift4File = await _writePng(
        workspace,
        'actual/shift4.png',
        shifted4,
      );
      final perceptual4 =
          await CockpitVisualMatcher(
            workspaceRoot: workspace.path,
          ).compareScreenshotAsync(
            screenshotPath: shift4File.path,
            baselineReference: 'baselines/shift.png',
            pixelTolerance: 0.1,
            maxDifferingPixelRatio: 0.01,
            comparisonMode: CockpitVisualComparisonMode.perceptual,
          );
      expect(perceptual4.matched, isFalse);
      expect(
        perceptual4.comparisonMode,
        CockpitVisualComparisonMode.perceptual,
      );
      expect(perceptual4.diffRegions, isNotEmpty);
      expect(perceptual4.diffRegions.first.differingPixels, greaterThan(0));
      expect(perceptual4.diffRegions.first.ratio, greaterThan(0));
    },
  );

  test('detects alpha-only differences', () async {
    final baseline = img.Image(width: 8, height: 8, numChannels: 4);
    img.fill(baseline, color: img.ColorRgba8(100, 150, 200, 255));
    final actual = img.Image(width: 8, height: 8, numChannels: 4);
    img.fill(actual, color: img.ColorRgba8(100, 150, 200, 128));
    await _writePng(workspace, 'baselines/alpha.png', baseline);
    final actualFile = await _writePng(workspace, 'actual/alpha.png', actual);

    final result = await CockpitVisualMatcher(workspaceRoot: workspace.path)
        .compareScreenshot(
          screenshotPath: actualFile.path,
          baselineReference: 'baselines/alpha.png',
          pixelTolerance: 0.05,
          maxDifferingPixelRatio: 0,
        );
    expect(result.matched, isFalse);
    expect(result.differingPixelCount, 64);
  });

  test(
    'perceptual mode detects 1px shift of a subtle low-contrast line',
    () async {
      final baseline = img.Image(width: 24, height: 24, numChannels: 4);
      // Background (200, 200, 200), subtle low-contrast line (188, 188, 188)
      // has deltaE2000 well below 10.0 so 1px neighbor forgiveness must NOT fire.
      img.fill(baseline, color: img.ColorRgba8(200, 200, 200, 255));
      for (var y = 4; y < 20; y += 1) {
        baseline.setPixelRgba(10, y, 188, 188, 188, 255);
      }
      final shifted = img.Image(width: 24, height: 24, numChannels: 4);
      img.fill(shifted, color: img.ColorRgba8(200, 200, 200, 255));
      for (var y = 4; y < 20; y += 1) {
        shifted.setPixelRgba(11, y, 188, 188, 188, 255);
      }
      await _writePng(workspace, 'baselines/subtle.png', baseline);
      final shiftedFile = await _writePng(
        workspace,
        'actual/subtle-shift.png',
        shifted,
      );

      final result = await CockpitVisualMatcher(workspaceRoot: workspace.path)
          .compareScreenshotAsync(
            screenshotPath: shiftedFile.path,
            baselineReference: 'baselines/subtle.png',
            pixelTolerance: 0.05,
            maxDifferingPixelRatio: 0,
            comparisonMode: CockpitVisualComparisonMode.perceptual,
          );
      expect(result.matched, isFalse);
      expect(result.differingPixelCount, greaterThan(0));
    },
  );

  test('rejects NaN, infinite, and negative pixelTolerance values', () async {
    final image = img.Image(width: 4, height: 4, numChannels: 4);
    img.fill(image, color: img.ColorRgba8(100, 100, 100, 255));
    await _writePng(workspace, 'baselines/tol.png', image);
    final actualFile = await _writePng(workspace, 'actual/tol.png', image);
    final matcher = CockpitVisualMatcher(workspaceRoot: workspace.path);

    for (final bad in const <double>[
      double.nan,
      -0.1,
      double.infinity,
      double.negativeInfinity,
    ]) {
      await expectLater(
        matcher.compareScreenshot(
          screenshotPath: actualFile.path,
          baselineReference: 'baselines/tol.png',
          pixelTolerance: bad,
        ),
        throwsArgumentError,
        reason: 'compareScreenshot($bad)',
      );
      await expectLater(
        matcher.compareScreenshotAsync(
          screenshotPath: actualFile.path,
          baselineReference: 'baselines/tol.png',
          pixelTolerance: bad,
        ),
        throwsArgumentError,
        reason: 'compareScreenshotAsync($bad)',
      );
    }
  });

  test(
    'ZNCC rejects textured template against flat low-contrast screenshot',
    () async {
      final template = img.Image(width: 16, height: 16, numChannels: 4);
      for (var y = 0; y < 16; y += 1) {
        for (var x = 0; x < 16; x += 1) {
          final v = (x + y).isEven ? 210 : 190;
          template.setPixelRgba(x, y, v, v, v, 255);
        }
      }
      final flatScreenshot = img.Image(width: 64, height: 64, numChannels: 4);
      img.fill(flatScreenshot, color: img.ColorRgba8(200, 200, 200, 255));
      await _writePng(workspace, 'assets/checker.png', template);
      final screenshotFile = await _writePng(
        workspace,
        'actual/flat.png',
        flatScreenshot,
      );

      final match = await CockpitVisualMatcher(workspaceRoot: workspace.path)
          .findTemplate(
            screenshotPath: screenshotFile.path,
            templateReference: 'assets/checker.png',
            threshold: 0.5,
          );
      expect(match.matched, isFalse);
      expect(match.similarity, 0);
    },
  );
}

void _copyImage(
  img.Image source,
  img.Image destination, {
  required int x,
  required int y,
}) {
  for (var sourceY = 0; sourceY < source.height; sourceY += 1) {
    for (var sourceX = 0; sourceX < source.width; sourceX += 1) {
      final pixel = source.getPixel(sourceX, sourceY);
      if (pixel.a == 0) continue;
      destination.setPixelRgba(
        x + sourceX,
        y + sourceY,
        pixel.rNormalized * destination.maxChannelValue,
        pixel.gNormalized * destination.maxChannelValue,
        pixel.bNormalized * destination.maxChannelValue,
        pixel.aNormalized * destination.maxChannelValue,
      );
    }
  }
}

Future<File> _writePng(
  Directory root,
  String relativePath,
  img.Image image,
) async {
  final file = File(p.join(root.path, relativePath));
  await file.parent.create(recursive: true);
  await file.writeAsBytes(img.encodePng(image), flush: true);
  return file;
}
