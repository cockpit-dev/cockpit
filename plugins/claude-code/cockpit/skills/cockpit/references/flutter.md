# Flutter Development Shell

Use this reference when adding or repairing the development-only Flutter
bridge. Once the shell exists, use the short `cockpit dev` workflow from
`SKILL.md`.

## Contents

- [Keep production untouched](#keep-production-untouched)
- [Add the dependency](#add-the-dependency)
- [Create the entrypoint](#create-the-entrypoint)
- [Start and control](#start-and-control)
- [Platform behavior](#platform-behavior)
- [Router integration](#router-integration)
- [Debugging](#debugging)

## Choose A Layout

Cockpit supports two layouts. The default is a Dart-only entrypoint inside the
real Flutter project; use a separate module only when dependency isolation is
more important than sharing the application's native host configuration.

### Direct entrypoint (recommended)

Keep Cockpit imports and wiring under `cockpit/`, but do not create another
Flutter package:

```text
pubspec.yaml
lib/
  ... production code ...
cockpit/
  main.dart
  cockpit_bootstrap.dart
```

Add the bridge to the application's development dependencies. Flutter excludes
development-only plugins from release plugin registration, while debug/profile
launches keep the same Android/iOS/macOS host, application identifiers,
entitlements, flavors, permissions, and deep-link configuration as the real app.

```yaml
# app/pubspec.yaml
dev_dependencies:
  flutter_cockpit: any
```

Run `flutter pub get` from the application root. The production `lib/` entrypoint
does not change, and `cockpit dev start` automatically selects
`cockpit/main.dart` when it exists.

`cockpit/main.dart` can stay tiny; the bootstrap imports the application's
public root widget through its normal package name:

```dart
// cockpit/main.dart
import 'package:flutter/widgets.dart';
import 'package:your_app/app.dart';
import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';

void main() {
  runApp(
    FlutterCockpitApp(
      child: YourApp(
        navigatorObservers: <NavigatorObserver>[
          FlutterCockpit.createNavigatorObserver(),
        ],
      ),
    ),
  );
}
```

### Separate development module

Create `cockpit/pubspec.yaml` only when an isolated Flutter package is
intentional. This creates a second Dart package and, when platform folders are
present, a second native application identity. It is useful for a clean
development shell, but its platform configuration must be kept in sync with the
real app.

```text
cockpit/
  pubspec.yaml
  main.dart
  cockpit_bootstrap.dart
lib/
  ... unchanged production code ...
```

The module imports the application's existing public root widget or bootstrap
through a path dependency.

## Add The Dependency (module mode)

Create `cockpit/pubspec.yaml`, replace `your_app` with the real package name,
and add the bridge only to this module:

```yaml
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

Run `flutter pub get` inside `cockpit/` for module mode. In direct mode, run it
from the application root. The globally installed `cockpit` CLI does not
belong in either package's dependencies.

If the application participates in a Pub workspace, register `cockpit/` in the
root `workspace` list, add `resolution: workspace` to this shell manifest, and
replace the path dependency with a compatible version constraint:

```yaml
resolution: workspace

dependencies:
  your_app: ^1.0.0
```

Use the application's real version constraint and run `flutter pub get` from
the workspace root. Do not declare both path and workspace forms. A direct
entrypoint does not need a workspace member for `cockpit/` because it is only
source code inside the application package.

## Create The Entrypoint

`cockpit/main.dart`:

```dart
import 'package:flutter/widgets.dart';

import 'cockpit_bootstrap.dart';

void main() {
  runApp(buildCockpitDevelopmentApp());
}
```

`cockpit/cockpit_bootstrap.dart`:

```dart
import 'package:flutter/widgets.dart';
import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';

import 'package:your_app/app.dart';

Widget buildCockpitDevelopmentApp() {
  const diagnostics = bool.fromEnvironment(
    'FLUTTER_COCKPIT_ENABLE_DEBUG_DIAGNOSTICS',
  );
  return FlutterCockpitApp(
    config: FlutterCockpitConfig.production(
      remoteSession: CockpitRemoteSessionConfiguration.resolveFromEnvironment(
        fallback: const CockpitRemoteSessionConfiguration(
          enabled: true,
          host: '127.0.0.1',
          port: 47331,
        ),
      ),
      diagnostics: CockpitDiagnosticsConfig(
        enableRebuildTracking: diagnostics,
      ),
    ),
    child: YourExistingApp(
      navigatorObservers: <NavigatorObserver>[
        FlutterCockpit.createNavigatorObserver(),
      ],
    ),
  );
}
```

For internationalized flows, switch language through the real application UI.
After the switch settles, read the application's current translation getter
again before every subsequent text-based action. Cockpit resolves each command
against the current mounted Element tree and does not cache the old translated
string or a transient `:ref`; slang, intl, easy_localization, and custom
delegates therefore need no Cockpit integration.

Replace only the application import, root widget, and observer parameter with
the application's real public API. Create one Cockpit observer per Navigator.

## Start And Control

Run from inside the Flutter project that contains the bridge shell:

```bash
cockpit target discover
cockpit dev start --device <chosenId>
```

Read the discovered `id`, `name`, `platform`, `emulator`, and `sdk` rows before
starting. If more than one row is available, ask the user for one exact id;
never let the host platform or Flutter's default target decide. Keep the same
id for the session and every integration-test command.

From a monorepo common ancestor or for a non-default entrypoint, enter the
intended project directory when possible. If you must start at the ancestor,
pass an absolute path or a path relative to the current directory:

```bash
cockpit target discover
cockpit dev start apps/mobile/cockpit/main.dart --device <deviceId>
```

Pass only real application launch choices:

```bash
cockpit dev start \
  --device <deviceId> \
  --flavor staging \
  --dart-define API_URL=https://example.test \
  --dart-define-from-file config/development.json \
  --env LOG_LEVEL=debug
```

When another CLI wraps the Flutter tool (version managers such as `fvm`,
environment launchers such as `mise exec --`, or a resident-compiler SDK
binary), replace the whole invocation prefix instead of wrapping the command
yourself:

```bash
cockpit dev start --flutter-command "fvm flutter"
cockpit dev start --flutter-command "mise exec -- flutter"
```

`--flutter-command` replaces the bare `flutter` call for every development
launch step (device discovery, version read, `run --machine`, `attach`, and
macOS cache recovery), so the entire launch uses one consistent toolchain.
Quote multi-word prefixes or repeat the option to append tokens. It counts as
a custom launch value: a session started this way cannot be recovered or
auto-relaunched without repeating the same option.

Cockpit refreshes the entrypoint index, reuses an identical development target,
removes orphaned duplicate or stale registrations, launches the process,
authenticates the bridge, and binds one short base-36 handle. Do not manually register workspace,
target, app, port, or runtime session IDs.

Use task commands after launch:

```bash
cockpit dev inspect
cockpit dev tap "Save"
cockpit dev type "Ada" --into "Name"
cockpit dev wait
cockpit dev viewport 800x600
cockpit dev screenshot
cockpit dev reload
cockpit dev diagnose
```

Target conditions are conjunctive. Keep the common command short, then add
only the condition needed to resolve ambiguity:

```bash
cockpit dev tap '#save-button'
cockpit dev tap 'Dialog >> TextButton["Save"]'
cockpit dev type "Ada" --into '@profile-name'
```

During first-party Flutter development, source is the default interaction map.
The feature and its build or callback code are normally already known. Use that code
directly; if it is not in context, use `rg` with visible text, route names, Widget
types, tooltips, or callback names, then read only the containing build method and
callback. Execute the exact structure without inspecting first:
`CompanyButton >> Text["Save"]`, or
`Toolbar >> [type="CompanyIconButton"]` for a control with no text, key, or
Semantics. Explicit action locators traverse the mounted Element tree independently
of compact inspect. Cockpit requires one visible match and uses the known action owner
or a real hit-tested `tap`, `hold`, or `double`; equal matches remain ambiguous.
Add only a source-proven ancestor or condition, never an invented key, semantic label,
or coordinate.

Use `cockpit dev inspect` before an action only for runtime facts source cannot
answer: the mounted route or overlay, runtime-generated content or ordering, lazy
mounting, or a failed or ambiguous selector. It searches mounted Flutter Element
targets without requiring Semantics labels and returns `sel` (the shortest stable
selector) and `can` (known actions). Copy `sel` exactly; do not use registration
IDs. Routine exact text already proven by source should execute directly.

With no query, `cockpit dev inspect` returns the current mounted control surface
in visual order. Its compact `:REF` selectors are live handles for the current UI;
copy one directly into the command named by `can`, then re-inspect after navigation,
overlay, filtering, reorder, keyboard, or another control-surface change. Targeted
inspection returns stable selectors suitable for durable reuse.

Interaction ownership stays explicit: merged ancestor `Semantics` never makes
passive descendants actionable, and descendants below `IgnorePointer(ignoring:
true)` or `AbsorbPointer(absorbing: true)` advertise no mutation actions. When
one actionable outer row
delegates selection to exactly one blocked control, the outer target carries
that control's state; multiple delegated controls leave state unresolved instead
of guessing. Execute only the selector whose own `can` advertises the command.

Selectors are conjunctive: `#id`, `@key`, `Type["text"]`, named filters such as
`[tip="Save"][route="/edit"]`, and ancestor chains such as
`Dialog >> TextButton["Continue"]`. Public branching scopes are retained even
without keys or Semantics, so layered UI can use selectors such as
`Stack >> Positioned >> TextButton["Buy"]`,
`Stack >> Stack >> TextButton["Buy"]`, or
`Overlay >> MenuItemButton["Delete"]`. Anchored portal content can further use
`OverlayPortal >> CompositedTransformFollower >> Text["Help"]`. `[*="text"]` and `[~="text"]` opt into
contains and fuzzy matching. `:nth(2)` is 1-based and only for stable ordered
items. For equal actionable matches, Cockpit uses a real hit test only when it
identifies exactly one visible winner (for example, a popup above the page);
otherwise it returns `ambiguousTarget` and requires a stronger scope or index.
Inactive `IndexedStack`/`Visibility` layers are excluded even when Flutter
keeps their elements mounted. The source-defined live postcondition, not
command success alone, proves the action.

Use the tree only when target inspection is insufficient:

```bash
cockpit dev tree
cockpit dev tree --view more
cockpit dev tree --view full
```

The default returns a compact actionable selector index. `more` writes the mounted
public Widget structure to a verified artifact path. `full` writes every mounted
Element, including offstage/private nodes. Structural tree stdout contains only the
path.
Semantics is supplementary; direct Widget text remains discoverable even below
`ExcludeSemantics`.

The bridge exposes Element/RenderObject targets, optional Semantics, route and focus state, framework
and isolate errors, app logs, HTTP activity, rebuild signals, screenshots,
recording, idle state, deterministic `CockpitWorld` (`cockpit.world/v1`)
transports (`worldRestart` with cold-start bootstrap gating, isolated
per-launch storage, and `FlutterCockpit.markEnvironmentBound(locale: true,
themeMode: true)` for collaborative L2 shell bindings), unified
`CockpitAppExtension` hooks (state contributors with repeatable `--namespace`
filtering, control actions, widget/navigation adapters, idle contributors,
interceptors), single-pass `CockpitStyleInspector` snapshots, and typed
command results.
Cockpit reads these through the same handle. On web and Wasm targets, the
pure-Dart entrypoint avoids `dart:io`; `dart:io` HTTP and world transports
stay isolated behind conditional exports and the Flutter entrypoint.

On native Flutter targets, HTTP activity is collected at the `dart:io`
`HttpOverrides` boundary. This covers `package:http` `IOClient`, Dio's native
`IOHttpClientAdapter`, and direct `HttpClient` calls without app code changes;
initialize the bridge before constructing long-lived clients. If a client must
be created earlier, inject `CockpitHttpNetworkObserver.createHttpClient` (or
Dio's `IOHttpClientAdapter(createHttpClient: ...)`). Set
`CockpitHttpNetworkObserverConfiguration(retainCapturedBodies: true)` in the
development entrypoint when world capture or replay needs retained bounded
bodies. Browser `fetch` and `BrowserClient` traffic use the browser/host
evidence path instead.

## Platform Behavior

- macOS, Windows, and Linux resize the owning Flutter window content area and
  wait for settled Flutter metrics.
- Web reports the managed browser viewport alternative.
- Android and iOS report `fixedMobileViewport` with advertised device and
  orientation options.
- Android/iOS `--env` configures the Flutter build process. Use Dart defines or
  an application-owned configuration channel for mobile runtime values.
- Screenshots use ADB/simctl/WDA first on Android/iOS so system dialogs are
  visible, with Flutter view fallback. Desktop and web use Flutter view first.
- System dialogs, permissions, platform views, and native shell screens use an
  advertised native driver or system action; return to Flutter state for the
  postcondition.

## Router Integration

If the shell creates the Navigator, supply the observer as above. If the
existing application owns `MaterialApp`, `GoRouter`, or another Router and does
not accept observers, bind route state from the development-only adapter:

```dart
FlutterCockpit.bindRouteInformationProvider(router.routeInformationProvider);
```

When no public provider exists, update route state from a development-only
listener:

```dart
FlutterCockpit.setCurrentRouteName(currentRouteName);
```

Do not create a second production navigation model for automation.

## Debugging

Use the smallest read that answers the next question:

```bash
cockpit dev status
cockpit dev inspect "Expected text"
cockpit dev diagnose --view more
```

Use `cockpit explain <operation>` only when a task command is
missing. Exact live schemas are authoritative. A generic schema is not a basis
for guessing fields.

When the bridge or port changes, keep using the same handle; Cockpit proves
process and checkout ownership before reconnecting. Unexpected process exits
may relaunch once only when no custom launch values were used; otherwise rerun
`cockpit dev start --session HANDLE` with the original options. Reads do not
launch a stopped app. Finish visible verification with a current screenshot and
zero new disqualifying runtime errors.
