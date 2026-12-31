<div align="center">
  <a href="https://github.com/cockpit-dev/cockpit">
    <img src="https://raw.githubusercontent.com/cockpit-dev/cockpit/main/assets/brand/cockpit-mark.svg" width="128" alt="Cockpit logo">
  </a>
  <h1>flutter_cockpit</h1>
  <p><strong>The first-class Flutter development adapter for Cockpit.</strong></p>
  <p>
    <a href="https://pub.dev/packages/flutter_cockpit"><img src="https://img.shields.io/pub/v/flutter_cockpit?logo=flutter&amp;label=pub.dev" alt="flutter_cockpit version on pub.dev"></a>
    <a href="https://pub.dev/packages/flutter_cockpit/score"><img src="https://img.shields.io/pub/points/flutter_cockpit?logo=flutter" alt="flutter_cockpit pub points"></a>
    <a href="https://pub.dev/packages/flutter_cockpit/score"><img src="https://img.shields.io/pub/likes/flutter_cockpit?logo=flutter" alt="flutter_cockpit likes on pub.dev"></a>
    <a href="https://pub.dev/packages/flutter_cockpit/score"><img src="https://img.shields.io/pub/popularity/flutter_cockpit?logo=flutter" alt="flutter_cockpit popularity on pub.dev"></a>
  </p>
  <p>
    <a href="https://github.com/cockpit-dev/cockpit/actions/workflows/example-e2e.yml"><img src="https://github.com/cockpit-dev/cockpit/actions/workflows/example-e2e.yml/badge.svg?branch=main" alt="CI"></a>
    <a href="https://flutter.dev"><img src="https://img.shields.io/badge/Flutter-%E2%89%A53.32.0-02569B?logo=flutter&amp;logoColor=white" alt="Flutter 3.32.0 or newer"></a>
    <a href="https://github.com/cockpit-dev/cockpit#black-box-targets"><img src="https://img.shields.io/badge/platforms-6%20supported-2E7D32" alt="Android, iOS, macOS, Linux, Windows, and web"></a>
    <a href="https://github.com/cockpit-dev/cockpit/blob/main/packages/flutter_cockpit/LICENSE"><img src="https://img.shields.io/github/license/cockpit-dev/cockpit" alt="MIT license"></a>
  </p>
  <p><a href="https://github.com/cockpit-dev/cockpit/blob/main/packages/flutter_cockpit/README.md">English</a> · <a href="https://github.com/cockpit-dev/cockpit/blob/main/packages/flutter_cockpit/README.zh-CN.md">简体中文</a></p>
</div>

`flutter_cockpit` is Cockpit's first-class in-app adapter for AI-driven Flutter
development, inspection, and control. It is independent from the black-box
path used for installed production applications.

It provides:

- runtime bootstrap through `FlutterCockpit.runApp` or `FlutterCockpitApp`
- command execution for taps, hover, text input, real wheel/trackpad input, gestures, waits, assertions, screenshots, and snapshots
- remote session transport over HTTP on VM platforms and the Cockpit WebSocket
  bridge on web
- structured Widget, Element, RenderObject, semantics, route, focus, log,
  runtime error, HTTP/SSE/WebSocket network, and rebuild state
- snapshot, artifact, recording, and bundle models
- an opt-in in-app interaction recorder that turns real user interaction
  into replayable `cockpit.test/v2` cases
- an explicit bounded `CockpitPerformanceCollector` for engine frame timings,
  display-aware budgets, cache peaks, and action-level profiling
- target, plane, surface, and fallback-aware runtime models for AI-first summaries

## Install

Requires Flutter 3.32.0 or newer.

The default integration is a Dart-only entrypoint in the real Flutter project:

```yaml
# app/pubspec.yaml
dev_dependencies:
  flutter_cockpit: any
```

```text
app/
  pubspec.yaml
  lib/                  # production code
  cockpit/
    main.dart
    cockpit_bootstrap.dart
```

Do not add `flutter_cockpit` imports to production `lib/` code. Keep every
integration import and all integration code under `cockpit/`; the production
entrypoint remains unchanged. This
mode keeps the real native host, application identifiers, permissions,
entitlements, flavors, and deep-link configuration.

If package isolation is intentional, `cockpit/` may instead be a separate
non-published Flutter module with its own `pubspec.yaml` and a path/workspace
dependency on the application. That module has its own Dart package name and,
when it owns platform folders, its own native application identity; keep its
native configuration synchronized with the real app.

Darwin integration supports both CocoaPods and Swift Package Manager. The
package includes an iOS and macOS `.podspec` as well as `Package.swift`
manifests backed by the same native sources and privacy manifests. Flutter uses
the integration selected by the host project, so CocoaPods projects do not
need to migrate to SwiftPM.

The runtime package declares native plugin entries for Android, iOS, macOS,
Linux, Windows, and web. That lets app-window screenshots and recording
fallbacks register consistently whenever the cockpit entrypoint is compiled.
Keep the integration isolated by importing it only from `cockpit/`, never from
production `lib/` code. Flutter-view screenshots, Element-based inspection and
control, network signals, runtime diagnostics, and remote sessions work in-app
without requiring application-authored `Semantics`. System dialogs,
notifications, host screenshots, and host recordings should still be driven by
`cockpit` system actions so capability discovery and platform fallbacks remain
truthful.

### Install For AI Agents

Ask the current AI host to install the shared runtime and use the default CLI +
Skill control surface:

```text
First fetch and read the complete Cockpit installation guide with `curl -fsSL https://raw.githubusercontent.com/cockpit-dev/cockpit/main/skills/cockpit/INSTALL.md`, then install or update the Cockpit runtime once and load the complete Skill. Use CLI + Skill as the default control surface; configure one Cockpit MCP server only if this host cannot reliably run shell commands or typed tools are explicitly needed. Do not configure a second MCP server or duplicate Skill copy.
```

The guide covers Codex, Claude Code, Cursor, Gemini CLI, Kiro, OpenCode, Pi,
Oh My Pi, Cline, GitHub Copilot, Windsurf, Roo Code, and portable fallback
installation.

## Optional Isolated Module

Create a non-published Flutter package under `cockpit/` only when an isolated
development host is required. It depends locally on the real application and
keeps `flutter_cockpit` in the module's `dev_dependencies`. The globally installed `cockpit` CLI is not an application dependency.

```yaml
# cockpit/pubspec.yaml
name: your_app_cockpit
publish_to: none

environment:
  sdk: '>=3.8.0 <4.0.0'
  flutter: '>=3.32.0'

dependencies:
  flutter:
    sdk: flutter
  your_app:
    path: ..

dev_dependencies:
  flutter_cockpit: any
```

Replace `your_app` with the actual application package name and run
`flutter pub get` inside `cockpit/`.

If the application uses a Pub workspace, add `cockpit/` to the root
`workspace` list, add `resolution: workspace` to the shell manifest, and use a
compatible application version constraint instead of `path: ..`. Run
`flutter pub get` from the workspace root. This keeps the shell locally
resolved without adding Cockpit to the production package dependencies.

```dart
import 'package:flutter/material.dart';
import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';

import 'package:your_app/app_shell.dart';

Future<void> main() async {
  runApp(buildCockpitDevelopmentApp());
}

Widget buildCockpitDevelopmentApp() {
  return FlutterCockpitApp(
    config: FlutterCockpitConfig.production(
      remoteSession: CockpitRemoteSessionConfiguration.resolveFromEnvironment(
        fallback: const CockpitRemoteSessionConfiguration(
          enabled: true,
          host: '127.0.0.1',
          port: 47331,
        ),
      ),
    ),
    child: MaterialApp(
      navigatorObservers: <NavigatorObserver>[
        FlutterCockpit.navigatorObserver,
      ],
      home: const AppShell(),
    ),
  );
}
```

Replace `package:your_app/app_shell.dart` with the import that already exposes
your app root widget or bootstrap. Cockpit's target launch operation injects
the `FLUTTER_COCKPIT_REMOTE_*` dart-defines, so
`resolveFromEnvironment(...)` enables the remote surface without taking over
the production bootstrap.
Only wire `FlutterCockpit.navigatorObserver` from the standalone shell entrypoint. `FlutterCockpitApp` automatically discovers the public `RouteInformationProvider` used by Flutter Router, `RouterConfig`, `go_router`, and other Router-based libraries, so an app-owned router normally needs no additional route bridge.

### Expose app state for test judgments

`appStateProvider` lets the application decide what runtime facts a test may
read back through the `describeApp` command on any surface. It is evaluated at
call time, so the report is always current:

```dart
return FlutterCockpitApp(
  appStateProvider: (context) => <String, Object?>{
    'environment': AppEnvironment.current.name,
    'featureFlags': FeatureFlags.all,
    'account': <String, Object?>{'plan': session.plan.name},
  },
  child: MaterialApp(...),
);
```

The payload is normalized to JSON-safe values, values under sensitive-looking
keys (passwords, tokens, API keys) are masked, and the report is capped at
eight nesting levels and 64 KiB before it leaves the app process. Keep it to
facts a test legitimately needs; a provider that throws or exceeds the bounds
fails that command with a structured error instead of corrupting the session.

Every `describeApp` report also carries the standard settings Cockpit derives
from the live widget tree, so consumers learn the effective configuration even
before an app wires a provider: `locale` (the resolved BCP-47 tag, for example
`en_GB`), `brightness` (`light`/`dark`), `themeColor` (the effective primary
color as `#RRGGBB`), `textScale`, and `platform`. Values are read at command
time and follow theme or locale changes immediately; app-authored keys with
the same names win over the derived ones.

### Register app actions for quick operations

`appActions` is the write-side counterpart: the application registers named
actions that tests, assistants, and the `cockpit dev` CLI can invoke directly
with arguments, without scripting UI navigation. Typical uses are quick
settings such as switching theme, locale, or day/night mode:

```dart
return FlutterCockpitApp(
  appActions: <String, CockpitAppAction>{
    'setThemeMode': (context, arguments) async {
      final mode = arguments['mode'] as String;
      await settingsController.setThemeMode(
        ThemeMode.values.byName(mode),
      );
      return <String, Object?>{'themeMode': mode};
    },
  },
  child: MaterialApp(...),
);
```

Handlers run on the app side with the live `BuildContext`, may be sync or
async, and return an optional JSON object that is normalized, redacted, and
size-bounded exactly like an app state report. Registered names are listed in
the `actions` key of every `describeApp` report, so a caller can discover what
is available before invoking. Only registered actions are invocable — an
unknown name fails with `appActionNotFound`, an argument mismatch with
`appActionInvalidArguments`, and a handler error with `appActionFailed`
carrying the thrown error's message. Invoke them with the `appAction` command,
the `appAction()` tester method, the `cockpit dev app-action NAME KEY=VALUE`
CLI (which also accepts a raw JSON object for complex arguments), or the
`appAction` action in `cockpit.test/v2` cases.

For nested navigators, create one observer per navigator so route state can return to the parent stack after a nested pop:

```dart
Navigator(
  observers: <NavigatorObserver>[
    FlutterCockpit.createNavigatorObserver(),
  ],
  onGenerateRoute: buildRoute,
)
```

The same factory works with router libraries that expose navigator observers, including root and shell navigators. For dynamically created routers that cannot be discovered from the mounted tree, bind their public provider from `cockpit/` with `FlutterCockpit.bindRouteInformationProvider(...)`. Use `FlutterCockpit.setCurrentRouteName(...)` only when a router exposes neither a provider nor observers; `flutter_cockpit` does not depend on any third-party router package.

Run it with:

```bash
cd cockpit
flutter run --target main.dart
```

## What The Runtime Exposes

- low-intrusion root bootstrap
- command routing and execution
- UI snapshots with live, baseline, investigate, and forensic diagnostic
  profiles, including bounded mounted Element trees
- accessibility, network, runtime, and rebuild signals
- screenshot and recording requests
- interaction recording with in-app verify replay and case export
- remote session status and command endpoints
- deterministic `CockpitWorld` (`cockpit.world/v1`) runtime spanning L1
  HTTP/SSE/WebSocket, L2 environment, L3 platform channels, L4 fixtures, and
  open `extensions`
- unified `CockpitAppExtension` host for state contributors, control actions,
  widget adapters, navigation adapters, idle contributors, and interceptors
- single-pass `CockpitStyleInspector` for live visual property snapshots
- pure-Dart entrypoint kept free of `dart:io` imports for clean web and Wasm
  compilation

### Interaction recorder

The interaction recorder captures real user interaction — taps, long presses,
committed text, scrolls, and route changes — resolves each hit to locator
candidates, and exports a replayable `cockpit.test/v2` case with weak
assertions. It is opt-in, unavailable in release builds, and needs no UI code
on the app side:

```dart
FlutterCockpitApp(
  config: const FlutterCockpitConfig.production().copyWith(
    recorder: const FlutterCockpitRecorderConfig(enabled: true),
  ),
  child: app,
)
```

The default `floatingBall` host mounts a draggable ball that expands into the
recorder panel; `guest` and `headless` modes mount nothing, for apps that host
the panel in their own floating window or drive recording remotely through
`cockpit record`, the Console screen, or the `recorder_*` MCP tools. Every
surface shares the same session commands, and a recording can be verified
in-app with replay before export. See the
[host integration guide](https://github.com/cockpit-dev/cockpit/blob/main/docs/recorder/host-integration.md)
for the four public surfaces and the exclusion tiers.

### Frame timing capture

Performance collection is opt-in. The runtime keeps no timing callback attached
until a caller starts a collector, and stopping it returns a bounded report with
the original engine timestamps rather than a wall-clock approximation:

```dart
final collector = FlutterCockpit.performanceCollector;
collector.start();
// exercise the app through Cockpit
final report = collector.stop(stepId: 'open-list');
```

The report includes raw vsync and raster-finish wall-time timestamps,
build/raster/vsync/total durations, p50/p90/p99/worst values, jank counts,
cache peaks, and (from the integration-test facade) bounded process RSS
samples with start/end/peak/delta summaries. It also carries an explicit
`dropped` count when the retention limit is
reached. Aggregates describe retained frames only; when `dropped.frames` is
present they are a bounded sample, not whole-capture percentiles. Empty phases
omit duration aggregates instead of reporting a fabricated zero. `fps` is
omitted unless the source frame timestamps prove a strictly increasing cadence.
Every report records the Flutter build mode; debug timings are diagnostic only,
while profile or release timings are suitable for performance decisions.
For VM timeline events and GC counts, use
`flutter_cockpit_test`'s `cockpit.profile`; unsupported platforms are reported
as unavailable instead of receiving guessed values.

### Deterministic worlds (`CockpitWorld`)

`CockpitWorld` (`cockpit.world/v1`) replaces ad-hoc backend or device setup with
one declarative document enforced inside the running app across four layers plus
an open `extensions` map:

- **L1 (`http` / `ws`)**: The `dart:io` network observer intercepts matching
  HTTP requests (inline responses, scripted SSE streams, response patches,
  delays, hit limits, aborts, and digest-addressed binary assets uploaded via
  `PUT /world/assets/<sha256>`) and WebSocket streams. Matched requests never
  leave the app and carry a `CockpitWorldMarker` in the network index.
- **L2 (`environment`)**: Overrides locale, brightness, text scale, platform,
  viewport, safe area, and feature flags through the runtime binding. Call
  `FlutterCockpit.markEnvironmentBound(locale: true, themeMode: true)` from a
  collaborative app shell when it binds `locale` or `themeMode` to
  `FlutterCockpit.environment`.
- **L3 (`channel`)**: Dual-binding platform channel interception and synthetic
  event dispatch with blocked-channel safety guards.
- **L4 (`fixtures`)**: Dispatches named seed fixtures to extension-registered
  handlers.
- **Extensions (`extensions`)**: Delivers custom JSON payloads to registered
  `CockpitWorldTransport` implementations.

Remote status advertises active state and available layers through `world` and
`worldTransports` (HTTP interception is unavailable on web, which lacks
`HttpOverrides`, and when a custom network observer bypasses Cockpit). The
`cockpit dev world apply|status|clear|capture` CLI, `world.apply` /
`world.clear` / `world.status` operations, `world` / `clearWorld` case steps,
and `applyWorld` / `clearWorld` / `withWorld` tester helpers drive
`POST /world/apply`, `POST /world/clear`, and `GET /world/status`.

Cold starts support a bootstrap gate: when `FLUTTER_COCKPIT_AWAIT_BOOTSTRAP` is
enabled (or overridden via `worldRestart.awaitBootstrap`),
`FlutterCockpit.ensureInitialized` waits up to `worldRestart.bootstrapTimeout`
for `POST /bootstrap/release` before running app startup code. Subsequent
changes persist in an isolated `cockpit-world/<launchId>/state.json` directory
(and `assets/`), keyed by `FLUTTER_COCKPIT_REMOTE_LAUNCH_ID` or
`worldRestart.directory`, so hot restarts preserve the active world and honor
clears without hitting CLI dart-define size limits. For runs Cockpit did not
start, supply `worldRestart.launchWorld`:

```dart
const FlutterCockpitConfiguration(
  worldRestart: FlutterCockpitWorldRestartConfiguration(
    launchWorld:
        '{"schemaVersion":"cockpit.world/v1","world":"offline","http":[{"id":"feed","path":"/feed","status":503}]}',
  ),
)
```

### App extensions and style inspection

Register unified `CockpitAppExtension` implementations on
`FlutterCockpitConfig.extensions` (or `FlutterCockpitConfiguration.extensions`)
to contribute `CockpitStateContributor`, `CockpitControlAction`,
`CockpitWidgetAdapter`, `CockpitNavigationAdapter`, `CockpitIdleContributor`,
and `CockpitCommandInterceptor` hooks from `cockpit/` without modifying
production `lib/` code. Navigation adapters unlock `describeRoutes`, `navigate`
(`cockpit dev routes` / `cockpit dev goto`), `openDeepLink`, and typed route
discovery; control actions unlock `describeActions` / `appAction`
(`cockpit dev actions` / `cockpit dev app-action`) with input schemas and
safety-effect declarations.

`CockpitStyleInspector` performs a single-pass `O(n)` traversal over the live
Element tree (pruning offscreen, offstage, zero-sized, and fully transparent
subtrees) to emit a bounded `CockpitStyleSnapshot` for `inspectStyle`
(`cockpit dev inspect-style`) and `assertStyle` checks.

On web and Wasm targets, `package:flutter_cockpit/flutter_cockpit.dart` stays
free of `dart:io` imports; `dart:io` HTTP/world implementations stay behind
conditional exports and the Flutter entrypoint
(`package:flutter_cockpit/flutter_cockpit_flutter.dart`).

### Development performance plugins

Register AOP or other instrumentation explicitly in the development shell. A
plugin is inert during normal app execution and receives a bounded sink only
while `cockpit.profile()` is running. Extend `CockpitPerformancePlugin` for
custom plugins; `open` creates a new `CockpitPerformancePluginRun` per capture,
which is the right place for mutable subscriptions and counters. For a small
stateless hook, use `CockpitPerformancePlugin.callbacks(...)`:

```dart
final class CheckoutPlugin extends CockpitPerformancePlugin {
  CheckoutPlugin() : super(id: 'checkout-aop');

  @override
  CockpitPerformancePluginRun open(CockpitPerformancePluginContext context) =>
      _CheckoutRun(context.sink);
}

final class _CheckoutRun extends CockpitPerformancePluginRun {
  _CheckoutRun(this.sink);

  final CockpitPerformanceSink sink;

  @override
  void start() {
    CheckoutHooks.onEvent = (name, data) {
      sink.instant(
        name,
        category: 'business',
        args: data,
        location: const CockpitPerformanceLocation(
          uri: 'package:checkout/checkout.dart',
          line: 42,
        ),
      );
    };
  }

  @override
  void stop(CockpitPerformancePluginStats stats) {
    CheckoutHooks.onEvent = null;
  }
}

final checkoutTrace = CheckoutPlugin();

FlutterCockpit.runApp(
  const AppShell(),
  config: FlutterCockpitConfig.production(
    performancePlugins: <CockpitPerformancePlugin>[checkoutTrace],
  ),
);
```

Use `sink.begin/end` or `sink.trace` for durations and `sink.counter` for
numeric samples. Events share the VM timeline's monotonic clock and carry the
plugin id, isolate, and optional source location. Payload depth, size,
category, sampling, event count, and plugin lifecycle time are bounded; invalid
values are rejected and plugin failures are isolated and reported in
`report.plugins`. Full JSON,
Chrome trace, and HTML exports retain the bounded events, while compact output
keeps only plugin counts and drop statistics. Keep adapters in `cockpit/` or
another development-only package; do not weave implicit global AOP into
production code.

Plugin setup and cleanup are each bounded by the plugin's
`CockpitPerformancePluginOptions.lifecycleTimeout` (two seconds by default).
The measured window closes before plugin cleanup and report generation, so
teardown work is not attributed to the profiled interaction.

Interaction ownership stays explicit: merged ancestor `Semantics` never makes
passive descendants actionable, and descendants below `IgnorePointer(ignoring:
true)` or `AbsorbPointer(absorbing: true)` advertise no mutation actions. When
one actionable outer row
delegates selection to exactly one blocked control, the outer target carries
that control's state; multiple delegated controls leave state unresolved
instead of guessing.

HTTP diagnostics mask credential values with `*` by default while retaining
useful structure such as authorization schemes, cookie names, query keys, and JSON
field names. A development-only entrypoint can explicitly use
`CockpitHttpNetworkObserverConfiguration(redact: false)` when raw bounded
payloads are required, or `retainCapturedBodies: true` to retain captured
bodies for world export and replay; never enable raw capture in a production
entrypoint or an evidence-producing CI run.

On native Flutter targets, the observer is installed through `dart:io`
`HttpOverrides`, so `package:http`'s `IOClient`, Dio's default
`IOHttpClientAdapter`, and direct `HttpClient` calls are captured together with
the same request/response metadata, bounded previews, byte counts, failures,
SSE progress, and WebSocket activity. Initialize `FlutterCockpit` before
creating long-lived clients; if a client must be constructed earlier, inject a
client from `CockpitHttpNetworkObserver.createHttpClient` (Dio accepts this via
`IOHttpClientAdapter(createHttpClient: ...)`). Browser `BrowserClient`/`fetch`
traffic does not pass through `dart:io`; use the browser/host network evidence
path for web targets.

`FlutterCockpitRoot` treats Flutter hot reload as a runtime-diagnostic generation
boundary. Errors and unconsumed recorded steps from the previous generation are
cleared during reassembly; errors raised by the reloaded application are captured
normally.

For Dart-authored Flutter integration tests, use
[`flutter_cockpit_test`](https://pub.dev/packages/flutter_cockpit_test). It keeps
the official `integration_test` runner while reusing Cockpit's selector-first
commands, native evidence helpers, and compact session reporting. This package
is a development dependency and does not add Cockpit to the production app.

Host-side orchestration, MCP, workspace tooling, and delivery validation live in [`cockpit`](https://pub.dev/packages/cockpit).
The runtime bundle models now preserve `targetKind`, `primaryExecutionPlane`, `planesUsed`, `surfaceKindsUsed`, `fallbackCount`, plus per-step and per-observation plane metadata so host-side tooling can explain when Flutter control stayed on-plan versus when it had to degrade to another surface.
On web, the runtime supports the Flutter Element and Flutter-view control path directly, while the method channels are registered as explicit unavailable stubs so capability checks stay truthful instead of failing through missing-plugin noise. On mobile and desktop, native method-channel recording and capture register through the package plugin entries and are used as app-window evidence fallbacks; prefer system or host evidence through `cockpit` when the goal is to prove system dialogs, notifications, host windows, or cross-app behavior.

Package page: [pub.dev/packages/flutter_cockpit](https://pub.dev/packages/flutter_cockpit)
