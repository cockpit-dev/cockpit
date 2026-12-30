import 'cockpit_supervisor_operation_catalog.dart';

final class CockpitSupervisorOperationSchema {
  CockpitSupervisorOperationSchema._();

  static Map<String, Object?> document() =>
      CockpitSupervisorOperationCatalog.registry.schemaDocument();
}
