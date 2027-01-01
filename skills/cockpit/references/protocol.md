# Cockpit Protocol Map

This is the skill-local authority map. Do not resolve any contract through a
Cockpit source checkout.

## Contents

- [Runtime authorities](#runtime-authorities)
- [Command map](#command-map)
- [Resource model](#resource-model)
- [Execution rules](#execution-rules)
- [Output rules](#output-rules)
- [MCP and third-party clients](#mcp-and-third-party-clients)

## Runtime Authorities

| Need | Authority |
| --- | --- |
| Current CLI flags | `cockpit help <command> <subcommand>` |
| Available operation and input | `cockpit explain KIND` for the live descriptor and full request/response schema |
| Live target capability | `cockpit target inspect --target-id TARGET --profile inspect` |
| Case/suite/project syntax | [`cockpit.test.v2.schema.json`](cockpit.test.v2.schema.json) |
| Deterministic world syntax | [`cockpit.world.v1.schema.json`](cockpit.world.v1.schema.json) |
| Authorization | `daemon policy show` and `daemon status` |
| Run truth | `run events`, `run get`, canonical report, verified artifacts |

Use live descriptors for the installed version and current target.

## Command Map

| Need | Command |
| --- | --- |
| Supervisor | `daemon start|status|doctor|logs|restart|stop`, `server` |
| Dev worlds & extensions | `dev start --world`, `dev world apply|status|clear|capture`, `dev inspect-style`, `dev describe-app --namespace`, `dev routes|goto|actions|app-action` |
| Project setup & CI | `init`, `doctor`, `verify` (`--preflight`, `--github-annotations`, `--wait-device`, `--isolated`, `cockpit.report.bundle/v2` + `handoff.lon`), `report merge`, `perf compare|merge` |
| Recording | `record start|stop|status|steps|export` (`--token`, `--capture-world`, `--exclude-host`, `--include-binary`, `--include-assets`) |
| Authorization | `daemon policy show|validate|apply` |
| Roots/workspaces | `root add|list|remove`, `workspace register|list|documents|rebind|unregister` |
| Targets | `target discover|register|list|get|launch|inspect` |
| Operations | `op list|run` |
| Operation contract | `explain KIND` |
| Cases | `case validate|list|run` (`--wait-device`, `--isolated`) |
| Suites | `suite validate|list|run|report` (`--wait-device`, `--isolated`) |
| Runs | `run list|get|events|cancel` |
| Artifacts | `artifact list|read` |
| MCP | `serve-mcp` or the installed `cockpit_mcp` executable |

Run `cockpit help` when a command is absent or an option is unclear.

## Resource Model

```text
Supervisor
  root
    workspace
      document
      target
      operation
      case / suite
  run
    case attempt
      step
      artifact
    event stream
    report
```

Every workspace-owned resource carries a workspace identity. Run and artifact
lookups use explicit IDs, never implicit "latest" global state. The Supervisor
isolates workers by workspace and engine version, allowing multiple projects
and checkouts to execute without sharing state or blocking unrelated work.

Targets cover Flutter apps, installed native/mobile apps, desktop apps,
browser pages, system surfaces, devices, and host workspaces. App-like
black-box targets use their real platform app identifier. An iOS WDA endpoint
is target-scoped so concurrent devices do not overwrite each other.

## Execution Rules

- Inspect the target and operation catalog before choosing an action.
- Trust advertised `executionMode`, `defaultTimeoutMs`, and
  `maximumTimeoutMs`.
- Synchronous operations block. Job operations return a durable `runId`.
- Omit the CLI `--timeout` default. Override it only with a bounded duration
  such as `90s`, `20m`, or `2h`; Cockpit derives the operation deadline.
- Case and suite `--timeout` values are overall run budgets. Step, command,
  cleanup, launch, and operation budgets remain independent inner limits.
- Submission and mutation idempotency keys are stable per logical action.
- SSE sequence numbers are monotonic and resumable.
- Suite checkpoints retain completed nodes, attempts, and fixtures.
- Suite checkpoints preserve session affinity across worker recovery.
- Cancellation still permits eligible always-run teardown within its bounded
  grace period, then publishes terminal events and reports.

The target has a default execution plane; a case step can select `semantic`,
`native`, `visual`, or `coordinate`. A Flutter target may combine semantic and
secondary native drivers. Read the secondary driver profile from
`target inspect` output.

## Output Rules

Brief LON is the normal low-token output. Omit `--view brief` and
`--format lon` in normal commands.
LON, JSON, YAML, and JSONL all honor `--view brief|more|full`;
view changes information density, not operation accuracy. Select `full`
only for the complete object. For a complete non-binary response, use
`--view full --output <path>.lon` so stdout is only the verified path.
Request JSON only for `jq`, a JSON-only consumer, or JSON wire inspection.

`artifact read --output PATH` verifies media type, byte size, and SHA-256, writes
the bytes, and prints the path. Never place binary data, Base64, hashes, or
unneeded byte counts in terminal output.

## MCP And Third-Party Clients

CLI and MCP are clients of the same authenticated Supervisor API. MCP tools
should be selected from their live schemas exactly as CLI operations are
selected from descriptors (including 12 typed `dev_*` tools: `dev_inspect`,
`dev_inspect_style`, `dev_describe_app` with optional `namespaces`,
`dev_network_read`, `dev_errors_read`, `dev_logs_read`, `dev_world`,
`dev_routes`, `dev_goto`, `dev_actions`, `dev_diagnose`, and `dev_command`).
Start stdio MCP with (use `--profile readonly` for strict fail-closed read-only
inspection):

```bash
cockpit serve-mcp
cockpit serve-mcp --profile readonly
```

When building another client, use the installed `cockpit_protocol` package for
OpenAPI/schema/Dart contracts. The primary control sequence is:

```text
GET  /api/v2/server
GET  /api/v2/capabilities
GET  /api/v2/operations
GET  /api/v2/workspaces/{workspaceId}/operations
GET  /api/v2/operations/schema
POST /api/v2/operations
POST /api/v2/workspaces/{workspaceId}/operations
GET  /api/v2/runs/{runId}/events
```

REST owns commands and resources. Authenticated SSE owns durable/resumable run
events. WebSocket is an internal Flutter Web bridge, not a public client
command transport. Preserve resource IDs, authentication, negotiated headers,
timeouts, idempotency, SSE resume, artifact digest checks, and canonical report
semantics across every client.
