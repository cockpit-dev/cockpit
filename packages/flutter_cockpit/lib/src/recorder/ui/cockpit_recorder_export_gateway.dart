import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:flutter/services.dart';

export 'cockpit_recorder_file_export_gateway_web.dart'
    if (dart.library.io) 'cockpit_recorder_file_export_gateway_io.dart';

/// Where the recorder panel persists an exported flow bundle.
///
/// The panel's save affordance goes through an injected gateway so hosts can
/// route YAML into their own storage (app documents, a share sheet, a remote
/// sink) without the panel knowing about any of them.
abstract interface class CockpitRecorderExportGateway {
  /// Persists [bundle] and returns the location or message to surface.
  Future<String> persist(CockpitRecordedFlowBundle bundle);
}

/// Copies exported case YAML to the system clipboard. Used directly by the
/// panel — not a gateway implementation, because clipboard writes settle on
/// their own and need no persistence routing.
Future<void> cockpitRecorderClipboardCopy(String caseYaml) {
  return Clipboard.setData(ClipboardData(text: caseYaml));
}
