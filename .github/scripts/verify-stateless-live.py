#!/usr/bin/env python3
"""Live stateless Cockpit verify, sharding, merge, init/doctor, and redaction gate."""

import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
from pathlib import Path

DEFAULT_CANARY = "cockpit-canary-do-not-leak-98765"
WEB_CASES = (
    "cockpit/e2e/cases/showcase_v5_web.case.yaml",
    "cockpit/e2e/cases/custom_controls_selector2.case.yaml",
    "cockpit/e2e/cases/settings_navigation.case.yaml",
    "cockpit/e2e/cases/command_semantic_coverage.case.yaml",
)


def _run(
    cmd: list[str],
    *,
    cwd: Path,
    env: dict[str, str],
    label: str,
    expected_code: int = 0,
) -> subprocess.CompletedProcess[str]:
    print(f"==> {label}", flush=True)
    proc = subprocess.run(
        cmd,
        cwd=str(cwd),
        env=env,
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        check=False,
    )
    if proc.returncode != expected_code:
        tail_out = proc.stdout[-4000:]
        tail_err = proc.stderr[-4000:]
        raise RuntimeError(
            f"{label} exited with {proc.returncode} (expected {expected_code}).\n"
            f"CMD: {' '.join(cmd)}\n"
            f"STDOUT:\n{tail_out}\n"
            f"STDERR:\n{tail_err}"
        )
    return proc


def _parse_junit(path: Path, allow_skipped: bool = False) -> tuple[int, int, int]:
    if not path.is_file() or path.stat().st_size == 0:
        raise RuntimeError(f"JUnit XML missing or empty: {path}")
    root = ET.parse(path).getroot()
    suites = [root] if root.tag == "testsuite" else list(root.findall("testsuite"))
    if not suites:
        raise RuntimeError(f"No <testsuite> elements in {path}")
    tests = sum(int(s.attrib.get("tests", "0")) for s in suites)
    skipped = sum(int(s.attrib.get("skipped", "0")) for s in suites)
    failures = sum(int(s.attrib.get("failures", "0")) for s in suites)
    errors = sum(int(s.attrib.get("errors", "0")) for s in suites)
    executed = tests - skipped
    if executed <= 0:
        raise RuntimeError(
            f"JUnit XML executed zero tests (tests={tests}, skipped={skipped}): {path}"
        )
    if not allow_skipped and skipped > 0:
        raise RuntimeError(
            f"JUnit XML reported unexpected skipped tests (tests={tests}, skipped={skipped}): {path}"
        )
    return tests, failures, errors


def _assert_non_empty(path: Path) -> None:
    if not path.is_file() or path.stat().st_size == 0:
        raise RuntimeError(f"Expected non-empty file: {path}")


def _collect_execution_artifacts(report_payload: dict) -> list[dict]:
    executions = report_payload.get("executions")
    if not isinstance(executions, list) or not executions:
        raise RuntimeError(
            "Merged report.json is missing a non-empty 'executions' array."
        )
    artifacts: list[dict] = []
    for execution in executions:
        if not isinstance(execution, dict):
            continue
        raw = execution.get("artifacts") or []
        if isinstance(raw, list):
            artifacts.extend(item for item in raw if isinstance(item, dict))
    return artifacts


def _verify_merged_artifacts(
    shard1_dir: Path,
    shard2_dir: Path,
    merged_dir: Path,
) -> dict:
    report_path = merged_dir / "report.json"
    _assert_non_empty(report_path)
    _assert_non_empty(merged_dir / "index.html")
    payload = json.loads(report_path.read_text(encoding="utf-8"))
    artifacts = _collect_execution_artifacts(payload)
    png_refs = [
        item["relativePath"]
        for item in artifacts
        if isinstance(item.get("relativePath"), str)
        and item["relativePath"].lower().endswith(".png")
    ]
    if not png_refs:
        raise RuntimeError("Merged report.json executions contain no .png artifacts.")

    shard1_pngs = {
        p.relative_to(shard1_dir).as_posix()
        for p in shard1_dir.rglob("*.png")
        if p.is_file() and p.stat().st_size > 0
    }
    shard2_pngs = {
        p.relative_to(shard2_dir).as_posix()
        for p in shard2_dir.rglob("*.png")
        if p.is_file() and p.stat().st_size > 0
    }
    if not shard1_pngs or not shard2_pngs:
        raise RuntimeError(
            f"Expected .png artifacts from both shards "
            f"(shard1={len(shard1_pngs)}, shard2={len(shard2_pngs)})."
        )

    referenced_from_s1 = shard1_pngs.intersection(png_refs)
    referenced_from_s2 = shard2_pngs.intersection(png_refs)
    if not referenced_from_s1 or not referenced_from_s2:
        raise RuntimeError(
            f"Merged executions must preserve .png artifacts from both shards "
            f"(from_shard1={len(referenced_from_s1)}, from_shard2={len(referenced_from_s2)})."
        )

    missing_in_merged = [
        rel
        for rel in sorted(set(png_refs))
        if not (merged_dir / rel).is_file() or (merged_dir / rel).stat().st_size == 0
    ]
    if missing_in_merged:
        raise RuntimeError(
            f"Merged directory {merged_dir} is missing physical .png artifact(s) "
            f"referenced by report.json: {missing_in_merged[:10]}"
        )
    return {
        "executionCount": len(payload["executions"]),
        "pngArtifactCount": len(set(png_refs)),
        "fromShard1": len(referenced_from_s1),
        "fromShard2": len(referenced_from_s2),
    }


def _scan_canary(root: Path, canary: str) -> None:
    needle = canary.encode("utf-8")
    for path in sorted(root.rglob("*")):
        if not path.is_file():
            continue
        if needle in path.read_bytes():
            raise RuntimeError(f"Canary secret leaked into {path}")


def _run_desktop(
    cockpit_bin: str,
    repo_root: Path,
    platform: str,
    device: str,
    output_dir: Path,
    env: dict[str, str],
) -> dict:
    demo_dir = repo_root / "examples" / "cockpit_demo"
    console_dir = repo_root / "packages" / "cockpit_console"
    tmp_world_dir = demo_dir / "cockpit" / "worlds" / "_ci_stateless_tmp"

    _run(
        [
            cockpit_bin,
            "verify",
            "--preflight",
            "--config",
            "cockpit/cockpit.yaml",
            "--profile",
            "smoke",
            "--platform",
            platform,
            "--isolated",
            "--output-dir",
            str(output_dir / "preflight"),
        ],
        cwd=demo_dir,
        env=env,
        label="Preflight smoke config",
    )

    try:
        tmp_world_dir.mkdir(parents=True, exist_ok=True)
        missing_world = tmp_world_dir / "missing.world.yaml"
        missing_world.write_text(
            "schemaVersion: cockpit.world/v1\n"
            "world: ci-missing-body-file\n"
            "http:\n"
            "  - id: missing-asset\n"
            "    path: /missing.png\n"
            "    status: 200\n"
            "    bodyFile: assets/does_not_exist.png\n",
            encoding="utf-8",
        )
        _run(
            [
                cockpit_bin,
                "verify",
                "--case",
                "cockpit/e2e/cases/settings_navigation.case.yaml",
                "--world",
                "cockpit/worlds/_ci_stateless_tmp/missing.world.yaml",
                "--preflight",
                "--platform",
                platform,
                "--isolated",
                "--output-dir",
                str(output_dir / "missing-world-preflight"),
            ],
            cwd=demo_dir,
            env=env,
            label="Negative preflight check for missing bodyFile world",
            expected_code=2,
        )
    finally:
        shutil.rmtree(tmp_world_dir, ignore_errors=True)

    shard1_dir = output_dir / "shard-1"
    shard2_dir = output_dir / "shard-2"
    merged_dir = output_dir / "merged"

    for idx, shard_dir in ((1, shard1_dir), (2, shard2_dir)):
        _run(
            [
                cockpit_bin,
                "verify",
                "--profile",
                "smoke",
                "--shard",
                f"{idx}/2",
                "--platform",
                platform,
                "--device",
                device,
                "--isolated",
                "--output-dir",
                str(shard_dir),
            ],
            cwd=demo_dir,
            env=env,
            label=f"Live stateless smoke shard {idx}/2",
        )

    _run(
        [
            cockpit_bin,
            "report",
            "merge",
            "--inputs",
            f"{shard1_dir},{shard2_dir}",
            "--out",
            str(merged_dir),
            "--github-summary",
        ],
        cwd=demo_dir,
        env=env,
        label="Merge shard-1 and shard-2 reports",
    )

    tests, failures, errors = _parse_junit(merged_dir / "junit.xml")
    if tests < 9 or failures != 0 or errors != 0:
        raise RuntimeError(
            f"Merged smoke JUnit invalid: tests={tests}, failures={failures}, errors={errors}"
        )
    merge_artifacts = _verify_merged_artifacts(shard1_dir, shard2_dir, merged_dir)

    showcase_dir = output_dir / "showcase"
    _run(
        [
            cockpit_bin,
            "verify",
            "--profile",
            "showcase",
            "--platform",
            platform,
            "--device",
            device,
            "--isolated",
            "--output-dir",
            str(showcase_dir),
        ],
        cwd=demo_dir,
        env=env,
        label="Live showcase profile verify",
    )
    for filename in ("report.json", "index.html", "summary.md"):
        _assert_non_empty(showcase_dir / filename)
    if (showcase_dir / "junit.xml").exists():
        raise RuntimeError(
            f"showcase profile must omit junit.xml per reports policy, found {showcase_dir / 'junit.xml'}"
        )

    verify_world_dir = output_dir / "verify-world"
    tmp_world_case_dir = demo_dir / "cockpit" / "e2e" / "cases" / "_ci_stateless_tmp"
    try:
        tmp_world_case_dir.mkdir(parents=True, exist_ok=True)
        world_override_case = tmp_world_case_dir / "world_override.case.yaml"
        world_override_case.write_text(
            "schemaVersion: cockpit.test/v2\n"
            "kind: case\n"
            "id: ciWorldOverrideCheck\n"
            "name: CLI world override check\n"
            "description: Verifies --world applies sync-health-degraded without an inline world step.\n"
            "tags: [acceptance, world]\n"
            "target:\n"
            "  platform: flutter\n"
            "  targetKind: flutterApp\n"
            "  plane: semantic\n"
            "defaults:\n"
            "  commandTimeoutMs: 20000\n"
            "  cleanupTimeoutMs: 15000\n"
            "  failFast: true\n"
            "steps:\n"
            "  - stepId: waitForInbox\n"
            "    action:\n"
            "      type: waitFor\n"
            "      condition: {type: route, route: /inbox}\n"
            "  - stepId: openSettings\n"
            "    action:\n"
            "      type: tap\n"
            "      locator: {testId: open-settings-action}\n"
            "  - stepId: waitForSettings\n"
            "    action:\n"
            "      type: waitFor\n"
            "      condition: {type: route, route: /settings}\n"
            "  - stepId: revealRelayCheck\n"
            "    action:\n"
            "      type: scrollUntilVisible\n"
            "      locator: {text: Run check}\n"
            "      direction: down\n"
            "      maxScrolls: 12\n"
            "      durationMs: 200\n"
            "      revealAlignment: center\n"
            "  - stepId: runRelayCheck\n"
            "    action:\n"
            "      type: tap\n"
            "      locator: {text: Run check}\n"
            "  - stepId: verifyRelayDegraded\n"
            "    timeoutMs: 10000\n"
            "    action:\n"
            "      type: assertVisible\n"
            "      locator: {text: Relay degraded}\n"
            "  - stepId: verifyMaintenanceSummary\n"
            "    action:\n"
            "      type: assertVisible\n"
            "      locator: {text: Relay is under maintenance.}\n"
            "  - stepId: verifyDegradedStatus\n"
            "    action:\n"
            "      type: assertVisible\n"
            "      locator: {text: 'HTTP 503', matchMode: contains}\n"
            "  - stepId: verifyHealthRuleHit\n"
            "    action:\n"
            "      type: assertWorldHits\n"
            "      ruleId: health\n"
            "      minHits: 1\n"
            "finally:\n"
            "  - stepId: returnToInbox\n"
            "    timeoutMs: 20000\n"
            "    action: {type: back}\n"
            "  - stepId: verifyInboxRestored\n"
            "    timeoutMs: 20000\n"
            "    action:\n"
            "      type: waitFor\n"
            "      condition: {type: route, route: /inbox}\n",
            encoding="utf-8",
        )
        _run(
            [
                cockpit_bin,
                "verify",
                "--case",
                "cockpit/e2e/cases/_ci_stateless_tmp/world_override.case.yaml",
                "--world",
                "cockpit/worlds/sync-health-degraded.yaml",
                "--platform",
                platform,
                "--device",
                device,
                "--isolated",
                "--output-dir",
                str(verify_world_dir),
            ],
            cwd=demo_dir,
            env=env,
            label="Live verify with --world CLI override",
        )
    finally:
        shutil.rmtree(tmp_world_case_dir, ignore_errors=True)
    w_tests, w_failures, w_errors = _parse_junit(verify_world_dir / "junit.xml")
    if w_tests != 1 or w_failures != 0 or w_errors != 0:
        raise RuntimeError(
            f"World override JUnit invalid: tests={w_tests}, failures={w_failures}, errors={w_errors}"
        )
    world_report_path = verify_world_dir / "report.json"
    _assert_non_empty(world_report_path)
    world_report = json.loads(world_report_path.read_text(encoding="utf-8"))
    recorded_world = (
        world_report.get("report", {}).get("environment", {}).get("world")
        if isinstance(world_report, dict)
        else None
    )
    if recorded_world != "cockpit/worlds/sync-health-degraded.yaml":
        raise RuntimeError(
            f"World override report.json did not record expected world: {recorded_world!r}"
        )

    console_preflight = output_dir / "console-preflight"
    _run(
        [
            cockpit_bin,
            "verify",
            "--preflight",
            "--suite",
            "cockpit/e2e/suites/console_regression.suite.yaml",
            "--platform",
            platform,
            "--isolated",
            "--output-dir",
            str(console_preflight),
        ],
        cwd=console_dir,
        env=env,
        label="Direct-mode cockpit_console preflight",
    )
    c_tests, c_failures, c_errors = _parse_junit(console_preflight / "junit.xml")
    if c_tests <= 0 or c_failures != 0 or c_errors != 0:
        raise RuntimeError(
            f"Console preflight JUnit invalid: tests={c_tests}, failures={c_failures}, errors={c_errors}"
        )

    with tempfile.TemporaryDirectory(prefix="cockpit-init-smoke-") as tmp:
        tmp_app = Path(tmp)
        (tmp_app / "pubspec.yaml").write_text(
            "name: cockpit_init_smoke\n"
            "version: 1.0.0\n"
            "environment:\n"
            "  sdk: ^3.8.0\n"
            "dependencies:\n"
            "  flutter:\n"
            "    sdk: flutter\n",
            encoding="utf-8",
        )
        (tmp_app / "lib").mkdir(parents=True, exist_ok=True)
        (tmp_app / "lib" / "main.dart").write_text(
            "import 'package:flutter/widgets.dart';\n"
            "void main() => runApp(const SizedBox.shrink());\n",
            encoding="utf-8",
        )
        _run(
            [cockpit_bin, "init", "--dir", str(tmp_app), "--dry-run"],
            cwd=tmp_app,
            env=env,
            label="cockpit init --dry-run",
        )
        _run(
            [cockpit_bin, "init", "--dir", str(tmp_app)],
            cwd=tmp_app,
            env=env,
            label="cockpit init",
        )
        doctor_proc = _run(
            [cockpit_bin, "doctor", "--dir", str(tmp_app), "--format", "json"],
            cwd=tmp_app,
            env=env,
            label="cockpit doctor --format json",
        )
        doctor_payload = json.loads(doctor_proc.stdout)
        if not isinstance(doctor_payload, dict):
            raise RuntimeError(f"Expected doctor JSON object, got: {doctor_payload}")
        if doctor_payload.get("healthy") is not True:
            raise RuntimeError(f"Expected healthy cockpit doctor payload: {doctor_payload}")
        summary = doctor_payload.get("summary")
        if not isinstance(summary, dict) or summary.get("errors") != 0:
            raise RuntimeError(f"Expected doctor summary with 0 errors: {doctor_payload}")
        checks = doctor_payload.get("checks")
        if not isinstance(checks, list) or not checks:
            raise RuntimeError(f"Expected non-empty doctor checks list: {doctor_payload}")
        for check in checks:
            if (
                not isinstance(check, dict)
                or not check.get("id")
                or check.get("status") not in ("ok", "warning", "error", "skipped")
            ):
                raise RuntimeError(f"Invalid doctor check entry: {check}")
            if check.get("required") is True and check.get("status") == "error":
                raise RuntimeError(f"Required doctor check failed: {check}")

    return {
        "mergedSmoke": {"tests": tests, "failures": failures, "errors": errors, **merge_artifacts},
        "worldOverride": {"tests": w_tests, "failures": w_failures, "errors": w_errors, "world": recorded_world},
        "consolePreflight": {"tests": c_tests, "failures": c_failures, "errors": c_errors},
    }


def _run_web(
    cockpit_bin: str,
    repo_root: Path,
    device: str,
    output_dir: Path,
    env: dict[str, str],
) -> dict:
    demo_dir = repo_root / "examples" / "cockpit_demo"
    web_4cases_dir = output_dir / "web-4cases"
    case_args: list[str] = []
    for rel in WEB_CASES:
        case_args.extend(["--case", rel])

    _run(
        [
            cockpit_bin,
            "verify",
            *case_args,
            "--platform",
            "web",
            "--device",
            device,
            "--isolated",
            "--output-dir",
            str(web_4cases_dir),
        ],
        cwd=demo_dir,
        env=env,
        label="Live Web 4-case stateless verify",
    )
    tests, failures, errors = _parse_junit(web_4cases_dir / "junit.xml")
    if tests != 4 or failures != 0 or errors != 0:
        raise RuntimeError(
            f"Web 4-case JUnit invalid: tests={tests}, failures={failures}, errors={errors}"
        )

    _run(
        [
            cockpit_bin,
            "verify",
            "--case",
            "cockpit/e2e/cases/showcase_v5_web.case.yaml",
            "--world",
            "cockpit/worlds/showcase-web.world.yaml",
            "--platform",
            "web",
            "--device",
            device,
            "--isolated",
            "--output-dir",
            str(output_dir / "web-world"),
        ],
        cwd=demo_dir,
        env=env,
        label="Live Web verify with --world showcase-web.world.yaml",
    )
    return {"web4Cases": {"tests": tests, "failures": failures, "errors": errors}}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cockpit-bin", required=True)
    parser.add_argument("--repo-root", type=Path, required=True)
    parser.add_argument(
        "--platform",
        required=True,
        choices=("linux", "macos", "windows", "web"),
    )
    parser.add_argument("--device", required=True)
    parser.add_argument("--output-dir", type=Path, required=True)
    args = parser.parse_args()

    output_dir = args.output_dir.resolve()
    repo_root = args.repo_root.resolve()
    home_dir = output_dir / "home"
    home_dir.mkdir(parents=True, exist_ok=True)

    env = os.environ.copy()
    env["COCKPIT_HOME"] = str(home_dir)
    canary = env.get("COCKPIT_CI_CANARY_SECRET") or DEFAULT_CANARY
    env["COCKPIT_CI_CANARY_SECRET"] = canary

    if args.platform == "web":
        summary = _run_web(args.cockpit_bin, repo_root, args.device, output_dir, env)
    else:
        summary = _run_desktop(
            args.cockpit_bin, repo_root, args.platform, args.device, output_dir, env
        )

    _scan_canary(output_dir, canary)
    print(
        json.dumps(
            {
                "status": "passed",
                "platform": args.platform,
                "device": args.device,
                "canaryRedacted": True,
                **summary,
            },
            indent=2,
        )
    )
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as exc:
        print(f"Stateless live verification failed: {exc}", file=sys.stderr)
        raise SystemExit(1)
