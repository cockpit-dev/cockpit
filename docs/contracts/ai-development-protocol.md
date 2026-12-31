# Cockpit AI Development Protocol

Use the authenticated Supervisor for both rapid development and release E2E.
Do not call host application services directly. For Flutter source development,
use a project-scoped short base-36 handle guarded by checkout identity and let
Cockpit manage the project resources.

## Flutter Bootstrap

```bash
cockpit target discover
# choose one exact id from the targets list
cockpit dev start --device <deviceId>
```

Run from inside the intended Flutter project. Read the discovered `id`, `name`,
`platform`, `emulator`, and `sdk` rows; if more than one compatible row exists,
ask the user for one exact id and never choose the host or Flutter default.
Cockpit resolves the nearest Flutter
package and Git worktree automatically, including nested projects. From a monorepo
common ancestor, pass the entrypoint explicitly. Specify only real launch choices
when discovery cannot choose uniquely:

```bash
cockpit dev start apps/mobile/cockpit/main.dart --platform macos
cockpit dev start --device emulator-5554 --flavor staging
cockpit dev start --dart-define API_URL=https://example.test --env LOG_LEVEL=debug
```

The bridge belongs in a development-only entrypoint; production Flutter code
must not import `flutter_cockpit`. Cockpit discovers/registers the workspace,
entrypoint, target, app, process, port, and runtime session. It
returns a short handle such as `1`; later commands infer the active handle for
the canonical Flutter project. A monorepo may have independent active handles
for multiple Flutter projects, and one project may keep several platform/target
handles. `dev use HANDLE` changes that project's active handle; explicit
`--session HANDLE` selects one command without changing it. A common ancestor
with multiple active projects fails as ambiguous instead of guessing. A
session-bound recovery `next` keeps the exact handle; execute it as returned.

`--env`, `--dart-define`, and custom Flutter arguments are never persisted or
printed. Cockpit does not access a keychain or secret store. A session launched
with custom values remains fully usable while running, but an unexpected exit
requires `cockpit dev start` with those values again. Each start refreshes the
entrypoint index, reuses an identical development target, and removes orphaned
duplicate or stale registrations without changing the short handle.

## Fast Development Loop

1. Read `cockpit dev status` or the smallest `inspect` query.
2. Edit one coherent change and run focused static analysis.
3. Run `cockpit dev reload`.
4. Perform the exact UI action and wait for its terminal state.
5. Inspect current UI/errors; capture a screenshot only for a visible claim.

```bash
cockpit dev status
cockpit dev tap "Documents"
cockpit dev wait
cockpit dev world apply --file cockpit/worlds/offline.yaml
cockpit dev inspect-style '[key="title"]'
cockpit dev routes
cockpit dev goto /tasks/42
cockpit dev actions
cockpit dev viewport 800x600
cockpit dev screenshot
cockpit dev diagnose
```

Use `cockpit dev world apply|status|clear|capture` for `cockpit.world/v1`
deterministic worlds (L1 HTTP/SSE/WebSocket, L2 environment, L3 platform
channels, L4 fixtures, and open `extensions`). Pass `--transient` to keep a
change to the running launch instead of persisting across hot restarts. Use
`cockpit dev inspect-style` for live style snapshots, and `cockpit dev
routes|goto|actions|app-action` to drive registered `CockpitAppExtension`
adapters. For stateless CI verification without a running daemon, use
`cockpit init`, `cockpit doctor`, `cockpit verify` (with DAG `--shard`,
`--wait-device`, `--isolated`), `cockpit report merge`, and
`cockpit perf compare|merge`. When MCP is active, prefer typed `dev_*` tools
(`dev_inspect`, `dev_inspect_style`, `dev_describe_app`, `dev_network_read`,
`dev_errors_read`, `dev_logs_read`, `dev_world`, `dev_routes`, `dev_goto`,
`dev_actions`, `dev_diagnose`, `dev_command`).

Use exact text by default. An ambiguous locator fails and returns bounded
candidates. `dev wait` is UI-only by default; add `--network` only when the
assertion requires completed network activity.

Interaction ownership stays explicit: merged ancestor `Semantics` never makes
passive descendants actionable, and descendants below `IgnorePointer(ignoring:
true)` or `AbsorbPointer(absorbing: true)` advertise no mutation actions. When
one actionable outer row
delegates selection to exactly one blocked control, the outer target carries
that control's state; multiple delegated controls leave state unresolved instead
of guessing. Execute only the selector whose own advertised capabilities include
the requested action.

Hot reload starts a new runtime-diagnostic generation: errors captured before
the reload no longer fail current diagnosis or evidence, while errors raised
after it remain visible and disqualifying. `dev scroll TARGET` mounts lazy
targets, discovers nested scroll containers, treats `--direction` as the initial
search direction, reverses after reaching that boundary, and verifies both
viewport visibility and the real hit test before succeeding.

Keep using the same handle after a process, port, bridge, app, or runtime session
changes. Reconciliation proves the same checkout, Flutter project, workspace, target, owned
process, and authenticated bridge. Read commands never relaunch an exited app;
an ordinary mutation may relaunch one owned unexpected crash once. An
intentionally stopped session requires `dev start`. When custom launch values
must be restored after an exit, pass them to `dev start` again instead of
relying on mutation recovery.

Each Flutter project owns its active selection. Checkout and Git worktree identity
independently protect worker state, process/port ownership, network state, mutation
sequence, and artifact paths. Shared repository metadata or package names never make
another project or checkout handle implicit.

Normal output is bounded canonical LON at `--view brief`. Preserve
`brief|more|full`, LON/JSON/YAML/JSONL, and `path|none`. Artifact and
file output contains only the verified absolute path; never image/file bytes,
Base64, data URIs, hashes, byte counts, or file contents.
`more:N` is an omission count. Copy generated IDs exactly. Copy operation
request names from `cockpit explain KIND` under `input.fields`.

Use the advanced protocol only when no task command covers a live capability:

```bash
cockpit explain viewport.set
cockpit op run viewport.set --input '{width:800 height:600}'
```

`explain` resolves the authenticated live request/response schema. Do not guess
fields when schema precision is `generic`.

Operation descriptors remain timeout and execution authority for generic and E2E
operations. Read `executionMode`, timeout bounds, idempotency, scope, and safety
effects before acting. Synchronous operations block to a terminal result; job
operations return a durable `runId`.

If advanced or E2E work leaves a quarantined resource, read it with the advertised
Supervisor `lease.list` operation. Use `lease.recover` only after policy
explicitly authorizes the operation and its `reset` effect, and send the exact
lease, workspace, resource kind/id, and holder identities. Set
`forceRelease: true` only to acknowledge unverified logical-resource cleanup;
forwarded ports always require verified cleanup.

## Case And Suite Runs

Author LON, JSON, or YAML with `schemaVersion: cockpit.test/v2`. Validate before
indexing or running:

```bash
cockpit case validate --file case.yaml
cockpit suite validate --file suite.yaml
cockpit case run --file case.yaml --idempotency-key <uniqueKey>
cockpit suite run --file suite.yaml --idempotency-key <uniqueKey>
cockpit case list
cockpit suite list
cockpit case run --case-id <caseId> --idempotency-key <uniqueKey>
cockpit suite run --suite-id <suiteId> --idempotency-key <uniqueKey>
```

Use `--file` for a validated local document under active development. Use the
indexed ID form for a durable shared or CI document; do not combine both forms.

Observe and collect the terminal result:

```bash
cockpit run events --run-id <runId> --after-sequence 0 \
  --format jsonl
cockpit run get --run-id <runId>
cockpit suite report --run-id <runId>
cockpit artifact list --run-id <runId>
cockpit artifact read \
  --run-id <runId> --artifact-id <artifactId> \
  --output /absolute/path/to/artifact
```

Terminal output defaults to brief canonical LON for agent loops. Omit default
output options. Request `--format json` only with `jq`, a JSON-only consumer, or
JSON wire inspection. Otherwise use `--view full --output <file>.lon` to
write the complete response and receive only its verified path. View
changes information density, not operation accuracy.
`artifact read` always writes verified bytes to a file and never emits Base64.
Use `artifact list` as the authority for artifact identity and metadata.

Use a suite for dependency ordering, matrix coverage, fixtures, retries,
parallel rows, durable resume, and regression reports. Use a case for a focused
development proof.

Select `plane` only when the step must override the case default. Otherwise let
the runtime route screenshot assertions to visual control, system and `travel`
actions to native control, and visual/coordinate/native-only locators to their
faithful driver. A Flutter bridge target can switch between its semantic and
secondary system drivers per step; inspect the reported capabilities before
using `copyText`, `eraseText`, `pasteText`, `travel`, visual locators, or
`assertScreenshot`.
Read secondary native capabilities from the `system` profile returned by
`cockpit target inspect`.

Visual templates and screenshot baselines must resolve inside the registered
workspace. Screenshot assertions produce actual, baseline, and diff files in
the report bundle backed by an interactive 4-mode HTML diff viewer
(side-by-side, curtain slider, onion-skin overlay, and diff heatmap). Express
before/after behavior with suite fixtures, case `setup`/`finally`, `world`/
`clearWorld` steps, `assertWorldHits`, `assertStyle`, `assertNoRuntimeErrors`,
step `evidence`, and explicit `startRecording`/`stopRecording` boundaries.
Recorder 2.0 exports both a case YAML and a redacted `cockpit.world/v1` file
with `cockpit record export --capture-world --generate-assertions --verify`.

For a suite, download the complete report artifact set into one directory and
preserve its relative paths. Read `summary.md` for a bounded terminal handoff,
`report.json` for complete structured facts, and `index.html` only when a human
view is useful. Verify every declared size and SHA-256 in `manifest.json`
before reading evidence. Do not print binary content or expand it as Base64.

## Acceptance Rule

Command success is not product proof. Compare baseline and terminal state,
read runtime errors, and use the canonical run report. A required missing
capability or artifact is a blocked/failed result, not a pass.
