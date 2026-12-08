<div align="center">
  <a href="https://github.com/cockpit-dev/cockpit">
    <img src="https://raw.githubusercontent.com/cockpit-dev/cockpit/main/assets/brand/cockpit-mark.svg" width="128" alt="Cockpit logo">
  </a>
  <h1>cockpit_protocol</h1>
  <p><strong>Stable, platform-neutral contracts for Cockpit tests, clients, runtimes, and reports.</strong></p>
  <p>
    <a href="https://pub.dev/packages/cockpit_protocol"><img src="https://img.shields.io/pub/v/cockpit_protocol?logo=dart&amp;label=pub.dev" alt="cockpit_protocol version on pub.dev"></a>
    <a href="https://pub.dev/packages/cockpit_protocol/score"><img src="https://img.shields.io/pub/points/cockpit_protocol?logo=dart" alt="cockpit_protocol pub points"></a>
    <a href="https://pub.dev/packages/cockpit_protocol/score"><img src="https://img.shields.io/pub/likes/cockpit_protocol?logo=dart" alt="cockpit_protocol likes on pub.dev"></a>
    <a href="https://pub.dev/packages/cockpit_protocol/score"><img src="https://img.shields.io/pub/popularity/cockpit_protocol?logo=dart" alt="cockpit_protocol popularity on pub.dev"></a>
  </p>
  <p>
    <a href="https://github.com/cockpit-dev/cockpit/actions/workflows/example-e2e.yml"><img src="https://github.com/cockpit-dev/cockpit/actions/workflows/example-e2e.yml/badge.svg?branch=main" alt="CI"></a>
    <a href="https://dart.dev"><img src="https://img.shields.io/badge/Dart-%E2%89%A53.8.0-0175C2?logo=dart&amp;logoColor=white" alt="Dart 3.8.0 or newer"></a>
    <a href="https://github.com/cockpit-dev/cockpit/tree/main/packages/cockpit_protocol"><img src="https://img.shields.io/badge/contract-platform--neutral-455A64" alt="Platform-neutral protocol contract"></a>
    <a href="https://github.com/cockpit-dev/cockpit/blob/main/packages/cockpit_protocol/LICENSE"><img src="https://img.shields.io/github/license/cockpit-dev/cockpit" alt="MIT license"></a>
  </p>
</div>

Platform-neutral Dart protocol models shared by Cockpit clients, runtimes,
drivers, and host tooling.

Most users should depend on `flutter_cockpit` in Flutter apps and `cockpit` for
host tooling. Direct protocol consumers import
`package:cockpit_protocol/cockpit_protocol.dart`. This package has no Flutter SDK
dependency, so CLI, MCP, GUI, and third-party clients can share the same wire
models.

## Standalone E2E contract

`cockpit.test/v2` is the stable, platform-neutral project, suite, fixture,
matrix, and case contract. Cases own target requirements, typed
constants/inputs/secret references, local fragments, setup/main/finally
sections, bounded control flow, evidence policy, and explicit safety
declarations. Suites own dependency-aware campaigns, scoped fixtures, matrix
expansion, concurrency, retry, fail-fast, and report policy. The published JSON Schema is
[`schema/cockpit.test.v2.schema.json`](schema/cockpit.test.v2.schema.json).

The protocol separates authored templates from bound execution values:

- `CockpitTestProject`, `CockpitTestSuite`, `CockpitTestFixture`,
  `CockpitTestCase`, step/action/condition templates, locators, variables, and
  policies describe authored documents.
- `CockpitTestRunContext` provides the full
  `projectId -> workspaceId -> runId -> caseId -> attemptId` identity chain.
- `CockpitTestAttemptResult`, `CockpitTestSuiteReport`,
  `CockpitTestReportBundle`, `CockpitTestReportBundleManifest`,
  `CockpitTestError`, step occurrences, and immutable artifact manifests are
  the stable client/report contract. The canonical bundle retains authored
  definitions, detailed step metadata, and a semantic evidence index.
- Secrets are authored as provider references. Resolved values are not part of
  any protocol object, JSON representation, result, diagnostic, or report.

Parsing and host execution are provided by `package:cockpit`. Clients can use
the protocol DTOs directly for wire data, results, events, and report bundles.

`schemaVersion: cockpit.test/v2` accepts `kind: project`, `kind: suite`, and
`kind: case`. Execution remains a host responsibility: the Supervisor and
isolated workspace workers schedule cases and suites while clients consume the
same DTO, event, and artifact contracts.

Locators are declarative intersections rather than a single strategy/value
pair. Signals on one locator (`text`, `label`, `nativeId`, `testId`, `role`,
`type`, and `path`) must all match. Optional state, hierarchy, and spatial
constraints further narrow native accessibility matches; `index` resolves an
otherwise ambiguous match in UI order. `fallbacks` are attempted in order as
explicit alternatives. Coordinate and visual locators are separate modes and
cannot be mixed with semantic constraints. Unsupported constraints fail
validation.
`text` and `label` default to `matchMode: exact`; opt into `contains`,
typo-tolerant `fuzzy`, or `regex` explicitly. When several candidates match, the runtime selects only a
unique highest-quality candidate (current route, exact text, then path
specificity). A tied best score returns `ambiguousTarget` instead of guessing.

```yaml
locator:
  text: Save
  matchMode: contains
  role: button
  enabled: true
  ancestor: {label: Task editor}
  below: {text: Notes}
  fallbacks:
    - {testId: save-task}
```

Every step can override the target default with `plane: semantic|native|visual|coordinate`.
When omitted, the host derives the effective plane from the action and locator;
nested fragment, condition, retry, and loop steps inherit it. This permits one
Flutter development case to combine semantic bridge steps with a secondary
system driver for native screens, platform views, system UI, visual templates,
and coordinates while preserving the requested and actual plane in results.

The portable action contract includes clipboard-backed `copyText` and
`pasteText`, cursor-aware `eraseText`, bounded location `travel`, and
`assertScreenshot`. Visual templates and screenshot baselines are file
references, not encoded bytes. Hosts confine them to the workspace and publish
actual, baseline, and diff images as digest-addressed bundle artifacts. A
`mock` step answers HTTP from a scenario inside the target, from a
workspace-confined file or inline rules, and `clearMock` ends that. Lifecycle
work composes from suite fixtures, case `setup`/`finally`, per-step `evidence`,
and explicit recording operations; control flow remains available inside each
scope.

## Performance report contract

`cockpit.performance/v2` is the canonical JSON shape of a Cockpit performance
capture. The published schema is
[`schema/cockpit.performance.v2.schema.json`](schema/cockpit.performance.v2.schema.json).
It validates both output surfaces: one complete capture as stored under
`cockpit.performance.<name>` in `IntegrationTestWidgetsFlutterBinding.reportData`,
and the multi-capture export bundle written by
`performanceJson()`/`exportPerformanceJson()` in `flutter_cockpit_test`.

The schema keeps every retained frame, VM event, memory sample, DevTools
projection, plugin statistic, and explicit drop count. Missing metrics stay
absent instead of becoming zero, retention boundaries are explicit, and the
Dart models round-trip the same JSON they emit.

## Mock scenario contract

A mock scenario is the same document for every entry point: the `mock.apply`
operation input, a file under `cockpit/mocks/`, and the `mock` step of a case.
`CockpitMockScenario` holds a name and rules grouped by transport. `http` is
the only group, so a document that names another one is rejected instead of
installing mocks silently.

- `CockpitMockHttpRule` matches on `method`, `host`, `path`, and `query`. The
  first matching rule answers the request with `status`, `headers`, and
  `body`, after `delayMs`, for its first `times` matches, or fails the
  connection when `abort` is set.
- `CockpitMockState` is the scenario in effect inside the app with the hit
  count of every rule; `CockpitMockResult` adds whether a change was made.
- `CockpitMockMarker` on a network entry names the scenario and the rule that
  answered it, and `CockpitRemoteSessionStatus.httpMock` says whether a
  session can mock at all.

Decoding enforces unique rule ids, statuses from 200 to 599, a body only
where the status allows one, and bounded size: 64 rules, 128 KiB per body,
and 512 KiB per encoded scenario.

## Supervisor foundation contract

`cockpit.foundation/v2` is the stable client contract for the per-user
Supervisor. It defines strict DTOs for API/feature negotiation, registered
roots and workspaces, discoverable typed operations, case and suite
submission, run lifecycle and outcome, durable events, immutable artifacts,
leases, pagination, idempotency, and structured failures.

The published contracts are:

- [`schema/cockpit.foundation.v2.schema.json`](schema/cockpit.foundation.v2.schema.json)
  for JSON request, response, resource, and event shapes;
- [`openapi/cockpit.v2.openapi.json`](openapi/cockpit.v2.openapi.json) for the
  authenticated `/api/v2` HTTP and SSE surface;
- `cockpitFoundationV2SchemaJson` and `cockpitV2OpenApiJson` for compiled Dart
  clients that cannot read package data files at runtime.

Requests always reject unknown fields and enum values. Negotiated responses may
ignore additive fields or preserve declared extensible enum values only when
the corresponding feature id was negotiated. API lifecycle (`queued`,
`running`, `completed`) is distinct from product outcome and stability. A
failure keeps one primary error plus ordered cleanup/evidence warnings, so
secondary failures never replace the original cause.

The API supports indexed case runs and durable suite campaigns with matrix,
fixture, retry, dependency, concurrency, and aggregate report semantics.
Native black-box execution is selected through registered targets and remains
behind the same operation, event, and artifact contracts. Official or
third-party GUI clients consume these boundaries without linking host runtime
services in-process.
