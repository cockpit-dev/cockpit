# Changelog

## 5.0.0

- **Breaking:** Replaced unpublished `dev mock` workflows with canonical
  `cockpit.world/v1` host control (`cockpit dev world apply|clear|status|capture`),
  world asset handling, and case/suite world steps.
- Added `CockpitHostCoordinator`, stateless `cockpit verify` with DAG
  sharding, `cockpit report merge`, `cockpit init`, and `cockpit doctor`.
- Added VisualMatcher v2 with 4-mode perceptual HTML visual diff reports
  and `assertStyle` / `assertWorldHits` runner support.
- Unified operation contracts, expanded MCP dev tools, optimized
  Supervisor stores, refactored runtime registry modules, and hardened
  workspace sandboxing, app session clients, system-control security,
  multi-monitor coordinates, and Web CDP handling.
- Added `cockpit serve-mcp --profile readonly` (fail-closed read-only tool
  exposure), forwarded `world` and `worldTransports` in `session.remote.status`,
  switched Windows process identity probing to native Win32 FFI, hardened shard
  `report merge` artifact/collision handling, and fixed iOS `simctl`/desktop
  `ffmpeg` recording and 16-bit PNG inspection.
- Bumped `cockpitVersion` and the Android driver `versionName` to
  `5.0.0`, and synchronized cross-package dependencies to `^5.0.0`.
- Upgraded `lon` to `^2.0.0` (LON v2 braced table wire syntax) and rebuilt the
  Android black-box driver APKs (`5.0.0`).

## 4.14.4

- Re-stamps the version surfaces 4.14.3 shipped stale: the runtime
  `cockpitVersion` constant, the flutter_cockpit podspecs, the codex and
  kiro plugin manifests, the android driver `versionName`, and the example
  shell dependency pins all report 4.14.4 consistently. The 4.14.3
  artifacts on pub.dev reported 4.14.2 from these surfaces.

## 4.14.3

- `cockpit dev start` now accepts `--flutter-command` so other CLIs can wrap
  the Flutter toolchain: repeat the option or quote a multi-word prefix
  (`fvm flutter`, `mise exec -- flutter`, `dartq flutter`) and Cockpit uses
  that argv prefix for every dev-launch step — `devices --machine`,
  `--version --machine`, `run --machine`, `attach --machine`, and macOS
  `clean` recovery. Launch stops now reap the whole descendant tree so
  wrapper processes don't orphan the real `flutter_tools`.

## 4.14.2

- Synchronized the CLI package with the Cockpit 4.14.2 release.
- The worker LSP wire parser now fails a frame when the header never
  terminates within 8 KiB or when a `Content-Length` exceeds the worker
  maximum payload, instead of buffering without bound.

## 4.14.1

- `dev fling --velocity` is honored end to end: the gesture engine appends
  a constant-velocity release tail so the reported release velocity matches
  the requested value instead of being flattened to zero by viewport
  clamping.
- While the interaction recorder is active, `dev tap` resolves the default
  `auto` activation through the gesture path so driver taps emit the real
  pointer events the capture layer records; explicit `activation` values
  still win.
- `dev inspect` rows still advertise `tap: control|label`, selectors now
  honor a per-command preference bonus so `requiredCommand`-bearing
  locators pick the editable field over a same-label sibling, and `copy`
  resolves through `requiredCommand: copyText` so the editable field wins.
- `dev status` populates `ui.routeName` via a minimal `ui.inspect` pass,
  and `changed`/`unchanged` step semantics now return an explicit
  no-mutation verdict instead of a null.

## 4.14.0

- `dev inspect` rows now advertise `tap: control|label` so AI callers can
  tell whether a row owns a real handler or is passive context, making
  same-label text-vs-control selection explicit instead of guessed.
- Selector parse failures surface as `invalidSelector` over the remote
  session (previously a generic `targetNotFound`), and `dev inspect` adds a
  `selectorHint` when a parsed selector matches nothing so the caller can
  retry with the right grammar instead of repeating the same miss.
- `dev tap --at X,Y` errors now spell out that coordinates are Flutter
  logical pixels measured from the app-view top-left, not physical screen
  pixels, so agents stop guessing units.
- Bare-text selectors now prefer tap-capable targets when a label sits
  beside its handler (for example `Text('Wallets')` inside a
  `GestureDetector`), so `dev tap 'Wallets'` hits the control instead of a
  passive label node.

## 4.13.0

- Rebuilt `dev inspect` output as an operation map: passive text rows join
  controls in visual order, offscreen rows are marked for `dev scroll`, and
  rows behind an open dialog or sheet appear as covered context with bucket
  counts.
- Gave `dev inspect` its own CLI output budget so the mounted map is no
  longer shrunk to a few rows by the generic brief-view byte limit.

## 4.12.0

- Added remote-session client methods covering the interaction recorder
  lifecycle (start, pause, resume, stop, session, steps, export) against
  the `/recorder/*` endpoints exposed by `flutter_cockpit`.
- Added `CockpitInteractionRecordingService`, the shared recorder facade
  used by the CLI, MCP, and Console surfaces.
- Added the `cockpit record` command group: `start`, `pause`, `resume`,
  `stop`, `status`, `steps`, and `export` drive a recording session on a
  live development target.
- Added seven `recorder_*` MCP tools (disabled by default) so an agent can
  drive a recording session end to end and receive the exported case YAML.
- Added `cockpit dev start --enable-interaction-recorder` to launch the
  development app with the in-app interaction recorder enabled.
- The `cockpit record` command group now proxies through supervisor worker
  operations, so recording targets any development session without dialing
  the app directly.
- Hardened the recorder engine: exclusion tiers, ancestry depth limits, and
  hook detachment are honored during capture and teardown; route capture and
  replay survive concurrent navigation; bridges that cannot serve a session
  fail with structured envelopes; exports create their parent directories.
- Locked the borrowed-scroll export semantics and the recorder surface,
  engine, and contract regressions behind tests.

## 4.11.1

- Fixed `cockpit target inspect`: when the underlying operation failed, the
  compact CLI output dropped the outcome and failure envelope and printed an
  empty object; brief and detailed views now keep the structured failure.
- Locked the failure-envelope contract for `run get` and target task receipts
  (launch, discover, register) behind regression tests.

## 4.11.0

- Added `appAction()` to `CockpitAutomationTester`: programmatic scenarios
  invoke registered app actions by name with optional arguments on remote,
  system, and in-app surfaces; unsupported targets block the attempt.
- Added the `appAction` action to the `cockpit.test/v2` declarative model
  (`action` name plus optional `arguments` object, no locator) and to the
  workflow importer, so shipped cases and suites can apply quick settings
  such as theme or locale switches without scripting UI navigation.
- Added the `cockpit dev app-action ACTION [KEY=VALUE ...]` CLI command with
  a raw JSON object form for complex arguments, plus `cockpit dev
  describe-app` for reading the app-authored state from a development
  session. Interactive command envelopes now project the command's `appState`
  and `actionResult` payloads, so both leaves print their results in brief and
  full output views.

## 4.10.0

- Added `describeApp()` to `CockpitAutomationTester`: programmatic scenarios
  read the app-authored state behind the application's app state provider on
  remote, system, and in-app surfaces, with unsupported targets blocking the
  attempt.
- Added the `describeApp` action to the `cockpit.test/v2` declarative model:
  shipped cases, suites, queued runs, and MCP `case_run`/`suite_run`
  documents read the same app state; the safety policy classifies it
  read-only and legacy command documents migrate to it.
- Made registration and daemon failures self-explaining end to end: root and
  workspace registry errors name the offending paths and ids, path and
  filesystem failures keep their code, path, and OS error instead of a
  generic 500, storage failures keep their diagnostic, malformed supervisor
  error bodies surface the HTTP status and a body excerpt, an unhealthy
  daemon names the health probe failure, failed operation receipts keep the
  daemon's failure details, and the CLI catch-all reports the unexpected
  error type and message.
- Raised the Flutter bridge shell preflight scan bound from 8,192 to 65,536
  files so large monorepo entrypoints validate without tripping
  `flutterBridgeShellScanLimit`; the scan still stops as soon as the shell is
  confirmed.
- Added opt-in remote bridge authentication with `cockpit dev start --auth
  <token>` (default off; `--no-auth` forces it off). The token is chosen by
  the operator that starts the session, never generated or derived from the
  session id, travels only through an owner-only `--dart-define-from-file`,
  and is persisted per session so automatic relaunches keep the selection.
- Confined the web bridge's query token to the `/connect` WebSocket
  handshake, matched the `Bearer` scheme case-insensitively, and answered
  unauthorized requests with structured JSON on both bridge and probe paths.
- Made an explicit `baseUri` authoritative in the session reference resolver:
  callers that already know the reachable endpoint no longer trigger Android
  port re-forwarding from session handle metadata.
- Hardened development launch cleanup into one transaction: early failures
  after credential creation release the private define file and port
  forwards, cleanup failures never mask the authoritative launch result, and
  their diagnostics flow through the redacted worker log.
- Drained oversized control-plane requests before rejecting them so
  keep-alive connections survive 413 responses.
- Rejected out-of-range pagination limits (`limit <= 0` or `> 100`) on the
  daemon's supervisor HTTP routes with a structured `invalidRequest`
  envelope, mirroring the protocol page bound so non-SDK clients cannot
  page themselves into a cursor livelock.
- Fixed the Windows file identity probe on volumes whose serial number has
  the high bit set (half of all machines statistically): the serial loaded
  as a negative Dart integer and the probe output was rejected as invalid,
  failing filesystem identity and directory authority checks.
- Memoized locator ancestor chains and discovery transforms, coalesced
  per-step registry reads, and stopped the bridge shell scan once the shell
  is confirmed, keeping bridge-driven discovery linear on large trees.
- Exposed absence waits (`waitFor` with `absent`), text match modes
  (`expectText` with `match`), and snapshot read-back (`collectSnapshot`) on
  the automation tester shared by the remote and system surfaces, matching
  the expanded `cockpit_test` contract.

## 4.9.0

- Improved Flutter localized text selectors across `Text`, `RichText`, and
  `SelectableText`, including descendant labels inside compound controls.
- Added bounded compound-locator diagnostics with per-signal counts and
  actionable selector hints instead of opaque timeout-only failures.
- Isolated iOS WebDriverAgent reachability caching by device for safe parallel
  sessions and hardened transient capability probing.

## 4.8.0

- Added fail-closed subtree exports with `dev tree --under` and `--depth`,
  preserving exact session scope and bounded structural artifacts.
- Added target-to-target drag/drop execution for reorder and drop-zone flows.

## 4.7.0

- Hardened MCP tool contracts with accurate safety annotations, strict target
  registration schemas, bounded resumable run events, and workspace run
  discovery through both tools and resources.
- Fixed workspace-root development paths, removed redundant compact success
  output, and made CLI + Skill the default AI control surface while keeping MCP
  as an explicit typed alternative.

## 4.6.1

- Refined the bundled AI workflow for layered Flutter selectors, concurrent
  gestures, and long-running JSONL performance archives.
- Hardened cross-platform release validation for iOS WebDriverAgent discovery
  and Windows performance archive paths.

## 4.6.0

- Hardened source-first Flutter locator resolution for nested Stack, Overlay,
  lazy, offstage, and structurally ambiguous targets with bounded retries.
- Serialized complete in-app commands and strengthened gesture cancellation so
  concurrent actions cannot corrupt Flutter state or leave active pointers.

## 4.5.0

- Added sequential segmented performance capture for Flutter and black-box
  journeys, including build-mode validation, session status, and automatic
  cleanup after failures, cancellation, or timeout.

## 4.4.6

- Aligns the supervisor package with the validated 4.4.6 protocol release.

## 4.4.5

- Keep iOS condition polling source-only until the bounded recovery sample has
  run, avoiding slow WDA element predicates while XCTest rebuilds a handoff
  tree.
- Use a bounded complete XML WDA source for iOS Flutter recovery waits so
  handoff snapshots retain locator attributes without the JSON snapshot stall.
- Added coverage for stale visibility flags in the complete XML recovery path.

## 4.4.4

- Recover iOS Flutter native waits when a full WDA source retains stale
  visibility flags after an app handoff, while keeping normal reads strict.
- Added regression coverage for the bounded source-level recovery path.

## 4.4.3

- Hardened Flutter+iOS native condition waits after app recovery with one
  bounded full-source fallback when the lightweight WDA snapshot is incomplete.
- Kept mixed-plane acceptance on the real native tap path without relaunching
  the app or switching its session.

## 4.4.2

- Fixed iOS simulator native capability probing by reading the foreground UI
  tree before attempting app activation, avoiding Xcode 26/WebDriverAgent
  activation hangs on a healthy launch.

## 4.4.1

- Synchronized the CLI release with corrected cross-platform package metadata
  and CocoaPods/SwiftPM validation coverage.

## 4.4.0

- Fixed iOS Simulator loopback handoff when one endpoint is reported by
  multiple listener processes; ownership now follows the authenticated worker
  and remote-session checks instead of PID cardinality.
- Added reliable iOS physical-device port forwarding and preserved explicit
  device/session selection across recovery.

## 4.3.0

- Synchronized the CLI and Supervisor package with the lossless performance
  archive flow and source-aware Flutter VM debugger facade.

## 4.2.0

- Fixed native condition waits and bounded scroll searches so reaching a
  deadline returns the actual target/idle result instead of a misleading
  system-command timeout.
- Synchronized the CLI and Supervisor package with the attributable Flutter
  performance-plugin release.

## 4.1.0

- Synchronized the Cockpit CLI, Supervisor, and protocol dependency with the
  expanded Flutter DevTools performance report release.

## 4.0.50

- Synchronized the Cockpit CLI with the current protocol and Flutter bridge
  release.

## 4.0.49

- Corrected failed and timed-out step reports to preserve each node's effective
  requested plane instead of falling back to the case default.
- Fixed iOS native locator recovery so an already foreground Flutter app is
  queried before any WDA activation, with one target activation retry only
  after the native tree has been exhausted.
- Fixed iOS native condition waits after app recovery by using the lightweight
  WDA source snapshot before slower full-tree and element-query fallbacks.
- Fixed bounded loop execution to re-check the final condition after the last
  action, preventing false failures when Flutter commits the final frame
  asynchronously.
- Synchronized CI Flutter tooling and CocoaPods project contracts with the
  current release.

## 4.0.48

- Corrected source-faithful Flutter gesture dispatch and target discovery for
  nested listeners, merged slider semantics, long press, and double-tap timing.
- Added hover and wheel coverage to the development command lab and acceptance
  journey.

## 4.0.47

- Corrected the repository-root CLI source lookup used by Cockpit command
  coverage so package tests work from both the package and workspace roots.
- Synchronized the release with the Flutter gesture runtime fix for exact
  pinch scaling inside nested scrollables and independent double-tap pointers.

## 4.0.46

- Completed the Flutter-first interaction surface with real timed gestures,
  multi-pointer input, animation settling, live UI watch, hover, and wheel
  control.
- Hardened nested-project and nested-worktree session discovery, target reuse,
  stale-target cleanup, and bounded checkout identity probing.
- Fixed shared pointer option parsing so `dev hover` and vertical-only
  `dev wheel --dy VALUE` execute without invalid or redundant flags.

## 4.0.45

- Made Flutter development start self-healing for nested projects and Git
  worktrees: refresh the entrypoint index before launch, reuse the exact target
  identity, and preserve the short session handle when the entrypoint changes.
- Reconciled orphaned duplicate and stale development target registrations so a
  repeated start no longer blocks on `developmentTargetAmbiguous`.
- Added the `dev hover` and `dev wheel` task commands, with real pointer-signal
  input, bounded wheel sequences, trackpad selection, and coordinate fallback.
- Made shared pointer argument handling safe for commands with intentionally
  smaller option sets, so `dev hover` no longer probes an unregistered button
  option and `dev wheel --dy VALUE` works without a redundant `--dx`.
- Made `session list` label its non-live persisted lifecycle as `last`, so a
  crashed or stopped handle is never mistaken for a currently reachable app.
- Bounded Git checkout identity probing and fell back to the canonical filesystem
  identity when Git is unavailable or cannot be launched.

## 4.0.44

- Prevented Android device and focus diagnostics from hanging while the input
  method service is starting.
- Routed native target inspection through the platform control plane instead of
  the Flutter bridge, avoiding invalid remote forwarding and stale target data.
- Kept artifact-producing system actions bound to their owning development
  session and returned an explicit error when no active app can own the artifact.
- Allowed native text diagnostics such as `readUiTree` to run against a target
  without a Flutter session while preserving inline stdout for locator probes.
- Added operation-specific diagnostic timeouts and synchronized the complete
  `flutter_cockpit_test` skill guidance across every distributed host mirror.

## 4.0.43

- Kept process smoke coverage fast by compiling one temporary CLI binary and
  reusing it for the authenticated CLI and MCP boundary checks.
- Corrected the Flutter integration-test host facade to use the native timeout
  default for explicit system-plane actions.
- Synchronized the CLI, Supervisor, Flutter bridge, and integration-test
  package metadata with the current release.

## 4.0.42

- Made `dev start` register the current Flutter entrypoint identity when the
  file changed, instead of reusing a stale development target that could no
  longer launch.
- Reworked the public English and Chinese package introductions around the
  real AI-first Flutter development loop, black-box coverage, compact output,
  and release evidence while retaining the complete reference workflow.
- Synchronized the CLI, Supervisor resources, package metadata, and bundled
  integrations with the Flutter target-discovery correctness fix.

## 4.0.41

- Made healthy `dev network` reads execute immediately and reconcile the
  development session only after a real operation failure. Captured HTTP
  failures remain diagnostic results instead of triggering an unnecessary
  live-session query.
- Updated bundled AI-host installation guidance and public capability
  documentation to match the current CLI, Flutter runtime, and Console.
- Corrected the bundled Skill and AI protocol to describe development handles
  as compact lowercase base-36 values instead of numeric-only values.

## 4.0.40

- Made healthy `dev inspect` and `dev tree` reads execute their Flutter UI
  operation immediately, reconciling and retrying only after a failed read.
  This removes the redundant live-session query from the normal AI development
  loop while preserving handle rebinding and stopped/crashed detection.

## 4.0.39

- Started a fresh runtime-diagnostic generation after Flutter hot reload so
  errors captured by the previous generation no longer poison current
  diagnosis or evidence.
- Made `dev scroll` reject geometrically visible targets that lose the real
  Flutter hit test, and made default `nearest` placement move an occluded
  target toward the viewport center when scrolling can avoid the overlay.
- Aligned CLI help, public documentation, the AI development protocol, and all
  distributed Skills with lazy mounting, automatic reverse search, hit-tested
  visibility, and reload-generation behavior.

## 4.0.38

- Kept explicit `--session HANDLE` reads, reconciliation, relaunch, screenshot,
  diagnostics, and network follow-ups bound to that exact handle without
  changing the Flutter project's saved active selection.
- Kept every generated recovery `next` session-scoped and aligned the public
  README, AI protocol, and distributed Skills with the implemented session and
  automatic scroll-container behavior.

## 4.0.37

- Increased the uncached Pub lookup budget used by `cockpit update --check`
  from three to thirty seconds so normal network latency does not produce a
  false timeout.
- Aligned the public README, AI development protocol, and every distributed
  Skill with the live CLI, independent Flutter development shell, Pub
  workspace setup, Console client, API surface, and recovery behavior.

## 4.0.36

- Synchronized every distributed Cockpit Skill mirror, plugin manifest,
  development shell, and Console dependency with the current release.
- Made repository version contracts derive expected values from package
  metadata so future releases cannot leave stale hardcoded checks behind.

## 4.0.35

- Made Flutter actions automatically reveal mounted and lazy offscreen targets,
  including nested scrollables, before executing the requested interaction.
- Made targeted inspection retain mounted offscreen matches, mark them as
  offscreen, and return bounded visible context on a miss without a second
  full snapshot round trip.
- Reduced routine action cost by using route-only success snapshots and cheap
  route-readiness probes while preserving full failure diagnostics.
- Prevented desktop reveal settling from manually flushing a partial Flutter
  pipeline, eliminating layout and semantics assertions under repeated control.
- Made macOS focus recovery tolerate foreground processes without an application
  bundle identifier while remaining independent of System Events permissions.
- Preserved running Flutter applications when Supervisor shutdown overlaps an
  active operation by forcing worker cancellation before graceful app detach.
- Documented ordered `&&` command chains with explicit session isolation and
  normal LON output for known development paths.

## 4.0.34

- Made the bundled AI skill source-first for first-party Flutter development:
  agents derive exact selectors and postconditions from the code they are
  changing, and reserve inspection for runtime-only uncertainty or recovery.
- Made `cockpit skill` tell agents to fetch the raw `INSTALL.md` with `curl`
  before installing or updating any host integration.

## 4.0.33

- Documented direct source-derived Flutter actions for custom controls omitted
  from compact inspection, including type-only selectors and ancestor scoping.
- Synchronized the CLI package with the Flutter 3.32 compatibility fix.

## 4.0.32

- Made query-free Flutter inspection return the mounted control surface in
  visual order, with compact live target refs, executable actions, and control
  state instead of hiding useful controls behind passive content.
- Added direct `hold`, `double`, `inc`, and `dec` Flutter development commands,
  plus exact-target dismissal, so every advertised control action has a concise
  task command.
- Made expired live target refs recover through a fresh control-surface inspect
  instead of repeatedly querying the stale ref.
- Made targeted Flutter inspection include matching mounted targets outside the
  viewport while preserving visible control context on misses, and avoided
  transition retries for intentionally empty targeted reads.
- Let explicit source-derived Flutter selectors operate unique visible custom
  controls through their known actionable owner or a real hit-tested gesture,
  while keeping plain passive text non-actionable.
- Removed redundant full UI settles between target-driven lazy-list probes while
  preserving the final mounted, visible, and post-action validation.
- Accepted valid Windows access-token size probes when the required buffer
  length is available, preventing directory ACL verification from failing when
  thread-local last-error state is cleared by the runtime.

## 4.0.31

- Rejected Flutter development entrypoints that do not load and use the
  `flutter_cockpit` bridge before starting services or discovering devices.
- Kept Flutter copy-and-paste flows deterministic and deadline-bounded when an
  iOS platform clipboard read is slow or blocked.
- Persisted bounded, redacted Flutter tool and lifecycle logs per development
  session so live monitors keep startup output across worker reconnects.

## 4.0.30

- Avoided hidden post-action snapshot reads for default brief Flutter
  development commands while preserving standard summaries for `--view more`
  and complete evidence for `--view full`.
- Reduced ordinary Flutter action latency by resolving unique mounted elements
  through their related action chain before falling back to full discovery.

## 4.0.29

- Made `dev dismiss` close standard Flutter menus and popups in addition to
  semantic dialogs, sheets, and barriers.
- Pinned source-installed updates to the latest version returned by Pub instead
  of allowing stale unversioned global metadata to select an older release.
- Used stable resolved coordinates for iOS native-tree taps, avoiding
  WebDriverAgent element clicks that can report success without delivering the
  pointer event to a Flutter application.

## 4.0.28

- Kept Dart Pub's global `cockpit` entrypoint as a text launcher while storing
  verified AOT executables and runtime resources in atomically switched runtime
  releases, so later Pub activation and Cockpit updates remain reliable.
- Migrated legacy Pub-bin AOT installs automatically, preserved rollback during
  activation failures, and launched Supervisor and worker processes from the
  selected runtime before deferred Windows executable cleanup.
- Routed `cockpit`, `cockpit_mcp`, `cockpit_worker`, and `cockpitd` through the
  same atomically selected runtime so AI hosts and direct executable users never
  keep running an older Pub snapshot after an update.

## 4.0.27

- Prevented iOS black-box idle waits from timing out on expensive accessibility
  attributes while retaining complete WebDriverAgent trees for native locators.
- Made iOS native-tree taps, repeated taps, and text focus execute the uniquely
  resolved WebDriverAgent element, and mapped visual screenshot pixels into the
  WebDriverAgent viewport before coordinate gestures.
- Kept healthy `dev diagnose --view more` output focused by omitting snapshot
  profile noise, routine next steps, empty logs, and non-failing endpoint rows.

## 4.0.26

- Added bounded newest-first lease pagination so large durable registries remain
  fast and usable from CLI, Console, REST, and MCP.
- Added recent durable run listing with resumable workspace pagination and
  preserved run reconstruction across Supervisor and worker restarts.
- Replaced macOS JXA activation with native application activation, avoiding
  unnecessary System Events Automation permission prompts.
- Stabilized screenshot and native-system capture immediately after E2E runs by
  allowing genuine device/capture contention to settle within the command budget.
- Improved Flutter label lowering, network body artifacts, compact run output,
  and recovery behavior for concurrent and interrupted development sessions.
- Allowed `suite report` to atomically export into pre-created empty
  directories while preserving any destination populated during export.

## 4.0.25

- Made explicit Flutter selectors use the same conjunctive route, ancestor,
  text-mode, and index matching as live actions, preventing unrelated mounted
  targets from appearing as inspect matches.

## 4.0.24

- Restored reliable Flutter locator and action discovery for nested controls
  while retaining direct Cupertino support.

## 4.0.23

- Added complete direct Flutter control for public Cupertino widgets without
  requiring application-authored semantics or exposing internal widget noise.
- Prevented remote inspect, scroll, and tree reads from failing with a generic
  server timeout while Flutter is paused, backgrounded, or between routes.

## 4.0.22

- Report successful Flutter selection and value mutations as `changed:true`
  without adding control state to the default compact output.

## 4.0.21

- Report successful Flutter text mutations as `changed:true` even when the
  mounted element structure is unchanged.
- Confirm successful scroll actions with compact `visible:true` output so an
  agent can continue without an extra inspection command.

## 4.0.20

- Kept Skill refresh guidance AI-ready and token-efficient: `cockpit skill`
  prints one complete installation/update prompt, release checks return the
  executable update step, and completed updates point to `cockpit skill`.
- Preserved unknown platform-app reachability instead of reporting an offline
  or unavailable device as a stopped Flutter application, and direct agents to
  target discovery rather than repeated status polling.
- Included up to four mounted actionable targets in default zero-match Flutter
  inspection output, eliminating an extra diagnostic command while keeping
  successful inspection output unchanged.

## 4.0.19

- Added `cockpit skill` to print one stable prompt and authoritative path for
  installing or refreshing the current AI host's complete Cockpit integration.
- Added `cockpit update --check` for a fast, side-effect-free Pub release check,
  and point completed runtime upgrades to the Skill refresh command.
- Returned the current route and a bounded mounted-target index when focused
  Flutter inspection finds no match, without loading or printing a broad tree.
- Relaunched stopped development handles through the requested yolo Supervisor
  before workspace capability discovery, eliminating a redundant daemon/worker
  cycle and preventing relaunch requests from appearing stuck.

## 4.0.18

- Applied exact bounded-inspection recovery to locator failures returned inside
  completed Flutter command results, matching the real hosted development path
  as well as operation-level failures.

## 4.0.17

- Directed failed Flutter locator actions to a bounded inspection of the exact
  selector so agents can copy a verified actionable target instead of loading
  broad diagnostics or guessing a nearby control.
- Clarified the bundled agent skill so passive text is never implicitly mapped
  to an adjacent action and the original mutation is retried at most once.

## 4.0.16

- Kept live Flutter applications in a reconnecting state when their control
  bridge is temporarily unavailable, instead of misreporting them as crashed
  or launching a duplicate application instance.
- Added platform process reachability checks for Android, iOS simulators,
  macOS, Linux, and Windows, while treating unavailable platform probes as
  inconclusive rather than proof that an application exited.
- Clarified compact session and status output with independent `ready`,
  `appLive`, and `bridgeLive` fields, and direct safe-recovery guidance for a
  live Android application whose bridge is blocked in the background.
- Bounded interactive screenshot resource waits and preserved structured
  `resourceBusy` failures so concurrent sessions fail quickly without crossing
  project, checkout, device, or capture ownership boundaries.
- Recognized Android ANR and application-error overlays as system-sourced
  screenshot surfaces so AI agents can diagnose blockers outside Flutter.

## 4.0.15

- Made Android development launches fail within a bounded readiness probe when
  ADB is missing, unauthorized, offline, not booted, or unresponsive instead
  of appearing stuck inside Flutter device discovery.
- Bounded Android port-forward operations so a stalled ADB connection cannot
  consume the complete development command timeout.
- Directed stopped, crashed, and unreachable development sessions back to
  `dev start` with the same handle, preserving project and target isolation
  without creating another application instance.

## 4.0.14

- Added live Linux AT-SPI D-Bus tree inspection with runtime capability
  probing, bounded traversal, native state and geometry signals, and explicit
  blocked results when the accessibility bus or target is unavailable.
- Added target-scoped Chromium CDP automation for generic browser pages,
  including bounded DOM trees, nested same-origin iframe coordinates, input,
  pointer, navigation, dialog, window, and state operations.
- Carried exact Chromium CDP endpoints through CLI, MCP, Supervisor schemas,
  target persistence, lifecycle operations, and compact target inspection
  without scanning browser ports or attaching to unrelated profiles.
- Unified native role matching across platform naming conventions and marked
  system scroll gestures explicitly so browser wheel input does not degrade
  into drag input.
- Kept Flutter Web development on the in-app Element/RenderObject bridge while
  advertising generic DOM actions only after a live CDP probe succeeds.

## 4.0.13

- Added `cockpit dev recover` for exact-session native blocker recovery with
  focus-only defaults, safe dismissal of proven Android dialogs, explicit
  keyboard handling, and fast no-op detection when the app already has focus.
- Bundled and verified Android UI Automation drivers beside AOT installations,
  including atomic updates and a version-checked hosted-package handoff path.
- Preserved Flutter apps when the Supervisor detaches, preventing daemon restarts
  from terminating or relaunching unrelated development sessions.
- Improved Android dialog handling so an absent matching dialog never sends a
  speculative global Back action.
- Made macOS recovery use permission-free foreground inspection and activation,
  report locked desktop sessions precisely, and stop claiming that failed
  recovery changed application state.
- Verified macOS activation reaches the foreground instead of treating an
  accepted activation request as completed recovery.
- Gave native, visual, and coordinate E2E condition probes enough bounded time
  for platform tree reads while preserving the fast Flutter semantic path.
- Kept native and mixed-plane acceptance retries from replaying mutations that
  already reached their expected UI state.
- Retried one transient Windows directory-authority probe and preserved
  native filesystem diagnostics instead of misclassifying failures as success.
- Made Linux and macOS home resolution use target-platform path semantics even
  when Cockpit runs on a Windows host.

## 4.0.12

- Reduced complete Flutter snapshot artifacts inside workspace workers and
  returned only bounded locator results, preventing complex UI inspection from
  exceeding the worker message limit.
- Applied the same complete multi-condition locator ranking to public
  `ui.inspect` and `surface.inspect` operations while keeping structural trees
  path-only.
- Externalized evidence UI payloads without losing diagnostic or artifact
  metadata, and cleaned temporary locator artifacts after in-process parsing.
- Kept `dev diagnose` aligned with bounded inspection by reading the compact UI
  summary plus dedicated runtime, network, and log diagnostics instead of
  treating an intentionally externalized locator snapshot as an empty screen.
- Avoided duplicate runtime and network collection in `dev diagnose`, keeping
  its Flutter UI summary focused while the dedicated readers collect details.
- Flattened the diagnostic UI summary into short decision fields instead of
  repeating route, profile, snapshot, and nested summary data.
- Added `cockpit dev open URI` for direct deep-link, universal-link, app-link,
  and URL testing through the selected development session.
- Made failed native system actions return a failed operation consistently to
  CLI, REST, and MCP clients instead of a successful receipt with an error body.

## 4.0.11

- Restored Flutter development sessions without waiting for every retained E2E
  event stream to replay, keeping cold inspect and control commands responsive
  while durable recovery continues in the background.

## 4.0.10

- Made `cockpit update` wait within its command timeout when Pub package APIs
  expose a new Cockpit release before Dart Pub's solver index can resolve it,
  avoiding a transient first-update failure immediately after publication.

## 4.0.9

- Made Flutter inspection prefer stable ancestor-scoped selectors before
  widget paths and use ancestor keys, text, tooltips, and types as exact
  intersecting signals.
- Collapsed derived text proxies when their stable logical control covers the
  same actions, avoiding fragile indexed selectors for repeated Flutter rows.

## 4.0.8

- Made the update version lookup request the identity-encoded Pub metadata
  representation so a stale compressed CDN variant cannot hide a newly
  published release.

## 4.0.7

- Made compact output preserve pre-existing omission counts when the final
  token projection removes additional values, so `more` always reports the
  complete number of hidden results.

## 4.0.6

- Made `cockpit update` pin the Pub release discovered by its uncached lookup
  and recover stale Dart Pub dependency indexes through the official package
  cache command before retrying installation.

## 4.0.5

- Added a unique Pub metadata query to `cockpit update` so a newly published
  release is discoverable without waiting for the shared CDN cache to expire.
- Compacted Flutter target output by omitting labels already represented by a
  stable selector and collapsing duplicate text candidates from the same
  logical control during free-text inspection.

## 4.0.4

- Made `dev inspect` preserve and verify explicit Flutter selectors before
  returning them for direct action reuse.
- Bypassed cached Pub metadata during `cockpit update` so newly published
  versions become discoverable immediately.
- Removed an acceptance-only full-screen semantics wrapper that distorted the
  macOS native accessibility tree and blocked native Back actions.

## 4.0.3

- Unified fuzzy target ranking between Flutter development commands and native
  black-box E2E so the same locator selects the same closest text candidate.

## 4.0.2

- Replaced legacy locator flags with one compact selector accepted directly by
  Flutter development actions.
- Made `dev inspect QUERY` push bounded search into Flutter before target
  limits, return concise reusable selectors, and report partial only when
  matching targets are actually omitted.
- Preferred stable Flutter keys over duplicated native discovery identities in
  locator advice while preserving explicit Cockpit IDs.
- Made `dev tree --view more|full` write complete structure to a verified
  artifact and print only its path.
- Expanded the distributed Cockpit skill with the canonical selector,
  unexpected-state recovery, and AI-first Flutter workflow guidance.

## 4.0.1

- Added direct execution of validated local case and suite documents through
  `case run --file` and `suite run --file`, while retaining durable indexed
  identities for shared and CI workflows.
- Reused API-compatible newer Supervisors from older clients and replaced only
  genuinely older or malformed daemon engines, preserving authorization mode.
- Added Android foreground-surface diagnostics to system screenshots so app,
  operating-system overlay, and different-app captures cannot be mistaken for
  the same Flutter state.
- Preserved screenshot surface metadata through fallback, remote automation,
  visual comparison, and concise CLI projections.
- Avoided reinstalling an already-current canonical hosted AOT executable during
  `cockpit update`, while still reconnecting the Supervisor and cleaning retired
  source payloads.

## 4.0.0

- **Breaking:** renamed `--verbosity minimal|standard|full` to
  `--view brief|more|full`.
- **Breaking:** shortened CLI projection fields and flattened development and
  session status output. Operation input fields remain available through
  `cockpit explain`.
- **Breaking:** resource identifiers now use compact lowercase IDs.
- Fixed WebSocket network projection to read the actual frame activity contract
  (`sentFrames`, `receivedFrames`, recent frames, truncation, and byte metadata).
- Made `cockpit dev inspect QUERY` recommend exact child-text locators for
  composite Flutter controls and readable Tooltip locators for icon-only
  controls.
- Preserved slash-command UI labels such as `/inspect` while continuing to
  redact real absolute paths from diagnostic output.
- Fixed `cockpit dev scroll` timeouts when a visible field and its rendered
  label both match the same query; mutation commands still require a uniquely
  resolved target.
- Prevented a proven Flutter text mutation from being reported as failed when
  only optional post-action settling exhausts the remaining command deadline.

## 3.0.14

- Fixed `cockpit dev start` recovery for stopped or crashed handles whose
  worker-owned session no longer exists. Explicit relaunch now skips the stale
  stop request, replaces the same target, and reuses the original numeric
  handle instead of failing with `opaqueReferenceNotFound` or creating another
  app instance.
- Kept non-persisted custom-launch sessions stopped when their original launch
  options are required, and now directs the caller back to `dev start` with
  those options instead of suggesting an ineffective restart.
- Added a bounded unexpected-state recovery workflow to every distributed
  Cockpit Skill: observe the current UI, choose one safe recovery, preserve
  session identity, and prove the expected postcondition before resuming.

## 3.0.13

- Added `cockpit dev tree` with minimal, standard, and full Flutter structure
  profiles. Routine output remains bounded LON; complete trees are retained as
  verified artifacts and stdout returns only their paths.
- Made `dev inspect` and action locators use mounted Flutter Element signals
  without requiring application-authored Semantics, including structural
  `--path` disambiguation when stable public signals are insufficient.
- Replaced an existing app before relaunching the same target while preserving
  every other target and session, preventing duplicate windows and commands
  from binding to stale instances.
- Removed terminal runs from the active-run registry so a completed run cannot
  block a later worker refresh, and serialized per-workspace build selection
  without affecting unrelated projects.
- Replaced dynamically compiled PowerShell/C# automation on Windows with
  in-process Win32 FFI for window discovery, activation, focused-control
  inspection, and native input. Ambiguous application-ID matches now fail
  explicitly instead of risking control of another project or checkout.
- Captured Windows system screenshots in process through Win32 GDI with Dart
  PNG encoding. The Windows regression path dropped from roughly 28 seconds to
  407 milliseconds while retaining real system-screen evidence for native
  dialogs and operating-system UI.

## 3.0.12

- Serialized every daemon lifecycle transition under one bounded cross-process
  lock. Concurrent reads no longer race an authorization change, lifecycle lock
  waits honor each command timeout, and an unflagged `daemon start` or restart
  preserves the authorization of an already running daemon instead of silently
  downgrading yolo mode. Discovery reads also treat a record that disappears
  during an expected daemon shutdown as absent without weakening canonical-file
  validation for records that still exist.
- Made the global capability document a static Supervisor catalog, reducing a
  real Console cold request from 3.89 seconds to 5 milliseconds without
  launching or reconnecting workers from unrelated workspaces. Workspace-scoped
  operation routes remain the exact live authority for a selected workspace.
- Wait for Flutter's `app.started` event when a development session reconnects
  after Supervisor replacement, preventing the first reload or restart from
  being rejected while device initialization is still incomplete.
- Select the iOS regression simulator from the newest runtime supported by the
  active Xcode installation, so WebDriverAgent and `simctl` always address the
  same compatible destination on moving GitHub runner images.

## 3.0.11

- Fixed `cockpit update` to ask Pub for the current latest hosted release
  instead of passing a lower-bound constraint that could treat the already
  active version as sufficient and skip a newer release. Installed-version
  verification, downgrade blocking, rollback, AOT optimization, and Supervisor
  reconnection remain enforced.

## 3.0.10

- Preserved a stable application temporary directory across Supervisor and
  worker replacement for desktop Flutter development, restoring DevFS reload
  and restart without relaunching the app or touching concurrent sessions.
- Applied the same isolated temporary-directory lifecycle to detached Linux,
  Windows, and environment-driven macOS automation apps, with cleanup on stop
  and launch failure and explicit rejection of conflicting user temp settings.
- Released logical leases immediately when they require no external cleanup,
  removed unnecessary session leases from safe reads, and required the device
  lease for screenshots so concurrent commands remain correctly isolated.

## 3.0.9

- Fixed development-session recovery after a Supervisor restart. Lazy Flutter
  attach now waits for `app.started`, persisted VM-service WebSocket URLs are
  normalized to Flutter's HTTP attach base, and rejected `app.restart`
  responses no longer advance generation or mark a reachable app as crashed.

## 3.0.8

- Prevented `cockpit update` from accepting a stale Pub version index that
  resolves an older hosted release. Activation now requires a version at least
  as new as the running executable, and verification blocks any downgrade before
  the hosted installation is accepted or compiled to AOT.

## 3.0.7

- Fixed `cockpit update` when the fast source installer had placed a native AOT
  executable in Dart Pub's launcher directory. The updater now hands the live
  executable to Pub through a recoverable text launcher, verifies the hosted
  package, recompiles it to AOT, atomically restores the single fast executable,
  and removes takeover files without losing sessions or Supervisor state.

## 3.0.6

- Added `cockpit update` to install and verify the latest hosted release,
  reconcile the running Supervisor in place, and remove the retired split AOT
  source-install payload without touching Dart Pub's shared package cache.
- Kept registered target handles synchronized when Flutter attach, reload, or
  suite isolation replaces the runtime application identity, including
  self-healing persisted pre-upgrade state and preserving the Supervisor log
  reference. `dev diagnose` no longer fails after an otherwise healthy
  Supervisor reconnect.
- Made routine LON output explicit across the AI Skill and public guidance;
  JSON is now reserved for `jq`, JSON-only consumers, and wire inspection.

## 3.0.5

- Reported impossible macOS viewport requests immediately as unavailable with
  the active display's exact logical content limit and recovery alternatives,
  avoiding a misleading settle timeout while preserving exact valid resizes.
- Versioned Supervisor and worker engines with the installed Cockpit package;
  the first managed command after an upgrade now drains and replaces an older
  running engine automatically while preserving authorization and durable state.
- Made the Agent Skill keep default LON output for routine work and reserve
  JSON for `jq`, JSON-only consumers, or explicit wire-format inspection.

## 3.0.4

- Fixed `cockpit dev press enter` for multiline Flutter controls that bind
  Enter through app-level shortcuts, without regressing normal IME submission
  for single-line text fields.
- Isolated suite retry resource leases by attempt and observed heartbeat
  failures from session preparation onward, preventing a transient native
  activation timeout from terminating the workspace worker on retry.

## 3.0.3

- Kept independent workspace operations available while a timed-out worker
  request finishes its bounded terminal cleanup, preventing one slow native
  probe from blocking status, capture, cleanup, or subsequent automation.

## 3.0.2

- Completed the public REST and MCP control plane with strict operation help,
  request/response schemas, resource discovery, and case/suite submission
  through the same advertised operations used by the CLI.
- Bounded remote status and snapshot retries by the caller deadline, tightened
  network body retrieval to available artifact parts, and kept absent or
  continuing bodies explicit without emitting empty files.
- Isolated macOS Accessibility traversal from the worker, detected stale or
  cyclic AX trees, and made blocked native waits terminate immediately with
  actionable permission guidance instead of consuming the full step timeout;
  resolved native controls now execute through `AXPress` before any coordinate
  fallback so a successful input result reflects a real semantic action.
- Stopped durable worker replay after the Supervisor terminalizes a run,
  preventing sequence conflicts and worker restart loops after interruption.
- Replaced Windows PowerShell file identity and ACL probing with native
  handle-based identity leases plus Win32 owner, DACL, ACE, and SID inspection,
  including every ancestor checked during root and workspace registration.
- Removed cross-platform Flutter launch stalls, preserved command deadlines,
  and kept common status, inspection, network, capture, and reload paths
  responsive through the selected numeric session.

## 3.0.1

- Scoped active numeric session handles to canonical Flutter projects and
  checkout identity, including nested-project discovery, explicit selection,
  side-effect-free listing, and unambiguous concurrent target reuse.
- Preserved running Flutter applications across daemon and worker restarts by
  detaching the machine control plane and reconnecting the same session instead
  of stopping or relaunching unrelated apps.
- Added interactive `dev start` stage progress, project-relative entrypoint
  resolution, isolated Flutter tool state, and bounded recovery for faster,
  clearer startup from global AOT installations.
- Restored dependency resolution on the declared Flutter 3.32 minimum while
  retaining the process control, image comparison, XML parsing,
  source-location, and HTTP profiling APIs used by current Flutter releases.
- Replaced macOS System Events tree reads with bounded native Accessibility
  traversal, exact app activation, and stable locator bounds before input.
- Hardened platform-aware capture, native/system actions, focused semantic
  inspection, nested scrolling, runtime input binding, and terminal SSE replay.
- Batched durable suite events and artifacts while preserving append-only
  recovery, reducing large acceptance-run persistence and exchange overhead.

## 3.0.0

- Replaced the multi-identity development workflow with `cockpit dev` and one
  checkout-scoped numeric session handle for start, status, UI control,
  network, viewport, screenshot, reload, restart, diagnosis, and stop.
- Added exact AI-first UI locators, nested scrolling with alignment and signed
  offsets, platform-aware screenshots, responsive viewport control, and
  bounded diagnostics with artifact-path-only evidence output.
- Added newest-first network indexes, request/response body artifacts,
  credential masking with opt-in raw retrieval, SSE continuation state, and
  WebSocket frame summaries.
- Made minimal LON the default output and promoted LON, JSON, and YAML to equal
  structured input/output formats; `--verbosity` selects minimal, standard, or
  full response density.
- Added operation-specific default timeouts and a consistent `--timeout` on
  every bounded executable command, with cancellable timeout errors that leave
  owned development sessions reusable.
- Added concise `op`, `session`, `case`, `suite`, `run`, and `artifact`
  command paths with schema-driven inputs and durable run/report retrieval.
- Fixed macOS stop cleanup, daemon/session reconnection, screenshot fallback,
  report artifact handling, and run report export performance.
- Removed the 2.x command aliases, duplicate generic operation entrypoints,
  long-form output flags, and legacy session identifiers instead of carrying
  divergent compatibility behavior.

## 2.2.1

- Fixed valid retirement responses being rejected after `workspace unregister`
  and `root remove`, including cleanup after a workspace worker has run.

## 2.2.0

- Added dedicated minimal, standard, and full AI-first presenters for text and
  JSON output, with compact collection tables, no repeated response envelope,
  and file-only binary delivery.
- Fixed daemon and workspace-worker startup from global activation, `dart run`,
  and external project directories by preserving the Cockpit package config.
- Added monorepo-aware Flutter entrypoint resolution, isolated producer
  artifacts, short per-worker temporary roots for socket-bound toolchains,
  non-exclusive target inspection, actionable quarantined-resource failures,
  and paginated document listing with bounded operation journals.
- Expanded the release acceptance workflow and self-contained agent skill for
  Flutter-first development, black-box and mixed-stack E2E, launch injection,
  per-operation timeouts, evidence, offline reports, and platform recovery.

## 2.1.0

- Added `suite report --output-dir` to export a complete offline report bundle
  in one command with bounded parallel downloads, manifest metadata checks,
  verified artifact bytes, cleanup on failure, and atomic directory commit.

## 2.0.1

- Added the Cockpit logo to the published package documentation.

## 2.0.0

- Added durable suite campaigns with DAG dependencies, scoped fixtures,
  matrices, bounded concurrency, retries, fail-fast policy, recovery, and
  complete offline JSON/JUnit/HTML/Markdown report bundles.
- Added semantic report directories, full suite/case definitions, detailed
  step metadata, responsive task-focused offline HTML sections, search,
  filters, deep links, evidence galleries, diagnostics, and a root SHA-256
  manifest covering every exported file.
- Added a self-contained platform environment and recovery guide to every
  supported agent skill distribution, including Android SDK/ADB, iOS
  Simulator/WebDriverAgent, host permissions, and parallel target isolation.
- Added restart-safe suite node and attempt checkpoints. Active attempts recover
  as `interrupted`, completed nodes are not replayed, and persisted fixture/row
  session bindings must resolve to the same healthy resource.
- Added strict home-scoped Supervisor authorization policy persistence and
  `daemon policy show|validate|apply`, including explicit production/unknown
  target authority and allowlisted worker environment secrets.
- Added process-scoped `daemon start|restart --yolo` authorization with
  effective-mode status, worker propagation, and report provenance.
- Enforced suite `sharedSession`, `restartApp`, and `resetAppData` isolation
  before case fixtures, preserved dependency teardown ordering, propagated
  setup failures into blocked case reports, and kept attempted teardown active
  during cancellation.
- Added registered black-box targets for Android, iOS, desktop, browser, and
  system surfaces, with native accessibility locators, system setup/cleanup
  actions, screenshots, and capability-truthful failures.
- Added per-step semantic/native/visual/coordinate routing, including a
  secondary system driver for Flutter development sessions and plane-aware
  conditions, fragments, retries, loops, capture, and recording.
- Made the sanitized `target.inspect.output.systemControl` profile the
  capability authority for that secondary driver without exposing private app
  or process identities to clients.
- Changed macOS app recovery and activation to use the native application API,
  avoiding Automation and Accessibility permission requirements for focus
  recovery while retaining those permissions for real UI-tree and input work.
- Added deterministic workspace-confined visual template matching and
  screenshot baseline assertions with portable actual/baseline/diff artifacts.
- Added native and Flutter `copyText`, `eraseText`, and `pasteText` execution,
  bounded location-route travel, and efficient repeated platform key events.
- Added Android ADB execution and iOS simulator/physical-device WDA execution,
  including per-target WDA endpoints for concurrent workspaces and iOS
  physical-device install/uninstall through `devicectl`.
- Added a durable per-user Supervisor with isolated workspace workers,
  authenticated HTTP/SSE clients, idempotent admission, cancellation, and
  canonical artifact retention.
- Added paginated run artifact metadata across HTTP, CLI, and MCP plus
  streaming, size- and SHA-256-verified downloads for large evidence files.
- Migrated host CLI and MCP protocol imports to the platform-neutral
  `cockpit_protocol` package.
- Removed the `flutter_cockpit_protocol` dependency and established the 2.0
  package baseline without a compatibility forwarding layer.
- Removed the embedded HTML DevTools dashboard and browser-only assets. The
  local observability service is headless and exposes authenticated APIs for
  independently implemented clients.
- Added the standalone `cockpit.test/v2` YAML/JSON compiler, typed input and
  secret binding, deterministic Flutter case runner, safety policy checks,
  cancellation/cleanup kernel, and immutable `cockpit.report/v2` bundles.
- Added strict offline 1.x workflow import without a runtime compatibility
  path, plus package-local YAML and JSON case examples.
- Added deadline-scoped operation leases, optional adapter-backed abort, and
  late-completion isolation for deterministic cancellation and cleanup.
- Kept compiler/importer/runner/control/policy/secret/bundle verification as
  the public V2 boundary while retaining binder, plan, lowerer, kernel, and
  recorder as internal implementation modules.
- Aggregated independent structural compiler diagnostics through the published
  schema while retaining deterministic source paths and locations.
- Expanded release acceptance to cover DAGs, matrices, fixtures, loops,
  retries, semantic and gesture command families, recording lifecycles,
  mixed Flutter/native execution, and verified offline report bundles.
- Made Android and iOS release regressions require real native locator,
  action, and assertion proof under an isolated YOLO test daemon; iOS CI now
  boots and health-checks a digest-pinned WebDriverAgent runner.

## 1.1.4

- Added standalone `cockpit/` project support across CLI, MCP, validation
  examples, and CI without changing the production app dependency graph.
- Added platform-aware screenshot and recording preference with automatic app
  fallback when the preferred system path fails and fallback is allowed.
- Fixed development supervisor startup from global and project-local
  entrypoints by preserving the tool package resolution context for detached
  processes.
- Hardened iOS simulator shell and recorded validation, including truthful
  capability probing and traceable fallback evidence.
- Updated to stable `dart_mcp` 0.5.2 for normalized workspace root URIs and
  synced the real MCP verifier with the standalone development shell.
- Synced packaged MCP contract fallback documents with the repository contracts
  for AI development, workflow, and task-run bundle traceability.

## 1.1.3

- Removed the hosted CLI/MCP package dependency on the Flutter SDK by moving shared control, evidence, recording, runtime, and bridge DTOs to the pure Dart `flutter_cockpit_protocol` package.
- Fixed pub.dev global activation and project-local `dart run cockpit:cockpit` so development supervisor startup works from both installation modes.

## 1.1.2

- Fixed development supervisor startup so the background Dart process uses the `cockpit` tool package resolution context instead of the launched Flutter app workspace.

## 1.1.1

- Fixed the public `package:cockpit/cockpit.dart` export surface so launch configuration CLI/MCP helpers and their `args` types are available to downstream packages.

## 1.1.0

- Added shared Flutter launch configuration support across CLI, MCP, YAML workflows, development sessions, remote sessions, target launch, and platform launchers, including repeatable dart defines, dart define files, process environment values, and safe extra Flutter arguments.
- Added non-blocking AI development launch flows where `launch-app` returns after readiness while a background supervisor keeps logs, reload, restart, stop, screenshot, and recording control available.
- Added production workflow execution with YAML/JSON scripts, conditions, branching, loops, retry, step descriptions, traceable step artifacts, issue evidence, and bundle-ready output roots.
- Added Devtools live observability with scoped sessions, dense timeline ordering, collapsible panels, media previews, bundle download, workflow submission, and per-run artifact linking.
- Added system-first screenshot and recording orchestration with app-level fallback when allowed, plus representative recording previews and keyframe storyboards.
- Expanded Native/System Control Plane capability discovery and platform adapters for Android, iOS simulator/device, macOS, Windows, Linux, and web, with truthful availability metadata and explicit blocked-by-environment diagnostics.
- Improved CLI output rendering with AI-readable defaults, JSON output for pipelines, file output modes, and path-only terminal responses for file writes.
- Hardened host process, recorder, web bridge, simulator, and artifact download behavior so long-running development loops remain bounded and recoverable.

## 1.0.0

- Initial public release of the host-side tooling layer for `flutter_cockpit`
- Added CLI and MCP entrypoints for session bootstrap, control execution, snapshot collection, orchestration, and validation
- Added the Native/System Control Plane: `read-system-capabilities` and `run-system-action` (CLI and MCP) with capability-truthful Android adb, iOS simctl+WebDriverAgent, desktop, and web profiles, declared parameter contracts, and payload validation
- Added scene-level system macros for real debugging blockers: `resolveBlockers`, `preparePermissions`, `recoverToApp`, `tapNotification`, `readFocusState`, and `stabilizeForScreenshot`
- Added Android SystemUI demo-mode status bar overrides (`setStatusBar`/`clearStatusBar`) for deterministic screenshot evidence
- Added desktop host-plane actions through built-in tooling: system settings entry, host appearance, host file push/pull and media copy, app recovery, focus and device reads, notifications, and macOS `tccutil` permission resets
- Added web (browser) evidence through host window adapters so screenshots and recordings work once the browser app id or process id is known
- Added native system log reads (`readSystemLogs`: logcat, unified log, journalctl, Windows event log) so startup crashes are diagnosable before the runtime observer attaches
- Added Android battery simulation (`setBattery`) and connectivity toggles (`setConnectivity`), plus iOS simulator locale switching (`setLocale`)
- Added task-run bundle writing, summary shaping, structured `logs.json` evidence, and delivery evidence handling
- Added `read-task-bundle-summary` CLI output for low-token bundle review alongside MCP `read_task_bundle_summary`
- Added AI-readable default stdout rendering with JSON/path/file output formats for shell-friendly workflows
- Added sortable task-run bundle names, screenshot names, and recording keyframe paths for chronological artifact review
- Added host-side screenshot and recording adapters with validation and keyframe extraction
- Added remote session launchers for Android emulators, iOS simulators and devices, macOS, Windows, and Linux, with best-effort app cleanup when launch readiness fails
- Added collapsible Devtools dashboard panels with persisted panel layout and global collapse/expand controls for dense timeline, evidence, launcher, and inspector reviews
- Added live Devtools run scoping, timeline ordering controls, media preview, run bundle download, and workflow submission support for long-running validation sessions
- Fixed screenshot-only task bundle summaries so stale recording failure fields no longer block delivery gates when video was not requested
- Fixed development `launch-app` so it returns after readiness while the background supervisor keeps logs, reload, restart, and stop control alive
- Fixed `run-shell` and host recorder helper commands so short CLI/MCP calls are bounded, killable, and do not inherit recording startup timeouts
- Fixed stale development `stop-app` cleanup so platform app processes are stopped even when the supervisor is already unreachable
- Fixed the real MCP surface verifier so `serve-mcp` shutdown cleanup is bounded and cannot hang the validation run
- Fixed web bridge hot reload routing so stale browser reconnects cannot replace a ready client or hijack response ids
- Fixed transient artifact download timeouts by retrying retryable remote unavailability without masking structured artifact errors
- Fixed transient iOS simulator `simctl` clipboard/status/read failures with limited safe-action retries while preserving final failure diagnostics
