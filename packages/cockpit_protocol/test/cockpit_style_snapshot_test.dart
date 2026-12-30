import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:test/test.dart';

void main() {
  group('CockpitStyleSnapshot JSON round-trip & validation', () {
    test('round-trips complete immutable style tree', () {
      final snapshot = CockpitStyleSnapshot(
        viewportWidth: 390,
        viewportHeight: 844,
        devicePixelRatio: 3,
        totalVisited: 42,
        truncated: false,
        nodes: <CockpitStyleNode>[
          CockpitStyleNode(
            id: 's0',
            widgetType: 'Container',
            testId: 'card.header',
            key: 'header_key',
            role: 'header',
            rect: CockpitStyleRect(x: 16, y: 24, width: 358, height: 64),
            localPadding: CockpitStyleEdgeInsets(
              top: 8,
              right: 16,
              bottom: 8,
              left: 16,
            ),
            flexSpacing: 12,
            decoration: CockpitStyleDecorationInfo(
              backgroundColor: '#FF112233',
              gradientType: 'linear',
              border: '1 #FF445566',
              borderRadius: '12',
              boxShadow: '0,4 blur:12 spread:0 #33000000',
              opacity: 0.9,
            ),
            children: <CockpitStyleNode>[
              CockpitStyleNode(
                id: 's1',
                widgetType: 'Text',
                rect: CockpitStyleRect(x: 32, y: 32, width: 200, height: 24),
                textStyle: CockpitStyleTextInfo(
                  textPreview: 'Hello world',
                  fontFamily: 'Inter',
                  fontSize: 16,
                  fontWeight: 600,
                  height: 1.5,
                  letterSpacing: 0.2,
                  color: '#FFFFFFFF',
                  maxLines: 1,
                  overflow: 'ellipsis',
                  didExceedMaxLines: false,
                ),
              ),
              CockpitStyleNode(
                id: 's2',
                widgetType: 'Image',
                rect: CockpitStyleRect(x: 240, y: 32, width: 48, height: 48),
                image: CockpitStyleImageInfo(
                  logicalWidth: 48,
                  logicalHeight: 48,
                  intrinsicWidth: 144,
                  intrinsicHeight: 144,
                  fit: 'cover',
                ),
              ),
            ],
          ),
        ],
      );

      final json = snapshot.toJson();
      final decoded = CockpitStyleSnapshot.fromJson(json);
      expect(decoded, snapshot);
      expect(decoded.toJson(), json);
    });

    test(
      'rejects invalid color, oversized textPreview, and unknown fields',
      () {
        expect(
          () => CockpitStyleTextInfo(color: '#112233'),
          throwsFormatException,
        );
        expect(
          () => CockpitStyleTextInfo(textPreview: 'x' * 257),
          throwsFormatException,
        );
        expect(
          () => CockpitStyleDecorationInfo(opacity: 1.5),
          throwsFormatException,
        );
        expect(
          () => CockpitStyleRect.fromJson(<String, Object?>{
            'x': 0,
            'y': 0,
            'width': 10,
            'height': 10,
            'extra': 1,
          }),
          throwsFormatException,
        );
        expect(
          () => CockpitStyleSnapshot.fromJson(<String, Object?>{
            'viewportWidth': 100,
            'viewportHeight': 100,
            'devicePixelRatio': 0,
            'totalVisited': 1,
            'truncated': false,
            'nodes': const <Object?>[],
          }),
          throwsFormatException,
        );
      },
    );
  });

  group('evaluateCockpitStyleExpectation', () {
    final node = CockpitStyleNode(
      id: 's0',
      widgetType: 'Text',
      rect: CockpitStyleRect(x: 10, y: 20, width: 120.4, height: 48),
      localPadding: CockpitStyleEdgeInsets(
        top: 8,
        right: 16,
        bottom: 8.2,
        left: 16,
      ),
      flexSpacing: 12,
      textStyle: CockpitStyleTextInfo(
        fontFamily: 'Roboto',
        fontSize: 16.2,
        fontWeight: 700,
        height: 1.4,
        letterSpacing: -0.25,
        color: '#FF0A1B2C',
        maxLines: 2,
        overflow: 'ellipsis',
        didExceedMaxLines: false,
      ),
      decoration: CockpitStyleDecorationInfo(
        backgroundColor: '#FFE0E0E0',
        borderRadius: '12',
        opacity: 0.85,
      ),
      image: CockpitStyleImageInfo(
        logicalWidth: 120.4,
        logicalHeight: 48,
        fit: 'cover',
      ),
    );

    test('matches exact values, case-insensitive colors, and tolerances', () {
      final result = evaluateCockpitStyleExpectation(node, <String, Object?>{
        'fontFamily': 'Roboto',
        'fontSize': <String, Object?>{'value': 16, 'tolerance': 0.3},
        'fontWeight': 700,
        'height': 1.4,
        'letterSpacing': -0.25,
        'color': '#ff0a1b2c',
        'maxLines': 2,
        'overflow': 'ellipsis',
        'didExceedMaxLines': false,
        'backgroundColor': '#ffe0e0e0',
        'borderRadius': <String, Object?>{'value': 12.2, 'tolerance': 0.5},
        'opacity': 0.85,
        'localPadding': <String, Object?>{
          'top': 8,
          'right': 16,
          'bottom': 8,
          'left': 16,
          'tolerance': 0.25,
        },
        'flexSpacing': 12,
        'fit': 'cover',
      });
      expect(result.matched, isTrue);
      expect(result.mismatches, isEmpty);
    });

    test(
      'treats bare height with width as rect.height and reports mismatches',
      () {
        final rectCheck = evaluateCockpitStyleExpectation(
          node,
          <String, Object?>{'width': 120.4, 'height': 48},
        );
        expect(rectCheck.matched, isTrue);

        final fail = evaluateCockpitStyleExpectation(node, <String, Object?>{
          'fontSize': 14,
          'color': '#FFFFFFFF',
          'borderRadius': 8,
          'localPadding': 10,
          'didExceedMaxLines': true,
        });
        expect(fail.matched, isFalse);
        final fields = fail.mismatches.map((m) => m.field).toSet();
        expect(
          fields,
          containsAll(<String>[
            'fontSize',
            'color',
            'borderRadius',
            'localPadding.top',
            'didExceedMaxLines',
          ]),
        );
        expect(fail.toJson()['matched'], isFalse);
      },
    );

    test('throws on unsupported assertion field', () {
      expect(
        () => evaluateCockpitStyleExpectation(node, <String, Object?>{
          'unknownProp': 1,
        }),
        throwsArgumentError,
      );
    });
  });
}
