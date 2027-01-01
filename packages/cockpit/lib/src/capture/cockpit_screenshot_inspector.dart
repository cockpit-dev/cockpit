import 'dart:typed_data';

import 'package:image/image.dart' as img;

final class CockpitScreenshotInspection {
  const CockpitScreenshotInspection({
    required this.width,
    required this.height,
  });

  final int width;
  final int height;
}

final class CockpitScreenshotValidationException implements Exception {
  const CockpitScreenshotValidationException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => '$code: $message';
}

abstract interface class CockpitScreenshotInspector {
  Future<CockpitScreenshotInspection> inspect(
    Uint8List bytes, {
    required bool requireVisiblePixels,
    int minimumWidth,
    int minimumHeight,
    bool requireNonBlackout,
  });
}

final class CockpitImageScreenshotInspector
    implements CockpitScreenshotInspector {
  const CockpitImageScreenshotInspector({
    this.blackoutDarkPixelRatio = _defaultBlackoutDarkPixelRatio,
  });

  /// Fraction of opaque pure-black pixels at or above which a capture is
  /// judged a blackout frame. A secure window renders as a black rectangle in
  /// compositor captures, but the system status bar above it stays visible,
  /// so the threshold must sit below 100% to catch the common
  /// status-bar-plus-black-body form; ordinary dark UI still spreads well
  /// under it.
  static const double _defaultBlackoutDarkPixelRatio = 0.98;

  final double blackoutDarkPixelRatio;

  @override
  Future<CockpitScreenshotInspection> inspect(
    Uint8List bytes, {
    required bool requireVisiblePixels,
    int minimumWidth = 1,
    int minimumHeight = 1,
    bool requireNonBlackout = false,
  }) async {
    if (bytes.isEmpty) {
      throw const CockpitScreenshotValidationException(
        'screenshotEmpty',
        'Screenshot bytes are empty.',
      );
    }

    try {
      final image = img.decodeImage(bytes);
      if (image == null) {
        throw const CockpitScreenshotValidationException(
          'screenshotDecodeFailed',
          'Screenshot bytes could not be decoded.',
        );
      }
      if (image.width <= 0 || image.height <= 0) {
        throw const CockpitScreenshotValidationException(
          'screenshotInvalidDimensions',
          'Screenshot dimensions must be positive.',
        );
      }
      if (image.width < minimumWidth || image.height < minimumHeight) {
        throw CockpitScreenshotValidationException(
          'screenshotTooSmall',
          'Screenshot is ${image.width}x${image.height} but the capture '
              'chain requires at least ${minimumWidth}x$minimumHeight.',
        );
      }
      if (requireVisiblePixels && !image.any((pixel) => pixel.a > 0)) {
        throw const CockpitScreenshotValidationException(
          'screenshotFullyTransparent',
          'Screenshot contains no visible pixels.',
        );
      }
      if (requireNonBlackout) {
        final totalPixels = image.width * image.height;
        var darkPixels = 0;
        for (final pixel in image) {
          final maxChannel = pixel.maxChannelValue;
          final isOpaque = maxChannel > 0
              ? (pixel.a / maxChannel) >= 1.0 - 1e-6
              : pixel.a > 0;
          final isBlack = maxChannel > 0
              ? (pixel.r / maxChannel) == 0 &&
                    (pixel.g / maxChannel) == 0 &&
                    (pixel.b / maxChannel) == 0
              : pixel.r == 0 && pixel.g == 0 && pixel.b == 0;
          if (isOpaque && isBlack) {
            darkPixels += 1;
          }
        }
        if (darkPixels / totalPixels >= blackoutDarkPixelRatio) {
          throw const CockpitScreenshotValidationException(
            'screenshotBlackout',
            'Screenshot is almost entirely opaque black, which means the '
                'capture chain was denied the real screen content (secure '
                'screen or display off).',
          );
        }
      }

      return CockpitScreenshotInspection(
        width: image.width,
        height: image.height,
      );
    } on CockpitScreenshotValidationException {
      rethrow;
    } on Object catch (error) {
      throw CockpitScreenshotValidationException(
        'screenshotDecodeFailed',
        'Screenshot bytes could not be decoded: $error',
      );
    }
  }
}
