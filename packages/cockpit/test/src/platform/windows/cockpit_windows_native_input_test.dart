import 'package:cockpit/src/platform/windows/cockpit_windows_native_input.dart';
import 'package:test/test.dart';

void main() {
  test('interpolates smooth drag steps summing to durationMs', () {
    final steps = cockpitInterpolateDragSteps(
      startX: 10,
      startY: 20,
      endX: 110,
      endY: 220,
      durationMs: 300,
    );

    expect(steps.length, greaterThan(5));
    expect(steps.last.x, 110);
    expect(steps.last.y, 220);
    expect(steps.fold<int>(0, (sum, step) => sum + step.delayMs), 300);
    expect(steps.first.x, greaterThan(10));
    expect(steps.first.x, lessThan(110));
  });

  test('handles zero-duration drag with one final move', () {
    final steps = cockpitInterpolateDragSteps(
      startX: 0,
      startY: 0,
      endX: 50,
      endY: 75,
      durationMs: 0,
    );

    expect(steps, hasLength(1));
    expect(steps.single.x, 50);
    expect(steps.single.y, 75);
    expect(steps.single.delayMs, 0);
  });

  test('computes wheel deltas matching touch-style scroll direction', () {
    final down = cockpitScrollWheelDeltas(
      startX: 100,
      startY: 500,
      endX: 100,
      endY: 200,
    );
    expect(down.verticalDelta, -360);
    expect(down.horizontalDelta, 0);

    final right = cockpitScrollWheelDeltas(
      startX: 400,
      startY: 200,
      endX: 150,
      endY: 200,
    );
    expect(right.verticalDelta, 0);
    expect(right.horizontalDelta, 360);

    final tiny = cockpitScrollWheelDeltas(
      startX: 10,
      startY: 10,
      endX: 10,
      endY: 5,
    );
    expect(tiny.verticalDelta, -120);
  });

  test('parses arrow keys, delete, backspace, and modifier combos', () {
    final up = cockpitParseWindowsKeySpec('up');
    expect(up?.virtualKey, 0x26);
    expect(up?.extended, isTrue);

    final down = cockpitParseWindowsKeySpec('ArrowDown');
    expect(down?.virtualKey, 0x28);
    expect(down?.extended, isTrue);

    final left = cockpitParseWindowsKeySpec('left');
    expect(left?.virtualKey, 0x25);
    expect(left?.extended, isTrue);

    final right = cockpitParseWindowsKeySpec('right');
    expect(right?.virtualKey, 0x27);
    expect(right?.extended, isTrue);

    final backspace = cockpitParseWindowsKeySpec('backspace');
    expect(backspace?.virtualKey, 0x08);
    expect(backspace?.extended, isFalse);

    final delete = cockpitParseWindowsKeySpec('delete');
    expect(delete?.virtualKey, 0x2E);
    expect(delete?.extended, isTrue);

    final combo = cockpitParseWindowsKeySpec('ctrl+shift+z');
    expect(combo?.virtualKey, 0x5A);
    expect(combo?.modifiers, <int>[0x11, 0x10]);

    expect(cockpitParseWindowsKeySpec('你好'), isNull);
  });
}
