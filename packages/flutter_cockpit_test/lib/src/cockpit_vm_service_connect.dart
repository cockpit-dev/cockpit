import 'package:vm_service/vm_service.dart';

import 'cockpit_vm_service_connect_web.dart'
    if (dart.library.io) 'cockpit_vm_service_connect_io.dart';

Future<VmService> connectCockpitVmService(Uri uri) =>
    connectCockpitVmServicePlatform(uri);
