import 'dart:io';

import '../network/cockpit_http_network_observer_io.dart';

bool isCockpitFileSystemException(Object error) => error is FileSystemException;

Object? currentCockpitHttpOverrides() => HttpOverrides.current;

void restoreCockpitHttpOverrides(Object? previous) {
  HttpOverrides.global = previous is HttpOverrides ? previous : null;
}

Object? installCockpitHttpOverrides(Object observer) {
  if (observer is! CockpitHttpNetworkObserver) {
    return HttpOverrides.current;
  }
  final previous = HttpOverrides.current;
  if (!observer.hasAttachedParentOverrides) {
    observer.attachParentOverrides(previous);
  }
  HttpOverrides.global = observer;
  return previous;
}
