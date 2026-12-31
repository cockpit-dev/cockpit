import 'dart:io';

String? readCockpitRuntimeVersion() {
  try {
    return Platform.version;
  } on UnsupportedError {
    return null;
  }
}
