# Changelog

## 5.0.0

- Re-exported `CockpitStyleSnapshot`, `CockpitWorld`, and
  `CockpitWorldResult` from `cockpit_protocol`.
- Added `CockpitWorldTestSurface` and the `CockpitTesterV5Parity`
  extension exposing `applyWorld`, `clearWorld`, `withWorld`,
  `assertWorldHits`, `assertNoRuntimeErrors`, `inspectStyle`,
  `assertStyle`, and `expectScreenshot` without breaking existing
  `CockpitTester` implementations.
- Updated `CockpitRunner` and `CockpitSuiteProgram` parity and
  synchronized dependency constraints to `^5.0.0`.

## 4.14.4

- Synchronized the shared tester package with the Cockpit 4.14.4 release.

## 4.14.3

- Synchronized the shared tester package with the Cockpit 4.14.3 release.

## 4.14.2

- Synchronized the shared tester package with the Cockpit 4.14.2 release.

## 4.14.1

- Synchronized the shared tester package with the Cockpit 4.14.1 release.

## 4.14.0

- Synchronized the shared tester package with the Cockpit 4.14.0 release.

## 4.13.0

- Synchronized the shared tester package with the Cockpit 4.13.0 release.

## 4.12.0

- Synchronized the shared tester package with the Cockpit 4.12.0 release.

## 4.11.1

- Synchronized the shared tester package with the Cockpit 4.11.1 release.

## 4.11.0

- Added `appAction()` to the shared `CockpitTester` contract: it invokes a
  registered app action by name with an optional arguments object and returns
  the handler's result map. Targets without registered app actions answer
  with an unsupported-capability failure, which the runner reports as a
  blocked attempt.

## 4.10.0

- Published the package for public use instead of `publish_to: none`, closing
  the external dependency graph for `cockpit` and `flutter_cockpit_test`.
- Added the shared programmatic runner used by remote, system, and Flutter
  execution surfaces with one preflight, result, and error semantics.
- Replaced string capability requirements with typed ones built from
  `CockpitCommandType` and `CockpitLocatorKind`, eliminating command, locator,
  and feature alias drift.
- Hardened suite construction: empty case lists, blank or duplicate case IDs
  are rejected and IDs are normalized deterministically.
- Made `CockpitTestRunResult` carry structured `CockpitTestError` values with
  a passed/error invariant and recursively immutable metadata; a failing
  cleanup step no longer overwrites the primary error.
- Fixed `CockpitLocaleProfile` to parse and canonicalize BCP-47 language,
  script, and region subtags (`en-US`, `zh-Hant-TW`) with immutable metadata
  and equality/hash contracts built on the canonical tag.
- Added host-side assertion helpers — `cockpitExpectEquals` (deep equality
  over numbers, strings, booleans, lists, sets, and maps),
  `cockpitExpectTrue`, `cockpitExpectNotNull`, and `cockpitExpectContains` —
  throwing `CockpitTestAssertionException` with bounded, frozen actual and
  expected details that the runner reports as `failed` attempts instead of
  internal errors.
- Extended the shared `CockpitTester` contract with `waitFor(target, absent:)`
  absence waits, `expectText(..., match:)` text match modes, and
  `collectSnapshot()` UI read-back; every surface maps them to the same
  protocol operations.
- Added `describeApp()` to the shared `CockpitTester` contract: it returns the
  app-authored state the application exposes through its app state provider,
  and targets without one block the attempt with an unsupported-capability
  error.
- Added ICU MessageFormat support to `CockpitLocalizedText` via opt-in
  `params`, powered by `intl`'s CLDR rules: placeholders, `plural` with exact
  `=N` precedence over categories, `select`, nesting, `#`, and apostrophe
  quoting; without params, values keep resolving verbatim.
- Added `CockpitArbCatalog` and `CockpitJsonCatalog` — eager, fail-loud
  catalogs over the app's own `gen_l10n` ARB files or `slang` /
  `easy_localization` JSON — plus `validateMatrix` coverage reports through
  the runtime fallback chain and VM file loaders in
  `package:cockpit_test/catalog_io.dart`.
- Aligned late capability discovery with preflight: a target that answers
  "unsupported capability" while a scenario body runs now blocks the attempt
  exactly like a declared-requirement mismatch.
- Simplified authoring: suites accept bare `scenarios:` that each become a
  case named after the scenario id, and `run()`/`runSuite()` treat the locale
  as optional, defaulting to `en-US`.
- Rewrote the README (English and Chinese), the cross-runner guide, and the
  runnable example around the simplest scenario first — no requirements,
  cross-surface text locators — with requirements demoted to an advanced
  preflight topic, and kept the example executable under a compile-and-run
  test.

## 4.9.0

- Initial cross-runner scenario contract: `CockpitTestScenario`,
  `CockpitTestCaseProgram`, and `CockpitTestSuiteProgram` author
  platform-neutral cases that run unchanged on Flutter integration tests,
  bridge-connected release apps, and native black-box targets.
- Added locale-first attempts: every case runs against a validated
  `CockpitLocaleProfile` matrix and `CockpitLocalizedText` resolves
  translations lazily so in-scenario language switches are observed by the
  next assertion.
- Added explicit attempt outcomes: `passed`, `failed`, or `blocked`. A target
  that cannot satisfy a scenario's `requiredCapabilities` is blocked with a
  `CockpitTestCapabilityException` before the body runs instead of silently
  skipping work.
