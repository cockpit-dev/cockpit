import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;

import 'package:ffi/ffi.dart';

import 'cockpit_windows_window_target.dart';

const String cockpitWindowsNativeInputCommandExecutable =
    'cockpit.windows.input';

typedef CockpitWindowsNativeInputExecutor =
    Future<void> Function(List<String> arguments, {required Duration timeout});

final class CockpitPointerStep {
  const CockpitPointerStep({
    required this.x,
    required this.y,
    required this.delayMs,
  });

  final int x;
  final int y;
  final int delayMs;
}

final class CockpitWindowsKeySpec {
  const CockpitWindowsKeySpec({
    required this.virtualKey,
    this.modifiers = const <int>[],
    this.extended = false,
  });

  final int virtualKey;
  final List<int> modifiers;
  final bool extended;
}

List<CockpitPointerStep> cockpitInterpolateDragSteps({
  required int startX,
  required int startY,
  required int endX,
  required int endY,
  required int durationMs,
}) {
  if (durationMs <= 0) {
    return <CockpitPointerStep>[
      CockpitPointerStep(x: endX, y: endY, delayMs: 0),
    ];
  }
  final steps = math.max(1, math.min(60, (durationMs / 16).ceil()));
  final result = <CockpitPointerStep>[];
  var elapsedMs = 0;
  for (var index = 1; index <= steps; index += 1) {
    final targetMs = (durationMs * index / steps).round();
    final delayMs = targetMs - elapsedMs;
    elapsedMs = targetMs;
    final t = index / steps;
    result.add(
      CockpitPointerStep(
        x: (startX + (endX - startX) * t).round(),
        y: (startY + (endY - startY) * t).round(),
        delayMs: delayMs,
      ),
    );
  }
  return result;
}

({int verticalDelta, int horizontalDelta}) cockpitScrollWheelDeltas({
  required int startX,
  required int startY,
  required int endX,
  required int endY,
}) {
  const pixelsPerNotch = 100.0;
  const wheelDelta = 120;
  int toDelta(int rawDelta) {
    if (rawDelta == 0) {
      return 0;
    }
    final notches = (rawDelta / pixelsPerNotch).round();
    final resolvedNotches = notches == 0 ? (rawDelta > 0 ? 1 : -1) : notches;
    return resolvedNotches.clamp(-20, 20) * wheelDelta;
  }

  final dy = endY - startY;
  final dx = endX - startX;
  // Dragging upward (dy < 0) scrolls content down (negative WHEEL_DELTA).
  // Dragging leftward (dx < 0) scrolls content right (positive HWHEEL delta).
  return (verticalDelta: toDelta(dy), horizontalDelta: toDelta(-dx));
}

CockpitWindowsKeySpec? cockpitParseWindowsKeySpec(String value) {
  final trimmed = value.trim();
  if (trimmed.isEmpty) {
    return null;
  }
  final tokens = trimmed.split('+');
  final modifiers = <int>[];
  if (tokens.length > 1) {
    for (final rawModifier in tokens.sublist(0, tokens.length - 1)) {
      final modifier = switch (rawModifier.trim().toLowerCase()) {
        'cmd' || 'command' || 'meta' || 'super' || 'win' => _virtualKeyLWin,
        'ctrl' || 'control' => _virtualKeyControl,
        'shift' => _virtualKeyShift,
        'alt' || 'option' => _virtualKeyMenu,
        _ => null,
      };
      if (modifier == null) {
        return null;
      }
      if (!modifiers.contains(modifier)) {
        modifiers.add(modifier);
      }
    }
  }
  final keyToken = tokens.last.trim().toLowerCase();
  final resolved = switch (keyToken) {
    'enter' || 'return' => (vk: _virtualKeyReturn, extended: false),
    'escape' || 'esc' => (vk: _virtualKeyEscape, extended: false),
    'tab' => (vk: _virtualKeyTab, extended: false),
    'backspace' => (vk: _virtualKeyBackspace, extended: false),
    'delete' => (vk: _virtualKeyDelete, extended: true),
    'space' => (vk: _virtualKeySpace, extended: false),
    'left' ||
    'arrowleft' ||
    'arrow_left' => (vk: _virtualKeyLeft, extended: true),
    'up' || 'arrowup' || 'arrow_up' => (vk: _virtualKeyUp, extended: true),
    'right' ||
    'arrowright' ||
    'arrow_right' => (vk: _virtualKeyRight, extended: true),
    'down' ||
    'arrowdown' ||
    'arrow_down' => (vk: _virtualKeyDown, extended: true),
    'home' => (vk: _virtualKeyHome, extended: true),
    'end' => (vk: _virtualKeyEnd, extended: true),
    'pageup' || 'page_up' => (vk: _virtualKeyPageUp, extended: true),
    'pagedown' || 'page_down' => (vk: _virtualKeyPageDown, extended: true),
    _ => null,
  };
  if (resolved != null) {
    return CockpitWindowsKeySpec(
      virtualKey: resolved.vk,
      modifiers: modifiers,
      extended: resolved.extended,
    );
  }
  if (modifiers.isNotEmpty && keyToken.length == 1) {
    final code = keyToken.codeUnitAt(0);
    if ((code >= 0x61 && code <= 0x7A) || (code >= 0x30 && code <= 0x39)) {
      return CockpitWindowsKeySpec(
        virtualKey: keyToken.toUpperCase().codeUnitAt(0),
        modifiers: modifiers,
      );
    }
  }
  return null;
}

Future<void> cockpitExecuteWindowsNativeInput(
  List<String> arguments, {
  required Duration timeout,
}) async {
  if (!Platform.isWindows) {
    throw const CockpitWindowsWindowException(
      'windowsHostRequired',
      'Windows input requires a Windows host.',
    );
  }
  if (arguments.length < 3) {
    throw const FormatException('Windows native input arguments are invalid.');
  }

  final deadline = _CockpitWindowsInputDeadline(timeout);
  final action = arguments[0];
  final appId = arguments[1];
  final processId = arguments[2].isEmpty ? null : int.tryParse(arguments[2]);
  final input = _CockpitWindowsInputApi.instance;

  Future<void> activate() => cockpitResolveWindowsWindowTarget(
    appId: appId,
    processId: processId,
    timeout: deadline.remaining,
    activationSettleDelay: const Duration(milliseconds: 150),
  );

  switch (action) {
    case 'activateWindow':
      await activate();
    case 'tap':
      _requireArgumentCount(arguments, 5);
      cockpitEnsureWindowsDpiAwareness();
      input.movePointer(_coordinate(arguments[3]), _coordinate(arguments[4]));
      input.sendMouse(buttonDown: true);
      await deadline.delay(const Duration(milliseconds: 50));
      input.sendMouse(buttonDown: false);
    case 'longPress':
      _requireArgumentCount(arguments, 6);
      cockpitEnsureWindowsDpiAwareness();
      input.movePointer(_coordinate(arguments[3]), _coordinate(arguments[4]));
      input.sendMouse(buttonDown: true);
      try {
        await deadline.delay(
          Duration(milliseconds: _nonNegativeInt(arguments[5], 'durationMs')),
        );
      } finally {
        input.sendMouse(buttonDown: false);
      }
    case 'drag':
      _requireArgumentCount(arguments, 8);
      cockpitEnsureWindowsDpiAwareness();
      final startX = _coordinate(arguments[3]);
      final startY = _coordinate(arguments[4]);
      final endX = _coordinate(arguments[5]);
      final endY = _coordinate(arguments[6]);
      final durationMs = _nonNegativeInt(arguments[7], 'durationMs');
      input.movePointer(startX, startY);
      input.sendMouse(buttonDown: true);
      try {
        final steps = cockpitInterpolateDragSteps(
          startX: startX,
          startY: startY,
          endX: endX,
          endY: endY,
          durationMs: durationMs,
        );
        for (final step in steps) {
          await deadline.delay(Duration(milliseconds: step.delayMs));
          input.movePointer(step.x, step.y);
        }
      } finally {
        input.sendMouse(buttonDown: false);
      }
    case 'scroll':
      _requireArgumentCount(arguments, 8);
      cockpitEnsureWindowsDpiAwareness();
      final startX = _coordinate(arguments[3]);
      final startY = _coordinate(arguments[4]);
      final endX = _coordinate(arguments[5]);
      final endY = _coordinate(arguments[6]);
      final durationMs = _nonNegativeInt(arguments[7], 'durationMs');
      input.movePointer(startX, startY);
      final deltas = cockpitScrollWheelDeltas(
        startX: startX,
        startY: startY,
        endX: endX,
        endY: endY,
      );
      if (deltas.verticalDelta != 0 || deltas.horizontalDelta != 0) {
        final ticks = math.max(1, math.min(20, (durationMs / 25).ceil()));
        var sentY = 0;
        var sentX = 0;
        var elapsedMs = 0;
        for (var index = 1; index <= ticks; index += 1) {
          final targetY = (deltas.verticalDelta * index / ticks).round();
          final targetX = (deltas.horizontalDelta * index / ticks).round();
          final stepY = targetY - sentY;
          final stepX = targetX - sentX;
          sentY = targetY;
          sentX = targetX;
          if (stepY != 0) {
            input.sendWheel(delta: stepY, horizontal: false);
          }
          if (stepX != 0) {
            input.sendWheel(delta: stepX, horizontal: true);
          }
          if (index < ticks && durationMs > 0) {
            final targetMs = (durationMs * index / ticks).round();
            final delayMs = targetMs - elapsedMs;
            elapsedMs = targetMs;
            await deadline.delay(Duration(milliseconds: delayMs));
          }
        }
      }
    case 'typeText':
      _requireArgumentCount(arguments, 4);
      await activate();
      deadline.ensureRemaining();
      input.sendText(arguments[3]);
    case 'pressKey':
      _requireArgumentCount(arguments, 5);
      await activate();
      final repeat = _positiveInt(arguments[4], 'repeat');
      for (var index = 0; index < repeat; index += 1) {
        deadline.ensureRemaining();
        input.sendKey(arguments[3]);
      }
    case 'pressBack':
      await activate();
      deadline.ensureRemaining();
      input.sendVirtualKey(_virtualKeyEscape);
    default:
      throw FormatException('Unsupported Windows native input action: $action');
  }
}

void _requireArgumentCount(List<String> arguments, int count) {
  if (arguments.length != count) {
    throw const FormatException('Windows native input arguments are invalid.');
  }
}

int _coordinate(String value) {
  final parsed = int.tryParse(value);
  if (parsed == null) throw FormatException('Invalid coordinate: $value');
  return parsed;
}

int _nonNegativeInt(String value, String name) {
  final parsed = int.tryParse(value);
  if (parsed == null || parsed < 0) {
    throw FormatException('$name must be a non-negative integer.');
  }
  return parsed;
}

int _positiveInt(String value, String name) {
  final parsed = int.tryParse(value);
  if (parsed == null || parsed <= 0) {
    throw FormatException('$name must be a positive integer.');
  }
  return parsed;
}

final class _CockpitWindowsInputDeadline {
  _CockpitWindowsInputDeadline(this.timeout)
    : stopwatch = Stopwatch()..start() {
    if (timeout <= Duration.zero) {
      throw TimeoutException('Windows native input deadline expired.');
    }
  }

  final Duration timeout;
  final Stopwatch stopwatch;

  Duration get remaining {
    final value = timeout - stopwatch.elapsed;
    if (value <= Duration.zero) {
      throw TimeoutException('Windows native input deadline expired.');
    }
    return value;
  }

  void ensureRemaining() {
    remaining;
  }

  Future<void> delay(Duration duration) async {
    if (duration <= Duration.zero) {
      ensureRemaining();
      return;
    }
    if (duration > remaining) {
      throw TimeoutException('Windows native input deadline expired.');
    }
    await Future<void>.delayed(duration);
    ensureRemaining();
  }
}

final class _CockpitWindowsInputApi {
  _CockpitWindowsInputApi._() : _user32 = DynamicLibrary.open('user32.dll') {
    _setCursorPosition = _user32
        .lookupFunction<_SetCursorPositionNative, _SetCursorPositionDart>(
          'SetCursorPos',
        );
    _sendInput = _user32.lookupFunction<_SendInputNative, _SendInputDart>(
      'SendInput',
    );
  }

  static final _CockpitWindowsInputApi instance = _CockpitWindowsInputApi._();

  final DynamicLibrary _user32;
  late final _SetCursorPositionDart _setCursorPosition;
  late final _SendInputDart _sendInput;

  void movePointer(int x, int y) {
    if (_setCursorPosition(x, y) == 0) {
      throw const CockpitWindowsWindowException(
        'windowsPointerMoveFailed',
        'Windows could not move the pointer to the requested coordinate.',
      );
    }
  }

  void sendMouse({required bool buttonDown}) {
    final inputs = calloc<_WindowsInput>();
    try {
      inputs.ref.type = _inputMouse;
      inputs.ref.data.mouse.dwFlags = buttonDown
          ? _mouseEventLeftDown
          : _mouseEventLeftUp;
      _submit(inputs, 1);
    } finally {
      calloc.free(inputs);
    }
  }

  void sendWheel({required int delta, required bool horizontal}) {
    final inputs = calloc<_WindowsInput>();
    try {
      inputs.ref.type = _inputMouse;
      inputs.ref.data.mouse.mouseData = delta & 0xFFFFFFFF;
      inputs.ref.data.mouse.dwFlags = horizontal
          ? _mouseEventHWheel
          : _mouseEventWheel;
      _submit(inputs, 1);
    } finally {
      calloc.free(inputs);
    }
  }

  void sendVirtualKey(int virtualKey, {bool extended = false}) {
    final flags = extended ? _keyEventExtendedKey : 0;
    final inputs = calloc<_WindowsInput>(2);
    try {
      inputs[0].type = _inputKeyboard;
      inputs[0].data.keyboard.wVk = virtualKey;
      inputs[0].data.keyboard.dwFlags = flags;
      inputs[1].type = _inputKeyboard;
      inputs[1].data.keyboard.wVk = virtualKey;
      inputs[1].data.keyboard.dwFlags = flags | _keyEventKeyUp;
      _submit(inputs, 2);
    } finally {
      calloc.free(inputs);
    }
  }

  void sendKeySpec(CockpitWindowsKeySpec spec) {
    final count = (spec.modifiers.length + 1) * 2;
    final inputs = calloc<_WindowsInput>(count);
    try {
      var cursor = 0;
      for (final modifier in spec.modifiers) {
        inputs[cursor].type = _inputKeyboard;
        inputs[cursor].data.keyboard.wVk = modifier;
        cursor += 1;
      }
      final mainFlags = spec.extended ? _keyEventExtendedKey : 0;
      inputs[cursor].type = _inputKeyboard;
      inputs[cursor].data.keyboard.wVk = spec.virtualKey;
      inputs[cursor].data.keyboard.dwFlags = mainFlags;
      cursor += 1;
      inputs[cursor].type = _inputKeyboard;
      inputs[cursor].data.keyboard.wVk = spec.virtualKey;
      inputs[cursor].data.keyboard.dwFlags = mainFlags | _keyEventKeyUp;
      cursor += 1;
      for (final modifier in spec.modifiers.reversed) {
        inputs[cursor].type = _inputKeyboard;
        inputs[cursor].data.keyboard.wVk = modifier;
        inputs[cursor].data.keyboard.dwFlags = _keyEventKeyUp;
        cursor += 1;
      }
      _submit(inputs, count);
    } finally {
      calloc.free(inputs);
    }
  }

  void sendText(String text) {
    if (text.isEmpty) return;
    final codeUnits = text.codeUnits;
    final inputs = calloc<_WindowsInput>(codeUnits.length * 2);
    try {
      for (var index = 0; index < codeUnits.length; index += 1) {
        final down = inputs[index * 2];
        down.type = _inputKeyboard;
        down.data.keyboard.wScan = codeUnits[index];
        down.data.keyboard.dwFlags = _keyEventUnicode;
        final up = inputs[index * 2 + 1];
        up.type = _inputKeyboard;
        up.data.keyboard.wScan = codeUnits[index];
        up.data.keyboard.dwFlags = _keyEventUnicode | _keyEventKeyUp;
      }
      _submit(inputs, codeUnits.length * 2);
    } finally {
      calloc.free(inputs);
    }
  }

  void sendKey(String value) {
    final spec = cockpitParseWindowsKeySpec(value);
    if (spec != null) {
      sendKeySpec(spec);
    } else {
      sendText(value);
    }
  }

  void _submit(Pointer<_WindowsInput> inputs, int count) {
    final sent = _sendInput(count, inputs, sizeOf<_WindowsInput>());
    if (sent != count) {
      throw CockpitWindowsWindowException(
        'windowsInputRejected',
        'Windows accepted $sent of $count requested input events.',
      );
    }
  }
}

const int _inputMouse = 0;
const int _inputKeyboard = 1;
const int _mouseEventLeftDown = 0x0002;
const int _mouseEventLeftUp = 0x0004;
const int _mouseEventWheel = 0x0800;
const int _mouseEventHWheel = 0x1000;
const int _keyEventExtendedKey = 0x0001;
const int _keyEventKeyUp = 0x0002;
const int _keyEventUnicode = 0x0004;
const int _virtualKeyBackspace = 0x08;
const int _virtualKeyTab = 0x09;
const int _virtualKeyReturn = 0x0D;
const int _virtualKeyShift = 0x10;
const int _virtualKeyControl = 0x11;
const int _virtualKeyMenu = 0x12;
const int _virtualKeyEscape = 0x1B;
const int _virtualKeySpace = 0x20;
const int _virtualKeyPageUp = 0x21;
const int _virtualKeyPageDown = 0x22;
const int _virtualKeyEnd = 0x23;
const int _virtualKeyHome = 0x24;
const int _virtualKeyLeft = 0x25;
const int _virtualKeyUp = 0x26;
const int _virtualKeyRight = 0x27;
const int _virtualKeyDown = 0x28;
const int _virtualKeyDelete = 0x2E;
const int _virtualKeyLWin = 0x5B;

final class _WindowsMouseInput extends Struct {
  @Int32()
  external int dx;

  @Int32()
  external int dy;

  @Uint32()
  external int mouseData;

  @Uint32()
  external int dwFlags;

  @Uint32()
  external int time;

  @IntPtr()
  external int dwExtraInfo;
}

final class _WindowsKeyboardInput extends Struct {
  @Uint16()
  external int wVk;

  @Uint16()
  external int wScan;

  @Uint32()
  external int dwFlags;

  @Uint32()
  external int time;

  @IntPtr()
  external int dwExtraInfo;
}

final class _WindowsHardwareInput extends Struct {
  @Uint32()
  external int message;

  @Uint16()
  external int parameterLow;

  @Uint16()
  external int parameterHigh;
}

final class _WindowsInputUnion extends Union {
  external _WindowsMouseInput mouse;
  external _WindowsKeyboardInput keyboard;
  external _WindowsHardwareInput hardware;
}

final class _WindowsInput extends Struct {
  @Uint32()
  external int type;

  external _WindowsInputUnion data;
}

typedef _SetCursorPositionNative = Int32 Function(Int32, Int32);
typedef _SetCursorPositionDart = int Function(int, int);
typedef _SendInputNative =
    Uint32 Function(Uint32, Pointer<_WindowsInput>, Int32);
typedef _SendInputDart = int Function(int, Pointer<_WindowsInput>, int);
