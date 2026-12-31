<div align="center">
  <a href="https://github.com/cockpit-dev/cockpit">
    <img src="../../assets/brand/cockpit-mark.svg" width="128" alt="Cockpit logo">
  </a>
  <h1>cockpit_demo</h1>
  <p><strong>Cross-platform acceptance target for Cockpit development and release validation.</strong></p>
  <p>
    <a href="https://github.com/cockpit-dev/cockpit/actions/workflows/example-e2e.yml"><img src="https://github.com/cockpit-dev/cockpit/actions/workflows/example-e2e.yml/badge.svg?branch=main" alt="CI"></a>
    <a href="https://flutter.dev"><img src="https://img.shields.io/badge/Flutter-%E2%89%A53.32.0-02569B?logo=flutter&amp;logoColor=white" alt="Flutter 3.32.0 or newer"></a>
    <a href="https://github.com/cockpit-dev/cockpit#black-box-targets"><img src="https://img.shields.io/badge/platforms-6%20validated-2E7D32" alt="Validated on Android, iOS, macOS, Linux, Windows, and web"></a>
    <a href="https://github.com/cockpit-dev/cockpit/blob/main/LICENSE"><img src="https://img.shields.io/github/license/cockpit-dev/cockpit" alt="MIT license"></a>
  </p>
</div>

`cockpit_demo` is the repository's production Flutter acceptance target. The
application package remains free of Cockpit dependencies; the sibling
`cockpit/` directory is a non-published development shell that owns the
`flutter_cockpit` bridge, Cockpit CLI, E2E documents, and acceptance runner.

The same `cockpit.test/v2` suite runs locally and in CI on Android, iOS, macOS,
Linux, web, and Windows. It validates real navigation and form behavior,
streams durable run events, downloads digest-checked evidence, and emits JSON,
JUnit, HTML, and AI-oriented reports.

## Platform Access

The development shell under `cockpit/` owns the Cockpit bridge. Its platform
configuration contains only the access required by the example:

| Platform | Declared access | Runtime consent |
| --- | --- | --- |
| Android | `INTERNET`; `flutter_cockpit` merges foreground-service and MediaProjection declarations for recording | Android screen-recording consent when recording starts |
| iOS | local-network usage text and ATS local networking for the device bridge | ReplayKit consent when native recording starts |
| macOS | sandboxed network client/server entitlements in Debug, Profile, and Release | Host Cockpit process may need Accessibility, Screen Recording, or Automation for native black-box actions |
| Linux, Windows, web | No application privacy permission is required by the shell | Platform driver availability is reported by Cockpit |

The example does not request camera, microphone, location, contacts, photos,
keychain, or secret-store access. The production app at the parent directory
intentionally remains free of the development-only Cockpit bridge.

## Bootstrap

Use Flutter 3.32.0 or newer:

```bash
flutter pub get
cd examples/cockpit_demo/cockpit
flutter pub get
```

Platform prerequisites are the normal Flutter toolchains: a booted Android
emulator, Xcode and an iOS simulator or trusted/unlocked physical iOS device,
Chrome for web, or the corresponding desktop toolchain. Physical iOS
development needs Developer Mode and a valid development signature; Cockpit
automatically manages Flutter's USB `iproxy` bridge for a wired device. The
runner discovers live devices and does not infer a device when more than one
matching target is available.

## Run The Regression Suite

Use an isolated Cockpit home so parallel projects do not share credentials,
daemon state, workers, or target ownership:

```bash
export COCKPIT_HOME="$PWD/.dart_tool/cockpit-home"
cockpit daemon policy apply --file e2e/authorization.ci.json
dart run tool/verify.dart --platform macos --stop-daemon
```

Pass `--device-id` when discovery finds multiple devices:

```bash
dart run tool/verify.dart \
  --platform ios \
  --device-id <simulator-udid> \
  --output-root /tmp/cockpit-demo-acceptance \
  --stop-daemon
```

The default output root is `.dart_tool/cockpit_acceptance`. Every invocation
creates its own directory, so concurrent runs do not overwrite each other.
Each result contains:

- `events.jsonl`: ordered Supervisor events suitable for replay and diagnosis;
- `run.json` and `report.json`: terminal run state and suite aggregate;
- `artifacts.json`: artifact metadata returned by the public API;
- `artifacts/`: streamed files verified against declared size and SHA-256;
- `summary.json`: machine-readable acceptance and cleanup result.

The process exits successfully only when the suite passes, all artifacts are
verified, the launched app is stopped, and requested daemon cleanup succeeds.

## Export a Full Flutter Performance Report

The development shell includes a real integration-test profile for a multi-step
task workflow. The test keeps normal output compact while the integration driver
can export the complete bounded `reportData`, including retained frame timings,
VM timeline events, GC counters, and cold-start milestones, to one JSON file:

```bash
mkdir -p /tmp/cockpit-demo-performance
COCKPIT_NATIVE_REPORT_PATH=/tmp/cockpit-demo-performance/report.json \
COCKPIT_NATIVE_HTML_PATH=/tmp/cockpit-demo-performance/report.html \
  flutter drive --profile --no-dds \
    --driver=integration_test/driver.dart \
    --target=integration_test/performance_profile_test.dart \
    -d macos
```

The command prints normal test progress; the complete machine report is at
`/tmp/cockpit-demo-performance/report.json`, and the standalone human-facing
viewer is at `/tmp/cockpit-demo-performance/report.html`. On web, the report
explicitly marks the VM timeline as unavailable instead of fabricating events.

## Stateless Verify (`cockpit verify`)

The development shell ships a `cockpit.config/v1` manifest at
`cockpit/cockpit.yaml` with `smoke` and `showcase` profiles (`showcase`
declares `world: showcase-full`). Run stateless verification directly without
starting `cockpitd`:

```bash
cockpit verify \
  --config cockpit/cockpit.yaml \
  --profile smoke \
  --platform macos \
  --output-dir /tmp/cockpit-demo-smoke

# Run the showcase profile (scoped to tags: [showcase] with showcase-full world)
cockpit verify \
  --config cockpit/cockpit.yaml \
  --profile showcase \
  --platform macos \
  --output-dir /tmp/cockpit-demo-showcase

# Override world for a single locale-safe case (relative to the working directory)
cockpit verify \
  --case cockpit/e2e/cases/showcase_v5_coverage.case.yaml \
  --world cockpit/worlds/showcase-full.world.yaml \
  --platform macos \
  --output-dir /tmp/cockpit-demo-showcase-case
```

For Web targets (no HTTP/WebSocket interception), run the cross-platform case:

```bash
cockpit verify \
  --case cockpit/e2e/cases/showcase_v5_web.case.yaml \
  --platform web \
  --output-dir /tmp/cockpit-demo-showcase-web
```

Add `--preflight` to compile, filter, and shard cases without launching the
app.

## Documents

- Project config: `cockpit/cockpit.yaml` (`smoke` and `showcase` profiles)
- App extension: `cockpit/lib/cockpit_demo_extension.dart` (implements all six
  Cockpit 5.0 extension points while keeping `lib/` free of `flutter_cockpit`)
- Worlds: `cockpit/worlds/`
  - `showcase-full.world.yaml` (HTTP patch/respond, WS script, L2 environment,
    and `extensions.demoDb` Drift seed)
  - `showcase-web.world.yaml` (Web-safe L2 environment and `extensions.demoDb`
    seed without HTTP/WS rules)
  - `sync-health-degraded.yaml` (503 relay health rule used by
    `world_sync_health.case.yaml`)
- Cases: `cockpit/e2e/cases/`, including the 5.0 reference cases:
  - `showcase_v5_coverage.case.yaml` (`navigate`, `assertStyle`,
    `openDeepLink`, `simulateLifecycle`, `setClipboard`, `assertWorldHits`, and
    `assertNoRuntimeErrors` with `showcase-full.world.yaml`)
  - `showcase_v5_web.case.yaml` (cross-platform/Web-safe variant using
    `showcase-web.world.yaml`)
  - `world_sync_health.case.yaml` (`world`/`clearWorld` and `assertWorldHits`
    against the relay health probe, with `clearWorld` in `finally`)
  - `custom_controls_selector2.case.yaml` (Selector 2.0 `role` and `testId`
    coverage over Command Lab custom controls)
  - `recording_lifecycle.case.yaml` (`startRecording`/`stopRecording` bounded
    lifecycle with correlated screenshot capture)
- Suite: `cockpit/e2e/suites/regression.suite.yaml`
- CI authorization: `cockpit/e2e/authorization.ci.json`
- Runner: `cockpit/tool/verify.dart`

Validate edited documents before running them:

```bash
cockpit case validate \
  --file e2e/cases/task_editor_validation.case.yaml
cockpit suite validate \
  --file e2e/suites/regression.suite.yaml
```

## CI

The repository workflow [`.github/workflows/example-e2e.yml`](../../.github/workflows/example-e2e.yml)
runs this exact acceptance entrypoint on all six supported platforms and
uploads only the acceptance output. `COCKPIT_HOME` is deliberately excluded so
Supervisor credentials are never published as CI artifacts.
