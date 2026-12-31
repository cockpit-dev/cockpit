enum CockpitTestFeature {
  inAppControl,
  flutterViewCapture,
  nativeScreenCapture,
  hostAutomation,
  viewportResize,
  performanceCapture,
  world,
  inspectStyle,
  visualComparison,
  runtimeErrors,
}

abstract interface class CockpitTestFeatureProvider {
  Future<Set<CockpitTestFeature>> describeFeatures();
}
