import 'package:cockpit_protocol/cockpit_protocol.dart';

import 'cockpit_recorder_export_gateway.dart';

/// Web/Wasm placeholder for [CockpitRecorderFileExportGateway].
///
/// Hosts running without `dart:io` should inject a custom
/// [CockpitRecorderExportGateway] or use [cockpitRecorderClipboardCopy].
final class CockpitRecorderFileExportGateway
    implements CockpitRecorderExportGateway {
  /// Creates a file-export placeholder; [directoryResolver] is unused on Web.
  CockpitRecorderFileExportGateway({String Function()? directoryResolver});

  @override
  Future<String> persist(CockpitRecordedFlowBundle bundle) {
    throw UnsupportedError(
      'CockpitRecorderFileExportGateway is unavailable on Web/Wasm.',
    );
  }
}
