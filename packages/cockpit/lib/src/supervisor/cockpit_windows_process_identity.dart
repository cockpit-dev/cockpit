import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

const int _processQueryLimitedInformation = 0x1000;
const int _stillActive = 259;

/// Encodes a Win32 `FILETIME` (`dwLowDateTime`, `dwHighDateTime`) as an
/// unsigned 64-bit UTC tick count matching `DateTime.ToFileTimeUtc()`.
String formatWindowsFileTimeUtc({
  required int lowDateTime,
  required int highDateTime,
}) {
  final value =
      (BigInt.from(highDateTime & 0xFFFFFFFF) << 32) |
      BigInt.from(lowDateTime & 0xFFFFFFFF);
  return value.toString();
}

/// Reads the UTC creation `FILETIME` of an active Windows process via native
/// `kernel32.dll` FFI so GUI-subsystem callers never spawn PowerShell or block
/// on redirected stdin handles.
///
/// Returns `null` when the process does not exist, cannot be queried, has
/// already exited (`GetExitCodeProcess != STILL_ACTIVE`), or reports a zero
/// creation time.
String? readWindowsProcessStartIdentity(int processId) {
  if (!Platform.isWindows) {
    throw UnsupportedError('Windows process identity requires Windows.');
  }
  if (processId <= 1) return null;

  final api = _CockpitWindowsProcessIdentityApi.instance;
  final handle = api.openProcess(_processQueryLimitedInformation, 0, processId);
  if (handle == 0) return null;

  final exitCode = calloc<Uint32>();
  final times = calloc<_WindowsFileTime>(4);
  try {
    if (api.getExitCodeProcess(handle, exitCode) == 0 ||
        exitCode.value != _stillActive) {
      return null;
    }
    if (api.getProcessTimes(handle, times, times + 1, times + 2, times + 3) ==
        0) {
      return null;
    }
    final creation = times.ref;
    if (creation.dwLowDateTime == 0 && creation.dwHighDateTime == 0) {
      return null;
    }
    final exitTime = (times + 1).ref;
    if (exitTime.dwLowDateTime != 0 || exitTime.dwHighDateTime != 0) {
      return null;
    }
    return formatWindowsFileTimeUtc(
      lowDateTime: creation.dwLowDateTime,
      highDateTime: creation.dwHighDateTime,
    );
  } finally {
    calloc.free(times);
    calloc.free(exitCode);
    api.closeHandle(handle);
  }
}

final class _WindowsFileTime extends Struct {
  @Uint32()
  external int dwLowDateTime;

  @Uint32()
  external int dwHighDateTime;
}

final class _CockpitWindowsProcessIdentityApi {
  _CockpitWindowsProcessIdentityApi._()
    : _library = DynamicLibrary.open('kernel32.dll') {
    openProcess = _library.lookupFunction<_OpenProcessNative, _OpenProcessDart>(
      'OpenProcess',
    );
    getExitCodeProcess = _library
        .lookupFunction<_GetExitCodeProcessNative, _GetExitCodeProcessDart>(
          'GetExitCodeProcess',
        );
    getProcessTimes = _library
        .lookupFunction<_GetProcessTimesNative, _GetProcessTimesDart>(
          'GetProcessTimes',
        );
    closeHandle = _library.lookupFunction<_CloseHandleNative, _CloseHandleDart>(
      'CloseHandle',
    );
  }

  static final _CockpitWindowsProcessIdentityApi instance =
      _CockpitWindowsProcessIdentityApi._();

  final DynamicLibrary _library;
  late final _OpenProcessDart openProcess;
  late final _GetExitCodeProcessDart getExitCodeProcess;
  late final _GetProcessTimesDart getProcessTimes;
  late final _CloseHandleDart closeHandle;
}

typedef _OpenProcessNative =
    IntPtr Function(
      Uint32 desiredAccess,
      Int32 inheritHandle,
      Uint32 processId,
    );
typedef _OpenProcessDart =
    int Function(int desiredAccess, int inheritHandle, int processId);
typedef _GetExitCodeProcessNative =
    Int32 Function(IntPtr process, Pointer<Uint32> exitCode);
typedef _GetExitCodeProcessDart =
    int Function(int process, Pointer<Uint32> exitCode);
typedef _GetProcessTimesNative =
    Int32 Function(
      IntPtr process,
      Pointer<_WindowsFileTime> creationTime,
      Pointer<_WindowsFileTime> exitTime,
      Pointer<_WindowsFileTime> kernelTime,
      Pointer<_WindowsFileTime> userTime,
    );
typedef _GetProcessTimesDart =
    int Function(
      int process,
      Pointer<_WindowsFileTime> creationTime,
      Pointer<_WindowsFileTime> exitTime,
      Pointer<_WindowsFileTime> kernelTime,
      Pointer<_WindowsFileTime> userTime,
    );
typedef _CloseHandleNative = Int32 Function(IntPtr handle);
typedef _CloseHandleDart = int Function(int handle);
