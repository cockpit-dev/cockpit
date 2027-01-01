import 'dart:convert';
import 'dart:typed_data';

import 'package:cockpit/src/capture/cockpit_screenshot_inspector.dart';
import 'package:image/image.dart' as img;
import 'package:test/test.dart';

void main() {
  group('CockpitImageScreenshotInspector', () {
    const inspector = CockpitImageScreenshotInspector();

    for (final fixture
        in <({String name, Uint8List bytes, int width, int height})>[
          (name: 'opaque color', bytes: _opaquePng, width: 2, height: 1),
          (name: 'opaque black', bytes: _opaqueBlackPng, width: 1, height: 1),
        ]) {
      for (final requireVisiblePixels in <bool>[false, true]) {
        test('${fixture.name} passes when requireVisiblePixels is '
            '$requireVisiblePixels', () async {
          final inspection = await inspector.inspect(
            fixture.bytes,
            requireVisiblePixels: requireVisiblePixels,
          );

          expect(inspection.width, fixture.width);
          expect(inspection.height, fixture.height);
        });
      }
    }

    test('fully transparent PNG passes structural inspection', () async {
      final inspection = await inspector.inspect(
        _transparentPng,
        requireVisiblePixels: false,
      );

      expect(inspection.width, 1);
      expect(inspection.height, 1);
    });

    test('fully transparent PNG fails visible-pixel inspection', () async {
      await _expectValidationFailure(
        inspector.inspect(_transparentPng, requireVisiblePixels: true),
        'screenshotFullyTransparent',
      );
    });

    test('empty bytes report screenshotEmpty', () async {
      await _expectValidationFailure(
        inspector.inspect(Uint8List(0), requireVisiblePixels: false),
        'screenshotEmpty',
      );
    });

    test('malformed bytes report screenshotDecodeFailed', () async {
      await _expectValidationFailure(
        inspector.inspect(_malformedBytes, requireVisiblePixels: false),
        'screenshotDecodeFailed',
      );
    });

    test('truncated PNG reports screenshotDecodeFailed', () async {
      await _expectValidationFailure(
        inspector.inspect(_truncatedPng, requireVisiblePixels: false),
        'screenshotDecodeFailed',
      );
    });

    test('corrupt zero-width PNG reports screenshotDecodeFailed', () async {
      await _expectValidationFailure(
        inspector.inspect(_corruptZeroWidthPng, requireVisiblePixels: false),
        'screenshotDecodeFailed',
      );
    });

    test('1x1 PNG passes by default without a minimum dimension', () async {
      final inspection = await inspector.inspect(
        _opaqueBlackPng,
        requireVisiblePixels: false,
      );

      expect(inspection.width, 1);
      expect(inspection.height, 1);
    });

    test(
      'fully opaque black PNG reports screenshotBlackout when required',
      () async {
        await _expectValidationFailure(
          inspector.inspect(
            _blackPng,
            requireVisiblePixels: false,
            requireNonBlackout: true,
          ),
          'screenshotBlackout',
        );
      },
    );

    test('status-bar-plus-black-body PNG reports screenshotBlackout when '
        'required', () async {
      await _expectValidationFailure(
        inspector.inspect(
          _secureLikePng,
          requireVisiblePixels: true,
          requireNonBlackout: true,
        ),
        'screenshotBlackout',
      );
    });

    test('mostly black PNG with more than 2% bright pixels passes', () async {
      final inspection = await inspector.inspect(
        _darkUiPng,
        requireVisiblePixels: true,
        requireNonBlackout: true,
      );

      expect(inspection.width, 64);
      expect(inspection.height, 64);
    });

    test('blackout is skipped unless requested', () async {
      final inspection = await inspector.inspect(
        _blackPng,
        requireVisiblePixels: false,
      );

      expect(inspection.width, 64);
      expect(inspection.height, 64);
    });

    for (final fixture
        in <({String name, Uint8List bytes, int width, int height})>[
          (name: '1x1', bytes: _opaqueBlackPng, width: 1, height: 1),
          (name: '2x1', bytes: _tinyPng, width: 2, height: 1),
        ]) {
      test(
        '${fixture.name} PNG reports screenshotTooSmall below the minimum',
        () async {
          await _expectValidationFailure(
            inspector.inspect(
              fixture.bytes,
              requireVisiblePixels: false,
              minimumWidth: 16,
              minimumHeight: 16,
            ),
            'screenshotTooSmall',
          );
        },
      );
    }

    test('blackoutDarkPixelRatio injection changes the threshold', () async {
      const strictInspector = CockpitImageScreenshotInspector(
        blackoutDarkPixelRatio: 0.5,
      );

      // Half-black content stays acceptable under the default threshold...
      final inspection = await inspector.inspect(
        _halfBlackPng,
        requireVisiblePixels: false,
        requireNonBlackout: true,
      );
      expect(inspection.width, 64);

      // ...and is rejected once the threshold drops to 0.5.
      await _expectValidationFailure(
        strictInspector.inspect(
          _halfBlackPng,
          requireVisiblePixels: false,
          requireNonBlackout: true,
        ),
        'screenshotBlackout',
      );
    });

    test(
      '16-bit opaque black PNG reports screenshotBlackout when required',
      () async {
        final image = img.Image(
          width: 16,
          height: 16,
          numChannels: 4,
          format: img.Format.uint16,
        );
        for (final pixel in image) {
          pixel
            ..r = 0
            ..g = 0
            ..b = 0
            ..a = 65535;
        }
        final bytes = Uint8List.fromList(img.encodePng(image));
        await _expectValidationFailure(
          inspector.inspect(
            bytes,
            requireVisiblePixels: true,
            requireNonBlackout: true,
          ),
          'screenshotBlackout',
        );
      },
    );

    test('16-bit visible non-black PNG passes blackout inspection', () async {
      final image = img.Image(
        width: 16,
        height: 16,
        numChannels: 4,
        format: img.Format.uint16,
      );
      for (final pixel in image) {
        pixel
          ..r = 1000
          ..g = 2000
          ..b = 3000
          ..a = 65535;
      }
      final bytes = Uint8List.fromList(img.encodePng(image));
      final inspection = await inspector.inspect(
        bytes,
        requireVisiblePixels: true,
        requireNonBlackout: true,
      );
      expect(inspection.width, 16);
      expect(inspection.height, 16);
    });

    test('grayscale PNG distinguishes opaque black from non-black', () async {
      final black = img.Image(
        width: 16,
        height: 16,
        numChannels: 1,
        format: img.Format.uint8,
      );
      await _expectValidationFailure(
        inspector.inspect(
          Uint8List.fromList(img.encodePng(black)),
          requireVisiblePixels: true,
          requireNonBlackout: true,
        ),
        'screenshotBlackout',
      );

      final visible = img.Image(
        width: 16,
        height: 16,
        numChannels: 1,
        format: img.Format.uint8,
      );
      for (final pixel in visible) {
        pixel.r = 128;
      }
      final inspection = await inspector.inspect(
        Uint8List.fromList(img.encodePng(visible)),
        requireVisiblePixels: true,
        requireNonBlackout: true,
      );
      expect(inspection.width, 16);
      expect(inspection.height, 16);
    });

    test('palette PNG distinguishes opaque black from non-black', () async {
      final blackPalette = img.PaletteUint8(1, 3)..setRgb(0, 0, 0, 0);
      final black = img.Image(
        width: 16,
        height: 16,
        numChannels: 1,
        palette: blackPalette,
      );
      await _expectValidationFailure(
        inspector.inspect(
          Uint8List.fromList(img.encodePng(black)),
          requireVisiblePixels: true,
          requireNonBlackout: true,
        ),
        'screenshotBlackout',
      );

      final brightPalette = img.PaletteUint8(1, 3)..setRgb(0, 200, 100, 50);
      final bright = img.Image(
        width: 16,
        height: 16,
        numChannels: 1,
        palette: brightPalette,
      );
      final inspection = await inspector.inspect(
        Uint8List.fromList(img.encodePng(bright)),
        requireVisiblePixels: true,
        requireNonBlackout: true,
      );
      expect(inspection.width, 16);
      expect(inspection.height, 16);
    });

    test('float32 TIFF distinguishes opaque black from non-black', () async {
      final black = img.Image(
        width: 8,
        height: 8,
        numChannels: 4,
        format: img.Format.float32,
      );
      for (final pixel in black) {
        pixel
          ..r = 0.0
          ..g = 0.0
          ..b = 0.0
          ..a = 1.0;
      }
      await _expectValidationFailure(
        inspector.inspect(
          Uint8List.fromList(img.encodeTiff(black)),
          requireVisiblePixels: true,
          requireNonBlackout: true,
        ),
        'screenshotBlackout',
      );

      final visible = img.Image(
        width: 8,
        height: 8,
        numChannels: 4,
        format: img.Format.float32,
      );
      for (final pixel in visible) {
        pixel
          ..r = 0.01
          ..g = 0.02
          ..b = 0.03
          ..a = 1.0;
      }
      final inspection = await inspector.inspect(
        Uint8List.fromList(img.encodeTiff(visible)),
        requireVisiblePixels: true,
        requireNonBlackout: true,
      );
      expect(inspection.width, 8);
      expect(inspection.height, 8);
    });
  });
}

Future<void> _expectValidationFailure(
  Future<CockpitScreenshotInspection> inspection,
  String code,
) {
  return expectLater(
    inspection,
    throwsA(
      isA<CockpitScreenshotValidationException>().having(
        (error) => error.code,
        'code',
        code,
      ),
    ),
  );
}

final Uint8List _opaquePng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAYAAAD0In+KAAAAEUlEQVQI12O8rmb7n4GBgQEADj0CO1/m6EIAAAAASUVORK5CYII=',
);
final Uint8List _opaqueBlackPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQI12NgYGD4DwABBAEApOCsMQAAAABJRU5ErkJggg==',
);
final Uint8List _transparentPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVQI12NgAAIAAAUAAeImBZsAAAAASUVORK5CYII=',
);
final Uint8List _truncatedPng = Uint8List.sublistView(_opaquePng, 0, 50);
final Uint8List _corruptZeroWidthPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAAAAAABCAYAAADw16+3AAAAAElFTkSuQmCC',
);
final Uint8List _malformedBytes = Uint8List.fromList(const <int>[
  0,
  1,
  2,
  3,
  4,
  5,
  6,
  7,
]);
final Uint8List _tinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAIAAAB7QOjdAAAAD0lEQVR4nGPRW+DMwMAAAAVjARZYmtCZAAAAAElFTkSuQmCC',
);
// 64x64 fully opaque black.
final Uint8List _blackPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAXklEQVR4nO3PMQ0AMAzAsB3lj3kgeliVYgTJvONGB2w1oDWgNaA1oDWgNaA1oDWgNaA1oDWgNaA1oDWgNaA1oDWgNaA1oDWgNaA1oDWgNaA1oDWgNaA1oDWgNaA1oH2yKAEBJLptCAAAAABJRU5ErkJggg==',
);
// 64x64 FLAG_SECURE form: one light status-bar row above an opaque black
// body (98.4% black pixels).
final Uint8List _secureLikePng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAaUlEQVR4nO3PMQ3AMBDAwA4PJfwRPZiCyHCK5ENgz+5+L5tzjm64MjrgVgNaA1oDWgNaA1oDWgNaA1oDWgNaA1oDWgNaA1oDWgNaA1oDWgNaA1oDWgNaA1oDWgNaA1oDWgNaA1oD2vMDPyM7BAHMHFMIAAAAAElFTkSuQmCC',
);
// 64x64 dark UI: two light rows above a black body (96.9% black pixels).
final Uint8List _darkUiPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAbklEQVR4nO3RMQ0AMRAEsS8C5fgjCpgHcYUVaYxgR3vuvd/Ljh6wdWZGb1h5/wE9YKsArQCtAK0ArQCtAK0ArQCtAK0ArQCtAK0ArQCtAK0ArQCtAK0ArQCtAK0ArQCtAK0ArQCtAK0ArQDt+YAf0cAEAbev+6cAAAAASUVORK5CYII=',
);
// 64x64 half colorful, half opaque black (50% black pixels).
final Uint8List _halfBlackPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAcUlEQVR4nO3RMQ3AMBAEwRTGYRzhXwWHkQSEi9FLOwhudWvv75ls6QG3CtAK0ArQCtAK0ArQCtAK0ArQCtAK0ArQCtAK0ArQ1jmv3nBl/gN6wK0CtAK0ArQCtAK0ArQCtAK0ArQCtAK0ArQCtAK08QE/klcEAU7P3y8AAAAASUVORK5CYII=',
);
