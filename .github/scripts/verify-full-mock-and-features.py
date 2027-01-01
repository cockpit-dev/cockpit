#!/usr/bin/env python3
"""Live Cockpit full mock matrix, dev CLI, MCP stdio, lease, and Record 2.0 gate."""

import argparse
import hashlib
import json
import os
import re
import shutil
import struct
import subprocess
import sys
import time
import zlib
from pathlib import Path

EXPECTED_MCP_DEV_TOOLS = (
    "dev_inspect",
    "dev_inspect_style",
    "dev_describe_app",
    "dev_network_read",
    "dev_errors_read",
    "dev_logs_read",
    "dev_routes",
    "dev_goto",
    "dev_actions",
    "dev_command",
    "dev_world",
    "dev_diagnose",
)

LIVE_MCP_READ_TOOLS = (
    ("dev_describe_app", {}),
    ("dev_routes", {}),
    ("dev_actions", {}),
    ("dev_inspect", {}),
    ("dev_inspect_style", {}),
    ("dev_world", {"action": "status"}),
    ("dev_logs_read", {}),
    ("dev_network_read", {}),
    ("dev_errors_read", {}),
    ("dev_diagnose", {}),
)


def _png_chunk(tag: bytes, data: bytes) -> bytes:
    crc = zlib.crc32(tag + data) & 0xFFFFFFFF
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", crc)


def write_solid_png(path: Path, width: int, height: int, r: int, g: int, b: int) -> None:
    """Write a valid 8-bit RGB PNG using only Python stdlib."""
    path.parent.mkdir(parents=True, exist_ok=True)
    row = b"\x00" + bytes((r, g, b)) * width
    raw = row * height
    ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    png = (
        b"\x89PNG\r\n\x1a\n"
        + _png_chunk(b"IHDR", ihdr)
        + _png_chunk(b"IDAT", zlib.compress(raw))
        + _png_chunk(b"IEND", b"")
    )
    path.write_bytes(png)


def _paeth(a: int, b: int, c: int) -> int:
    p = a + b - c
    pa = abs(p - a)
    pb = abs(p - b)
    pc = abs(p - c)
    if pa <= pb and pa <= pc:
        return a
    if pb <= pc:
        return b
    return c


def read_png_rgb(path: Path) -> tuple[int, int, int, bytes]:
    """Decode an 8- or 16-bit non-interlaced RGB/RGBA PNG (filter types 0..4).

    Returns `(width, height, channels, pixels)` normalized to 8-bit samples.
    """
    data = path.read_bytes()
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError(f"Not a valid PNG signature: {path}")
    pos = 8
    width = height = bit_depth = color_type = interlace = 0
    idat_parts: list[bytes] = []
    while pos + 8 <= len(data):
        length = struct.unpack(">I", data[pos : pos + 4])[0]
        tag = data[pos + 4 : pos + 8]
        chunk = data[pos + 8 : pos + 8 + length]
        pos += 12 + length
        if tag == b"IHDR":
            width, height, bit_depth, color_type, _, _, interlace = struct.unpack(
                ">IIBBBBB", chunk
            )
        elif tag == b"IDAT":
            idat_parts.append(chunk)
        elif tag == b"IEND":
            break
    if bit_depth not in (8, 16) or color_type not in (2, 6) or interlace != 0:
        raise ValueError(
            f"Unsupported PNG format in {path}: bit_depth={bit_depth}, "
            f"color_type={color_type}, interlace={interlace}"
        )
    channels = 3 if color_type == 2 else 4
    sample_bytes = bit_depth // 8
    bpp = channels * sample_bytes
    stride = width * bpp
    raw = zlib.decompress(b"".join(idat_parts))
    expected = (stride + 1) * height
    if len(raw) != expected:
        raise ValueError(f"Unexpected PNG raw size {len(raw)} != {expected} in {path}")

    out = bytearray(stride * height)
    prev = bytearray(stride)
    for y in range(height):
        src_start = y * (stride + 1)
        ftype = raw[src_start]
        src = raw[src_start + 1 : src_start + 1 + stride]
        dst = bytearray(stride)
        if ftype == 0:
            dst[:] = src
        elif ftype == 1:
            for x in range(stride):
                left = dst[x - bpp] if x >= bpp else 0
                dst[x] = (src[x] + left) & 0xFF
        elif ftype == 2:
            for x in range(stride):
                dst[x] = (src[x] + prev[x]) & 0xFF
        elif ftype == 3:
            for x in range(stride):
                left = dst[x - bpp] if x >= bpp else 0
                dst[x] = (src[x] + ((left + prev[x]) >> 1)) & 0xFF
        elif ftype == 4:
            for x in range(stride):
                left = dst[x - bpp] if x >= bpp else 0
                up = prev[x]
                up_left = prev[x - bpp] if x >= bpp else 0
                dst[x] = (src[x] + _paeth(left, up, up_left)) & 0xFF
        else:
            raise ValueError(f"Unsupported PNG filter type {ftype} in {path}")
        out[y * stride : (y + 1) * stride] = dst
        prev = dst
    # 16-bit PNG samples are big-endian; take the high byte to normalize to 8-bit.
    pixels = bytes(out[::sample_bytes]) if sample_bytes > 1 else bytes(out)
    return width, height, channels, pixels


def count_magenta_pixels(path: Path) -> int:
    width, height, channels, pixels = read_png_rgb(path)
    total = 0
    for i in range(0, width * height * channels, channels):
        if pixels[i] > 180 and pixels[i + 1] < 80 and pixels[i + 2] > 180:
            total += 1
    return total


def _run(
    cmd: list[str],
    *,
    cwd: Path,
    env: dict[str, str],
    label: str,
    expected_code: int | None = 0,
    timeout: int = 300,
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
        timeout=timeout,
        check=False,
    )
    if expected_code is not None and proc.returncode != expected_code:
        raise RuntimeError(
            f"{label} exited with {proc.returncode} (expected {expected_code}).\n"
            f"CMD: {' '.join(cmd)}\n"
            f"STDOUT:\n{proc.stdout[-4000:]}\n"
            f"STDERR:\n{proc.stderr[-4000:]}"
        )
    return proc


def _run_json(
    cockpit_bin: str,
    args: list[str],
    *,
    cwd: Path,
    env: dict[str, str],
    label: str,
    expected_code: int = 0,
) -> dict:
    proc = _run(
        [cockpit_bin, *args, "--format", "json", "--view", "full"],
        cwd=cwd,
        env=env,
        label=label,
        expected_code=expected_code,
    )
    return json.loads(proc.stdout)


def _world_state(payload: dict) -> dict:
    state = payload.get("state")
    return state if isinstance(state, dict) else {}


def _gate_a_mock_and_dev_cli(
    cockpit_bin: str,
    demo_dir: Path,
    platform: str,
    device: str,
    output_dir: Path,
    tmp_world_dir: Path,
    env: dict[str, str],
) -> dict:
    def dev(*args: str, label: str | None = None) -> subprocess.CompletedProcess[str]:
        return _run(
            [cockpit_bin, "dev", *args],
            cwd=demo_dir,
            env=env,
            label=label or f"dev {' '.join(args[:3])}",
        )

    dev(
        "start",
        "--platform",
        platform,
        "--device",
        device,
        "--world",
        "cockpit/worlds/showcase-full.world.yaml",
        "--dart-define",
        "COCKPIT_DEMO_LIVE_FEED_URI=ws://relay.invalid/ws/sync",
        label="Gate A.1: cold start with showcase-full world + WS feed",
    )
    dev("wait", "--visible", 'text["Verify Drift world seed"]', label="Wait Drift world seed")
    dev("wait", "--visible", '*"World WS: 3 seeded tasks ready."', label="Wait WS script frame")
    dev("wait", "--visible", '*"06/15"', label="Wait frozen clock date")
    dev(
        "assert",
        "--world-hit",
        "live-sync-script:1",
        "--world-hit",
        "demoDb.seed:1",
        label="Assert WS + demoDb.seed hits",
    )

    dev("tap", "#open-settings-action", label="Gate A.2: open settings")
    dev("wait", "--route", "/settings", label="Wait /settings")
    dev("scroll", 'btn["Run check"]', "--align", "center", label="Reveal Run check")
    dev("tap", 'btn["Run check"]', label="Trigger sync health patch")
    dev(
        "wait",
        "--visible",
        '*"Relay patched by showcase-full world."',
        label="Wait patched summary",
    )
    dev("assert", "--world-hit", "sync-health-patch:1", label="Assert patch hit")

    dev(
        "world",
        "apply",
        "--file",
        "cockpit/worlds/sync-health-degraded.yaml",
        label="Gate A.3: hot-swap sync-health-degraded world",
    )
    dev("tap", 'btn["Run check"]', label="Trigger degraded probe")
    dev("wait", "--visible", 'text["Relay degraded"]', label="Wait Relay degraded")
    dev(
        "assert",
        "--visible",
        'text["Relay is under maintenance."]',
        "--world-hit",
        "health:1",
        label="Assert degraded maintenance text + hit",
    )

    assets_dir = tmp_world_dir / "assets"
    write_solid_png(assets_dir / "magenta_cover.png", 240, 120, 255, 0, 255)
    full_mock_world = tmp_world_dir / "full_mock.world.yaml"
    full_mock_world.write_text(
        "schemaVersion: cockpit.world/v1\n"
        "world: full-mock-matrix\n"
        "environment:\n"
        "  brightness: light\n"
        "  locale: en\n"
        "  textScale: 1.15\n"
        "http:\n"
        "  - id: health-once\n"
        "    path: /sync/health\n"
        "    status: 200\n"
        "    delayMs: 80\n"
        "    times: 1\n"
        "    json:\n"
        "      status: ok\n"
        "      summary: Mocked once via times=1\n"
        "  - id: health-abort\n"
        "    path: /sync/health\n"
        "    mode: abort\n"
        "    delayMs: 80\n"
        "  - id: cover-png\n"
        "    host: mock.invalid\n"
        "    path: /cover.png\n"
        "    status: 200\n"
        "    headers:\n"
        "      content-type:\n"
        "        - image/png\n"
        "    bodyFile: assets/magenta_cover.png\n",
        encoding="utf-8",
    )
    dev(
        "world",
        "apply",
        "--file",
        "cockpit/worlds/_ci_full_mock_tmp/full_mock.world.yaml",
        label="Gate A.4: apply full-mock-matrix world",
    )
    dev("tap", 'btn["Retry now"]', label="Hit times=1 health rule")
    dev("wait", "--visible", 'text["Relay ready"]', label="Wait Relay ready (times=1)")
    dev("assert", "--world-hit", "health-once:1", label="Assert health-once hit")
    dev("scroll", '*"Mocked once via times=1"', "--align", "center", label="Reveal times=1 summary")
    dev("assert", "--visible", '*"Mocked once via times=1"', label="Assert times=1 summary")

    dev("tap", 'btn["Run check"]', label="Exhaust times=1 -> hit health-abort")
    dev("wait", "--visible", 'btn["Retry now"]', label="Wait Retry now after abort")
    dev("assert", "--world-hit", "health-abort:1", label="Assert health-abort hit")

    preview_params = json.dumps(
        {
            "task": {"id": "img-1", "title": "Binary Mock Proof", "priority": "high"},
            "initialTab": 0,
            "readOnly": True,
            "coverImageUrl": "https://mock.invalid/cover.png",
        }
    )
    dev(
        "goto",
        "/tasks/detail-preview",
        "--params",
        preview_params,
        label="Navigate to detail-preview with mocked PNG cover",
    )
    dev("wait", "--visible", 'text["Binary Mock Proof"]', label="Wait Binary Mock Proof")
    dev(
        "assert",
        "--world-hit",
        "cover-png:1",
        "--world-hit",
        "health-once:1",
        "--world-hit",
        "health-abort:1",
        label="Assert cover-png, health-once, and health-abort hits",
    )
    dev("wait", "--network", "--quiet", "500ms", label="Wait cover image render settle")
    cover_shot = output_dir / "cover_mock.png"
    dev("screenshot", "--save", str(cover_shot), label="Capture cover mock screenshot")
    magenta_pixels = count_magenta_pixels(cover_shot)
    if magenta_pixels < 500:
        raise RuntimeError(
            f"Expected >= 500 magenta pixels in {cover_shot}, got {magenta_pixels}."
        )

    dev("restart", label="Gate A.5: dev restart persistence check")
    ws_after_restart = _world_state(
        _run_json(
            cockpit_bin,
            ["dev", "world", "status"],
            cwd=demo_dir,
            env=env,
            label="Read world status after restart",
        )
    )
    if ws_after_restart.get("world") != "full-mock-matrix":
        raise RuntimeError(
            f"Expected persisted world 'full-mock-matrix' after restart, got: {ws_after_restart}"
        )

    dev(
        "start",
        "--session",
        "1",
        "--world",
        "cockpit/worlds/sync-health-degraded.yaml",
        label="Gate A.6: dev start --session 1 --world sync-health-degraded",
    )
    ws_session1 = _world_state(
        _run_json(
            cockpit_bin,
            ["dev", "world", "status"],
            cwd=demo_dir,
            env=env,
            label="Verify sync-health-degraded active",
        )
    )
    if ws_session1.get("world") != "sync-health-degraded":
        raise RuntimeError(
            f"Expected world 'sync-health-degraded' on session 1, got: {ws_session1}"
        )

    dev("world", "clear", label="Gate A.7: dev world clear")
    dev("tap", "#open-settings-action", label="Open settings after clear")
    dev("wait", "--route", "/settings", label="Wait /settings after clear")
    dev("scroll", 'btn["Run check"]', "--align", "center", label="Reveal Run check")
    dev("tap", 'btn["Run check"]', label="Probe real local relay")
    dev("wait", "--visible", 'text["Relay ready"]', label="Wait Relay ready (real relay)")
    dev("scroll", '*"Local relay healthy"', "--align", "center", label="Reveal Local relay healthy")
    dev("assert", "--visible", '*"Local relay healthy"', label="Assert real local relay summary")

    captured_yaml = tmp_world_dir / "captured.world.yaml"
    dev(
        "world",
        "capture",
        "--name",
        "live-captured",
        "--out",
        "cockpit/worlds/_ci_full_mock_tmp/captured.world.yaml",
        "--include-assets",
        label="Gate A.8: capture live world",
    )
    if not captured_yaml.is_file() or captured_yaml.stat().st_size == 0:
        raise RuntimeError(f"Captured world YAML missing or empty: {captured_yaml}")
    dev(
        "world",
        "apply",
        "--file",
        "cockpit/worlds/_ci_full_mock_tmp/captured.world.yaml",
        "--transient",
        label="Apply captured world transiently",
    )
    ws_transient = _world_state(
        _run_json(
            cockpit_bin,
            ["dev", "world", "status"],
            cwd=demo_dir,
            env=env,
            label="Verify live-captured active transiently",
        )
    )
    if ws_transient.get("world") != "live-captured":
        raise RuntimeError(
            f"Expected transient world 'live-captured' active, got: {ws_transient}"
        )
    dev("restart", label="Restart to confirm --transient did not persist")
    ws_post_transient = _world_state(
        _run_json(
            cockpit_bin,
            ["dev", "world", "status"],
            cwd=demo_dir,
            env=env,
            label="Read world status after transient restart",
        )
    )
    if ws_post_transient.get("world") == "live-captured":
        raise RuntimeError(
            f"Transient world 'live-captured' unexpectedly persisted: {ws_post_transient}"
        )

    inline_world = json.dumps(
        {
            "schemaVersion": "cockpit.world/v1",
            "world": "unmatched-fail-ci",
            "unmatchedPolicy": "fail",
        }
    )
    dev(
        "world",
        "apply",
        "--input",
        inline_world,
        "--transient",
        label="Gate A.9: apply inline unmatchedPolicy=fail world",
    )
    dev("tap", "#open-settings-action", label="Open settings for unmatched probe")
    dev("wait", "--route", "/settings", label="Wait /settings")
    dev("scroll", 'btn["Run check"]', "--align", "center", label="Reveal Run check")
    dev("tap", 'btn["Run check"]', label="Trigger unmatched /sync/health")
    dev("wait", "--network", "--quiet", "600ms", label="Wait unmatched probe completion")
    ws_unmatched = _world_state(
        _run_json(
            cockpit_bin,
            ["dev", "world", "status"],
            cwd=demo_dir,
            env=env,
            label="Verify unmatchedCount >= 1 and loopback isolation",
        )
    )
    unmatched_count = int(ws_unmatched.get("unmatchedCount") or 0)
    if unmatched_count < 1 or ws_unmatched.get("active") is not True:
        raise RuntimeError(
            f"Expected active unmatched-fail world with unmatchedCount >= 1, got: {ws_unmatched}"
        )
    dev("world", "clear", label="Clear unmatched-fail world")
    diag_failure = _run_json(
        cockpit_bin,
        ["dev", "diagnose"],
        cwd=demo_dir,
        env=env,
        label="Verify dev diagnose surfaces networkFailures (exit 75)",
        expected_code=75,
    )
    diag_errors = diag_failure.get("errors") or []
    if not any(isinstance(e, dict) and e.get("code") == "networkFailures" for e in diag_errors):
        raise RuntimeError(
            f"Expected dev diagnose to report networkFailures, got: {diag_failure}"
        )
    dev("restart", label="Restart app to clear network ring buffer before Gate A.10")
    dev("wait", "--route", "/inbox", label="Wait /inbox after restart")

    routes_json = _run_json(
        cockpit_bin, ["dev", "routes"], cwd=demo_dir, env=env, label="Gate A.10: dev routes"
    )
    if "/tasks/detail-preview" not in json.dumps(routes_json):
        raise RuntimeError("dev routes missing '/tasks/detail-preview'.")
    actions_json = _run_json(
        cockpit_bin, ["dev", "actions"], cwd=demo_dir, env=env, label="dev actions"
    )
    if "tasks.seed" not in json.dumps(actions_json):
        raise RuntimeError("dev actions missing 'tasks.seed'.")
    seed_payload = json.dumps(
        {
            "tasks": [
                {
                    "id": "ci-action-seed-1",
                    "title": "Seeded via app-action",
                    "priority": "high",
                }
            ]
        }
    )
    dev("app-action", "tasks.seed", seed_payload, label="Invoke tasks.seed app-action")
    dev("wait", "--visible", 'text["Seeded via app-action"]', label="Wait seeded task visible")
    _run_json(cockpit_bin, ["dev", "describe-app"], cwd=demo_dir, env=env, label="dev describe-app")
    _run_json(cockpit_bin, ["dev", "inspect"], cwd=demo_dir, env=env, label="dev inspect")
    _run_json(
        cockpit_bin,
        ["dev", "inspect-style", "#open-task-editor-action"],
        cwd=demo_dir,
        env=env,
        label="dev inspect-style",
    )
    diag_clean = _run_json(
        cockpit_bin, ["dev", "diagnose"], cwd=demo_dir, env=env, label="dev diagnose (clean)"
    )
    if diag_clean.get("errors"):
        raise RuntimeError(f"Expected clean dev diagnose with no errors, got: {diag_clean}")
    dev("reload", label="dev reload")
    dev("assert", "--route", "/inbox", "--no-errors", label="Assert /inbox and no errors")
    return {"magentaPixels": magenta_pixels, "unmatchedCount": unmatched_count}


def _mcp_exchange(
    proc: subprocess.Popen[str],
    request: dict,
    *,
    expect_id: int,
) -> dict:
    assert proc.stdin is not None and proc.stdout is not None
    proc.stdin.write(json.dumps(request) + "\n")
    proc.stdin.flush()
    while True:
        line = proc.stdout.readline()
        if not line:
            stderr = proc.stderr.read() if proc.stderr else ""
            raise RuntimeError(f"MCP server closed stdout unexpectedly. stderr={stderr}")
        line = line.strip()
        if not line:
            continue
        message = json.loads(line)
        if message.get("id") == expect_id:
            return message


def _gate_b_mcp_stdio(
    cockpit_bin: str,
    demo_dir: Path,
    env: dict[str, str],
) -> dict:
    sessions_payload = _run_json(
        cockpit_bin,
        ["session", "list"],
        cwd=demo_dir,
        env=env,
        label="Gate B: session list for MCP target",
    )
    items = sessions_payload.get("items") or []
    active = next(
        (item for item in items if isinstance(item, dict) and item.get("last") != "stopped"),
        None,
    )
    if not active:
        raise RuntimeError(f"No active session found for MCP test: {sessions_payload}")
    workspace_id = active.get("workspace") or active.get("workspaceId")
    session_id = active.get("runtime") or active.get("sessionId")
    if not workspace_id or not session_id:
        raise RuntimeError(
            f"Active session missing workspace/runtime identifiers: {active}"
        )

    print("==> Gate B: spawn serve-mcp --profile all", flush=True)
    proc = subprocess.Popen(
        [cockpit_bin, "serve-mcp", "--profile", "all"],
        cwd=str(demo_dir),
        env=env,
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        encoding="utf-8",
        errors="replace",
    )
    try:
        init_resp = _mcp_exchange(
            proc,
            {
                "jsonrpc": "2.0",
                "id": 1,
                "method": "initialize",
                "params": {
                    "protocolVersion": "2025-03-26",
                    "capabilities": {},
                    "clientInfo": {"name": "cockpit-ci", "version": "1.0.0"},
                },
            },
            expect_id=1,
        )
        if "error" in init_resp:
            raise RuntimeError(f"MCP initialize failed: {init_resp}")
        assert proc.stdin is not None
        proc.stdin.write(
            json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}) + "\n"
        )
        proc.stdin.flush()

        tools_resp = _mcp_exchange(
            proc,
            {"jsonrpc": "2.0", "id": 2, "method": "tools/list", "params": {}},
            expect_id=2,
        )
        if "error" in tools_resp:
            raise RuntimeError(f"MCP tools/list failed: {tools_resp}")
        tool_names = {
            t["name"]
            for t in (tools_resp.get("result", {}).get("tools") or [])
            if isinstance(t, dict) and "name" in t
        }
        missing = [name for name in EXPECTED_MCP_DEV_TOOLS if name not in tool_names]
        if missing:
            raise RuntimeError(f"MCP tools/list missing dev_* tools: {missing}")

        next_id = 3
        for tool_name, extra_args in LIVE_MCP_READ_TOOLS:
            resp = _mcp_exchange(
                proc,
                {
                    "jsonrpc": "2.0",
                    "id": next_id,
                    "method": "tools/call",
                    "params": {
                        "name": tool_name,
                        "arguments": {
                            "workspaceId": workspace_id,
                            "sessionId": session_id,
                            **extra_args,
                        },
                    },
                },
                expect_id=next_id,
            )
            if "error" in resp or resp.get("result", {}).get("isError") is True:
                raise RuntimeError(f"MCP tool '{tool_name}' failed: {resp}")
            structured = resp.get("result", {}).get("structuredContent")
            if not isinstance(structured, dict) or not structured:
                raise RuntimeError(
                    f"MCP tool '{tool_name}' returned empty structuredContent: {resp}"
                )
            if tool_name == "dev_diagnose":
                for section in ("status", "ui", "errors", "logs", "network"):
                    if not isinstance(structured.get(section), dict):
                        raise RuntimeError(
                            f"MCP dev_diagnose missing '{section}' section: {structured}"
                        )
            elif structured.get("lifecycle") != "completed" or structured.get("outcome") != "succeeded":
                raise RuntimeError(
                    f"MCP tool '{tool_name}' did not succeed cleanly: {structured}"
                )
            next_id += 1
        roots_resp = _mcp_exchange(
            proc,
            {
                "jsonrpc": "2.0",
                "id": next_id,
                "method": "tools/call",
                "params": {
                    "name": "target_list",
                    "arguments": {"workspaceId": workspace_id},
                },
            },
            expect_id=next_id,
        )
        if "error" in roots_resp or roots_resp.get("result", {}).get("isError") is True:
            raise RuntimeError(f"MCP target_list failed: {roots_resp}")
        target_structured = roots_resp.get("result", {}).get("structuredContent")
        if not isinstance(target_structured, dict) or not target_structured.get("items"):
            raise RuntimeError(
                f"MCP target_list returned empty items: {roots_resp}"
            )
    finally:
        if proc.stdin:
            proc.stdin.close()
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait(timeout=5)

    print("==> Gate B: smoke-check serve-mcp --profile readonly", flush=True)
    ro_proc = subprocess.Popen(
        [cockpit_bin, "serve-mcp", "--profile", "readonly"],
        cwd=str(demo_dir),
        env=env,
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        encoding="utf-8",
        errors="replace",
    )
    try:
        ro_init = _mcp_exchange(
            ro_proc,
            {
                "jsonrpc": "2.0",
                "id": 1,
                "method": "initialize",
                "params": {
                    "protocolVersion": "2025-03-26",
                    "capabilities": {},
                    "clientInfo": {"name": "cockpit-ci-readonly", "version": "1.0.0"},
                },
            },
            expect_id=1,
        )
        if "error" in ro_init:
            raise RuntimeError(f"Readonly MCP initialize failed: {ro_init}")
        assert ro_proc.stdin is not None
        ro_proc.stdin.write(
            json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}) + "\n"
        )
        ro_proc.stdin.flush()
        ro_tools_resp = _mcp_exchange(
            ro_proc,
            {"jsonrpc": "2.0", "id": 2, "method": "tools/list", "params": {}},
            expect_id=2,
        )
        if "error" in ro_tools_resp:
            raise RuntimeError(f"Readonly MCP tools/list failed: {ro_tools_resp}")
        ro_tool_names = {
            t["name"]
            for t in (ro_tools_resp.get("result", {}).get("tools") or [])
            if isinstance(t, dict) and "name" in t
        }
        for required_ro in ("dev_inspect", "target_list"):
            if required_ro not in ro_tool_names:
                raise RuntimeError(
                    f"Readonly MCP tools/list missing '{required_ro}': {sorted(ro_tool_names)}"
                )
        forbidden_mutating = sorted(
            name
            for name in (
                "dev_command",
                "dev_world",
                "dev_goto",
                "root_remove",
                "case_run",
                "operation_execute",
                "artifact_read",
            )
            if name in ro_tool_names
        )
        if forbidden_mutating:
            raise RuntimeError(
                f"Readonly MCP tools/list leaked mutating tools: {forbidden_mutating}"
            )
        ro_call_resp = _mcp_exchange(
            ro_proc,
            {
                "jsonrpc": "2.0",
                "id": 3,
                "method": "tools/call",
                "params": {
                    "name": "dev_command",
                    "arguments": {
                        "workspaceId": workspace_id,
                        "sessionId": session_id,
                        "command": "status",
                    },
                },
            },
            expect_id=3,
        )
        if (
            "error" not in ro_call_resp
            and ro_call_resp.get("result", {}).get("isError") is not True
        ):
            raise RuntimeError(
                f"Readonly MCP server did not reject forbidden tool 'dev_command': {ro_call_resp}"
            )
    finally:
        if ro_proc.stdin:
            ro_proc.stdin.close()
        try:
            ro_proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            ro_proc.kill()
            ro_proc.wait(timeout=5)

    return {
        "devToolCount": len(EXPECTED_MCP_DEV_TOOLS),
        "calledTools": len(LIVE_MCP_READ_TOOLS) + 1,
        "readonlyToolCount": len(ro_tool_names),
    }


def _gate_c_device_lease(
    cockpit_bin: str,
    demo_dir: Path,
    platform: str,
    device: str,
    output_dir: Path,
    env: dict[str, str],
) -> dict:
    _run(
        [
            cockpit_bin,
            "verify",
            "--case",
            "cockpit/e2e/cases/settings_navigation.case.yaml",
            "--platform",
            platform,
            "--device",
            device,
            "--output-dir",
            str(output_dir / "lease-busy"),
        ],
        cwd=demo_dir,
        env=env,
        label="Gate C.1: verify without --wait-device fails fast (deviceBusy=2)",
        expected_code=2,
    )

    print("==> Gate C.2: start queued verify with --wait-device", flush=True)
    queued = subprocess.Popen(
        [
            cockpit_bin,
            "verify",
            "--case",
            "cockpit/e2e/cases/settings_navigation.case.yaml",
            "--platform",
            platform,
            "--device",
            device,
            "--wait-device",
            "--output-dir",
            str(output_dir / "lease-wait"),
        ],
        cwd=str(demo_dir),
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        encoding="utf-8",
        errors="replace",
    )
    time.sleep(2.0)
    if queued.poll() is not None:
        out, err = queued.communicate()
        raise RuntimeError(
            f"Queued --wait-device verify exited prematurely ({queued.returncode}):\n{out[-2000:]}\n{err[-2000:]}"
        )
    _run([cockpit_bin, "dev", "stop"], cwd=demo_dir, env=env, label="Release device lease via dev stop")
    out, err = queued.communicate(timeout=300)
    if queued.returncode != 0:
        raise RuntimeError(
            f"Queued --wait-device verify failed ({queued.returncode}):\n{out[-4000:]}\n{err[-4000:]}"
        )
    return {"busyExitCode": 2, "queuedExitCode": 0}


def _gate_e1_dev_commands(
    cockpit_bin: str,
    demo_dir: Path,
    platform: str,
    env: dict[str, str],
) -> dict:
    """Exercise remaining dev CLI subcommands with observable UI assertions."""
    def dev(*args: str, label: str | None = None) -> subprocess.CompletedProcess[str]:
        return _run(
            [cockpit_bin, "dev", *args],
            cwd=demo_dir,
            env=env,
            label=label or f"dev {' '.join(args[:3])}",
        )

    dev_status = _run_json(
        cockpit_bin, ["dev", "status"], cwd=demo_dir, env=env, label="Gate E.1: dev status"
    )
    if (dev_status.get("state") or {}).get("lifecycle") != "ready":
        raise RuntimeError(f"Expected dev status lifecycle='ready', got: {dev_status}")
    dev_use = _run_json(
        cockpit_bin, ["dev", "use", "1"], cwd=demo_dir, env=env, label="dev use 1"
    )
    if dev_use.get("session") != 1:
        raise RuntimeError(f"Expected dev use 1 session=1, got: {dev_use}")
    dev_tree = _run_json(
        cockpit_bin, ["dev", "tree"], cwd=demo_dir, env=env, label="dev tree"
    )
    tree_state = dev_tree.get("state") if isinstance(dev_tree, dict) else None
    tree_path = tree_state.get("path") if isinstance(tree_state, dict) else None
    if (
        dev_tree.get("action") != "tree"
        or dev_tree.get("ok") is False
        or not isinstance(tree_state, dict)
    ):
        raise RuntimeError(f"Expected successful dev tree state dict, got: {dev_tree}")
    if tree_path:
        if not Path(tree_path).is_file() or Path(tree_path).stat().st_size == 0:
            raise RuntimeError(f"dev tree artifact missing or empty: {dev_tree}")
    elif not (tree_state.get("targets") or tree_state.get("nodes") or tree_state.get("total", 0) > 0):
        raise RuntimeError(f"Expected non-empty dev tree nodes/artifact, got: {dev_tree}")
    dev_net = _run_json(
        cockpit_bin,
        ["dev", "network", "--limit", "5"],
        cwd=demo_dir,
        env=env,
        label="dev network --limit 5",
    )
    net_state = dev_net.get("state") if isinstance(dev_net, dict) else None
    if (
        dev_net.get("action") != "network"
        or dev_net.get("ok") is False
        or not isinstance(net_state, dict)
        or not isinstance(net_state.get("summary"), dict)
        or not isinstance(net_state.get("entries"), list)
        or len(net_state["entries"]) > 5
    ):
        raise RuntimeError(f"Unexpected dev network payload: {dev_net}")
    dev_watch = _run_json(
        cockpit_bin,
        ["dev", "watch", "--for", "300ms", "--every", "100ms"],
        cwd=demo_dir,
        env=env,
        label="dev watch 300ms",
    )
    watch_state = dev_watch.get("state") if isinstance(dev_watch, dict) else None
    if (
        dev_watch.get("action") != "watch"
        or dev_watch.get("ok") is False
        or not isinstance(watch_state, dict)
        or not isinstance(watch_state.get("samples"), int)
        or watch_state["samples"] < 1
        or not isinstance(watch_state.get("changes"), list)
    ):
        raise RuntimeError(f"Unexpected dev watch payload: {dev_watch}")

    restore_viewport = {
        "macos": "800x600",
        "linux": "1280x720",
        "windows": "1028x681",
    }[platform]
    dev_vp = _run_json(
        cockpit_bin,
        ["dev", "viewport", "900x640"],
        cwd=demo_dir,
        env=env,
        label="dev viewport 900x640",
    )
    vp_state = dev_vp.get("state") if isinstance(dev_vp, dict) else None
    if (
        dev_vp.get("action") != "viewport"
        or dev_vp.get("ok") is False
        or not isinstance(vp_state, dict)
        or vp_state.get("available") is not True
    ):
        raise RuntimeError(f"Unexpected dev viewport payload: {dev_vp}")
    dev("viewport", restore_viewport, label=f"Restore viewport {restore_viewport}")

    dev("goto", "/command-lab", label="Navigate to /command-lab")
    dev("wait", "--route", "/command-lab", label="Wait /command-lab")

    dev("double", "#lab-gesture-detector", label="dev double")
    dev("wait", "--visible", 'text["gesture:doubleTap"]', label="Wait gesture:doubleTap")
    dev("hold", "#lab-gesture-detector", "--duration", "700ms", label="dev hold")
    dev("wait", "--visible", 'text["gesture:longPress"]', label="Wait gesture:longPress")

    dev("scroll", "#lab-pan-detector", "--align", "center", label="Reveal pan pad")
    dev(
        "drag",
        "#lab-pan-detector",
        "--dx",
        "90",
        "--dy",
        "0",
        "--duration",
        "350ms",
        label="dev drag",
    )
    dev("wait", "--visible", 'text["pan:drag-right"]', label="Wait pan:drag-right")
    dev(
        "fling",
        "#lab-pan-detector",
        "--dx",
        "-110",
        "--dy",
        "0",
        "--velocity",
        "2400",
        label="dev fling",
    )
    dev("wait", "--visible", 'text["pan:fling-left"]', label="Wait pan:fling-left")

    dev("scroll", "#lab-swipe-detector", "--align", "center", label="Reveal swipe pad")
    dev(
        "swipe",
        "#lab-swipe-detector",
        "up",
        "--distance",
        "0.65",
        "--duration",
        "220ms",
        label="dev swipe up",
    )
    dev("wait", "--visible", 'text["swipe:up"]', label="Wait swipe:up")

    dev(
        "scroll",
        "#lab-transform-detector",
        "--align",
        "center",
        label="Reveal transform pad",
    )
    dev("pinch", "#lab-transform-detector", "3.0", label="dev pinch 3.0")
    dev("wait", "--visible", 'text["transform:scale-up"]', label="Wait transform:scale-up")
    dev("tap", "#lab-transform-reset", label="Reset transform pad after pinch")
    dev("wait", "--visible", 'text["transform:idle"]', label="Wait transform:idle")
    dev("rotate", "#lab-transform-detector", "0.8", label="dev rotate 0.8")
    dev("wait", "--visible", 'text["transform:rotated"]', label="Wait transform:rotated")
    dev("tap", "#lab-transform-reset", label="Reset transform pad after rotate")
    dev("wait", "--visible", 'text["transform:idle"]', label="Wait transform:idle")
    dev(
        "pan",
        "#lab-transform-detector",
        "--dx",
        "64",
        "--dy",
        "0",
        "--scale",
        "1",
        "--rotate",
        "0",
        label="dev pan",
    )
    dev("wait", "--visible", 'text["transform:panned"]', label="Wait transform:panned")

    dev(
        "scroll",
        "#lab-multitouch-listener",
        "--align",
        "center",
        label="Reveal multitouch pad",
    )
    multi_sequence = json.dumps(
        {
            "steps": [
                {"pointer": 1, "phase": "down", "atMs": 0, "dx": -20, "dy": 0},
                {"pointer": 2, "phase": "down", "atMs": 0, "dx": 20, "dy": 0},
                {"pointer": 1, "phase": "move", "atMs": 120, "dx": -48, "dy": 0},
                {"pointer": 2, "phase": "move", "atMs": 120, "dx": 48, "dy": 0},
                {"pointer": 1, "phase": "up", "atMs": 220, "dx": -48, "dy": 0},
                {"pointer": 2, "phase": "up", "atMs": 220, "dx": 48, "dy": 0},
            ]
        }
    )
    dev("multi", "#lab-multitouch-listener", "--sequence", multi_sequence, label="dev multi")
    dev("wait", "--visible", 'text["touch:2-pointers"]', label="Wait touch:2-pointers")

    dev("scroll", "#lab-hover-region", "--align", "center", label="Reveal hover pad")
    dev("hover", "#lab-hover-region", label="dev hover")
    dev("wait", "--visible", 'text["hover:entered"]', label="Wait hover:entered")

    dev("scroll", "#lab-wheel-listener", "--align", "center", label="Reveal wheel pad")
    dev("wheel", "#lab-wheel-listener", "--dx", "0", "--dy", "120", label="dev wheel")
    dev("wait", "--visible", 'text["wheel:down-1"]', label="Wait wheel:down-1")

    dev("scroll", "#lab-slider-semantics", "--align", "center", label="Reveal slider")
    dev("inc", "#lab-slider-semantics", label="dev inc slider")
    dev("wait", "--visible", 'text["slider:60"]', label="Wait slider:60")
    dev("dec", "#lab-slider-semantics", label="dev dec slider")
    dev("wait", "--visible", 'text["slider:50"]', label="Wait slider:50")

    dev("scroll", "#lab-dismiss-card", "--align", "center", label="Reveal dismiss card")
    dev("dismiss", "#lab-dismiss-card", label="dev dismiss")
    dev("wait", "--visible", 'text["dismiss:done"]', label="Wait dismiss:done")

    dev("scroll", "#lab-text-field", "--align", "center", label="Reveal text field")
    dev("focus", "#lab-text-field", label="dev focus")
    dev("wait", "--visible", 'text["focus:yes"]', label="Wait focus:yes")
    dev("type", "CLI full sweep", "--into", "#lab-text-field", label="dev type")
    dev("wait", "--visible", 'text["text:CLI full sweep"]', label="Wait text:CLI full sweep")
    dev("select", "#lab-text-field", "0", "3", label="dev select 0 3")
    dev("copy", "#lab-text-field", label="dev copy")
    dev("clear", "#lab-text-field", label="dev clear")
    dev("wait", "--visible", 'text["text:"]', label="Wait cleared text")
    dev("paste", "#lab-text-field", label="dev paste")
    dev("wait", "--visible", '*"text:CLI"', label="Wait pasted CLI text")

    dev(
        "scroll",
        "#lab-key-pad-activator",
        "--align",
        "center",
        label="Reveal key pad",
    )
    dev("tap", "#lab-key-pad-activator", label="Focus key pad")
    dev("wait", "--visible", 'text["keyFocus:yes"]', label="Wait keyFocus:yes")
    dev("press", "Arrow Right", label="dev press Arrow Right")
    dev("wait", "--visible", '*"ArrowRight"', label="Wait ArrowRight key status")

    # Note: `dev recover` invokes macOS-only resolveBlockers native focus/dialog
    # control (requiring unattended Accessibility access), and `dev open` invokes
    # host OS URL handlers (cockpitdemo:// is not registered on desktop CI;
    # in-app openDeepLink is covered by showcase_v5_web/showcase_v5_coverage).
    dev("goto", "/inbox", "--mode", "reset", label="Reset back to /inbox")
    dev("wait", "--route", "/inbox", label="Wait /inbox after command-lab sweep")
    dev("assert", "--route", "/inbox", "--no-errors", label="Assert /inbox clean")
    return {"commandLabControls": "passed", "viewportRestored": restore_viewport}


def _gate_e2_management_cli(
    cockpit_bin: str,
    demo_dir: Path,
    platform: str,
    device: str,
    output_dir: Path,
    env: dict[str, str],
) -> dict:
    """Exercise top-level daemon, resource, document, and session CLI commands."""
    ver = _run(
        [cockpit_bin, "--version"],
        cwd=demo_dir,
        env=env,
        label="Gate E.2: cockpit --version",
    )
    if not ver.stdout.strip():
        raise RuntimeError("cockpit --version returned empty output.")

    skill = _run_json(cockpit_bin, ["skill"], cwd=demo_dir, env=env, label="cockpit skill")
    if not skill.get("prompt"):
        raise RuntimeError(f"cockpit skill missing prompt: {skill}")

    workspaces = _run_json(
        cockpit_bin, ["workspace", "list"], cwd=demo_dir, env=env, label="workspace list"
    )
    if not isinstance(workspaces, list) or not workspaces:
        raise RuntimeError(f"Expected non-empty workspace list: {workspaces}")
    demo_ws = next(
        (
            ws
            for ws in workspaces
            if isinstance(ws, dict) and "cockpit_demo" in str(ws.get("path") or ws.get("canonicalPath", ""))
        ),
        workspaces[0],
    )
    workspace_id = demo_ws.get("workspace") or demo_ws.get("workspaceId")
    if not workspace_id:
        raise RuntimeError(f"Workspace entry missing id: {demo_ws}")

    explained = _run_json(
        cockpit_bin,
        ["explain", "viewport.set", "--workspace-id", str(workspace_id)],
        cwd=demo_dir,
        env=env,
        label="cockpit explain viewport.set",
    )
    explained_kind = explained.get("kind") or (explained.get("operation") or {}).get("kind")
    if explained_kind != "viewport.set":
        raise RuntimeError(f"Unexpected explain output: {explained}")

    status = _run_json(
        cockpit_bin, ["daemon", "status"], cwd=demo_dir, env=env, label="daemon status"
    )
    if status.get("running") is not True:
        raise RuntimeError(f"Expected daemon running=true, got: {status}")
    _run_json(cockpit_bin, ["daemon", "doctor"], cwd=demo_dir, env=env, label="daemon doctor")
    logs = _run_json(
        cockpit_bin,
        ["daemon", "logs", "--lines", "5"],
        cwd=demo_dir,
        env=env,
        label="daemon logs --lines 5",
    )
    if not isinstance(logs.get("lines"), list) or not logs["lines"]:
        raise RuntimeError(f"Expected non-empty daemon logs list, got: {logs}")
    _run_json(
        cockpit_bin, ["daemon", "policy", "show"], cwd=demo_dir, env=env, label="daemon policy show"
    )

    policy_file = output_dir / "ci-policy.json"
    shutil.copyfile(
        demo_dir / "cockpit" / "e2e" / "authorization.ci.json",
        policy_file,
    )
    _run_json(
        cockpit_bin,
        ["daemon", "policy", "validate", "--file", str(policy_file)],
        cwd=demo_dir,
        env=env,
        label="daemon policy validate",
    )

    _run_json(cockpit_bin, ["server"], cwd=demo_dir, env=env, label="cockpit server")
    ops = _run_json(
        cockpit_bin,
        ["op", "list", "--workspace-id", str(workspace_id)],
        cwd=demo_dir,
        env=env,
        label="op list",
    )
    ops_list = (
        ops
        if isinstance(ops, list)
        else (ops.get("items") or ops.get("operations") or [])
        if isinstance(ops, dict)
        else []
    )
    if not ops_list:
        raise RuntimeError(f"Expected non-empty op list, got: {ops}")
    _run_json(
        cockpit_bin,
        ["op", "run", "system.diagnostics"],
        cwd=demo_dir,
        env=env,
        label="op run system.diagnostics",
    )

    tmp_root_dir = (
        Path.home() / f"cockpit-ci-temp-root-{os.getpid()}"
        if os.name == "nt"
        else output_dir / "ci-temp-root"
    )
    tmp_root_dir.mkdir(parents=True, exist_ok=True)
    added_root_id = None
    try:
        added_root = _run_json(
            cockpit_bin,
            ["root", "add", "--path", str(tmp_root_dir), "--label", "ci-temp"],
            cwd=demo_dir,
            env=env,
            label="root add",
        )
        added_root_id = added_root.get("root") or added_root.get("rootId")
        if not added_root_id:
            raise RuntimeError(f"root add missing root identifier: {added_root}")
        roots = _run_json(cockpit_bin, ["root", "list"], cwd=demo_dir, env=env, label="root list")
        if not isinstance(roots, list) or not any(
            (r.get("root") or r.get("rootId")) == added_root_id
            for r in roots
            if isinstance(r, dict)
        ):
            raise RuntimeError(f"Added root {added_root_id} missing from root list: {roots}")
    finally:
        if added_root_id:
            _run_json(
                cockpit_bin,
                ["root", "remove", "--root-id", str(added_root_id)],
                cwd=demo_dir,
                env=env,
                label="root remove",
            )
        shutil.rmtree(tmp_root_dir, ignore_errors=True)

    docs = _run_json(
        cockpit_bin,
        ["workspace", "documents", "--workspace-id", str(workspace_id)],
        cwd=demo_dir,
        env=env,
        label="workspace documents",
    )
    if not isinstance(docs.get("items"), list):
        raise RuntimeError(f"Expected workspace documents items list: {docs}")

    _run_json(cockpit_bin, ["target", "discover"], cwd=demo_dir, env=env, label="target discover")
    targets = _run_json(
        cockpit_bin,
        ["target", "list", "--workspace-id", str(workspace_id)],
        cwd=demo_dir,
        env=env,
        label="target list",
    )
    target_items = targets.get("items") or []
    if not target_items:
        raise RuntimeError(
            f"Expected at least one registered target after dev start, got: {targets}"
        )
    target_id = target_items[0].get("target") or target_items[0].get("targetId")
    if not target_id:
        raise RuntimeError(f"Target entry missing id: {target_items[0]}")
    target_detail = _run_json(
        cockpit_bin,
        ["target", "get", "--workspace-id", str(workspace_id), "--target-id", str(target_id)],
        cwd=demo_dir,
        env=env,
        label="target get",
    )
    if (target_detail.get("target") or target_detail.get("targetId")) != target_id:
        raise RuntimeError(
            f"target get did not return expected id '{target_id}': {target_detail}"
        )

    _run_json(cockpit_bin, ["session", "show", "1"], cwd=demo_dir, env=env, label="session show 1")
    bound = _run_json(
        cockpit_bin,
        ["session", "bind", "--workspace-id", str(workspace_id), "--session-id", "ci-bind-probe"],
        cwd=demo_dir,
        env=env,
        label="session bind probe handle",
    )
    bound_handle = str(bound.get("session") or bound.get("handleId") or "")
    if not bound_handle or bound_handle == "1":
        raise RuntimeError(f"Unexpected session bind handle: {bound}")
    _run_json(
        cockpit_bin,
        ["session", "remove", "--session", bound_handle],
        cwd=demo_dir,
        env=env,
        label="session remove probe handle",
    )

    _run_json(
        cockpit_bin,
        ["case", "list", "--workspace-id", str(workspace_id)],
        cwd=demo_dir,
        env=env,
        label="case list",
    )
    case_val = _run_json(
        cockpit_bin,
        [
            "case",
            "validate",
            "--workspace-id",
            str(workspace_id),
            "--file",
            "cockpit/e2e/cases/settings_navigation.case.yaml",
        ],
        cwd=demo_dir,
        env=env,
        label="case validate",
    )
    if case_val.get("valid") is not True:
        raise RuntimeError(f"case validate failed: {case_val}")

    _run_json(
        cockpit_bin,
        ["suite", "list", "--workspace-id", str(workspace_id)],
        cwd=demo_dir,
        env=env,
        label="suite list",
    )
    suite_val = _run_json(
        cockpit_bin,
        [
            "suite",
            "validate",
            "--workspace-id",
            str(workspace_id),
            "--file",
            "cockpit/e2e/suites/regression.suite.yaml",
        ],
        cwd=demo_dir,
        env=env,
        label="suite validate",
    )
    if suite_val.get("valid") is not True:
        raise RuntimeError(f"suite validate failed: {suite_val}")

    _run(
        [
            cockpit_bin,
            "dev",
            "start",
            "--platform",
            platform,
            "--device",
            device,
        ],
        cwd=demo_dir,
        env=env,
        label="Start dev session for Supervisor case run",
    )
    try:
        run_accepted = _run_json(
            cockpit_bin,
            [
                "case",
                "run",
                "--workspace-id",
                str(workspace_id),
                "--file",
                "cockpit/e2e/cases/settings_navigation.case.yaml",
                "--session",
                "1",
                "--isolated",
                "--idempotency-key",
                f"ci-e2-run-{os.getpid()}",
            ],
            cwd=demo_dir,
            env=env,
            label="case run settings_navigation.case.yaml via Supervisor",
        )
        accepted_run_id = str(run_accepted.get("run") or run_accepted.get("runId") or "")
        if not accepted_run_id:
            raise RuntimeError(f"case run did not return a runId: {run_accepted}")

        deadline = time.monotonic() + 300.0
        terminal_run = None
        while time.monotonic() < deadline:
            polled = _run_json(
                cockpit_bin,
                ["run", "get", "--run-id", accepted_run_id],
                cwd=demo_dir,
                env=env,
                label=f"Poll run get {accepted_run_id}",
            )
            if polled.get("lifecycle") == "completed":
                terminal_run = polled
                break
            time.sleep(2.0)
        if terminal_run is None:
            raise RuntimeError(
                f"Supervisor run '{accepted_run_id}' did not complete within 300s."
            )
        if terminal_run.get("outcome") != "passed":
            raise RuntimeError(
                f"Supervisor run '{accepted_run_id}' did not pass: {terminal_run}"
            )
    finally:
        subprocess.run(
            [cockpit_bin, "dev", "stop"],
            cwd=str(demo_dir),
            env=env,
            capture_output=True,
            check=False,
        )

    runs = _run_json(
        cockpit_bin,
        ["run", "list", "--workspace-id", str(workspace_id)],
        cwd=demo_dir,
        env=env,
        label="run list",
    )
    run_items = runs.get("items") or []
    if not isinstance(run_items, list) or not run_items:
        raise RuntimeError(
            f"Expected non-empty run list after Supervisor case run '{accepted_run_id}': {runs}"
        )
    run_id = accepted_run_id
    if not any(
        isinstance(item, dict)
        and str(item.get("run") or item.get("runId") or "") == run_id
        for item in run_items
    ):
        raise RuntimeError(
            f"Submitted run '{run_id}' missing from run list: {run_items}"
        )
    run_events = _run_json(
        cockpit_bin,
        ["run", "events", "--run-id", run_id, "--max-events", "5"],
        cwd=demo_dir,
        env=env,
        label="run events",
    )
    event_items = run_events.get("items") or []
    if not isinstance(event_items, list) or not event_items:
        raise RuntimeError(
            f"Expected non-empty run events for run '{run_id}': {run_events}"
        )
    artifacts = _run_json(
        cockpit_bin,
        ["artifact", "list", "--run-id", run_id],
        cwd=demo_dir,
        env=env,
        label="artifact list",
    )
    art_items = artifacts.get("items") or []
    if not art_items:
        raise RuntimeError(f"Expected non-empty artifacts for run '{run_id}': {artifacts}")
    art = art_items[0]
    art_id = str(art.get("artifact") or art.get("artifactId") or "")
    if not art_id:
        raise RuntimeError(f"Artifact entry missing id: {art}")
    art_out = output_dir / "artifact-read-sample"
    _run(
        [
            cockpit_bin,
            "artifact",
            "read",
            "--run-id",
            run_id,
            "--artifact-id",
            art_id,
            "--output",
            str(art_out),
        ],
        cwd=demo_dir,
        env=env,
        label="artifact read",
    )
    if not art_out.is_file() or art_out.stat().st_size == 0:
        raise RuntimeError(f"artifact read produced missing or empty file: {art_out}")
    expected_size = art.get("sizeBytes") or art.get("bytes")
    if isinstance(expected_size, int) and art_out.stat().st_size != expected_size:
        raise RuntimeError(
            f"artifact read size mismatch: got {art_out.stat().st_size}, expected {expected_size}"
        )
    expected_sha = art.get("sha256")
    if isinstance(expected_sha, str) and expected_sha:
        actual_sha = hashlib.sha256(art_out.read_bytes()).hexdigest()
        if actual_sha != expected_sha:
            raise RuntimeError(
                f"artifact read sha256 mismatch: got {actual_sha}, expected {expected_sha}"
            )
    run_checks = "passed"

    restarted = _run_json(
        cockpit_bin,
        ["daemon", "restart", "--yolo"],
        cwd=demo_dir,
        env=env,
        label="daemon restart --yolo",
    )
    if restarted.get("running") is not True:
        raise RuntimeError(f"Expected daemon running=true after restart, got: {restarted}")
    post_status = _run_json(
        cockpit_bin, ["daemon", "status"], cwd=demo_dir, env=env, label="daemon status after restart"
    )
    if post_status.get("running") is not True:
        raise RuntimeError(f"Expected daemon healthy after restart, got: {post_status}")

    return {
        "opCount": len(ops_list),
        "workspaceId": str(workspace_id),
        "runCount": len(run_items),
        "runChecks": run_checks,
    }


def _gate_d_record2(
    cockpit_bin: str,
    demo_dir: Path,
    platform: str,
    device: str,
    output_dir: Path,
    env: dict[str, str],
) -> dict:
    _run(
        [
            cockpit_bin,
            "dev",
            "start",
            "--platform",
            platform,
            "--device",
            device,
            "--enable-interaction-recorder",
        ],
        cwd=demo_dir,
        env=env,
        label="Gate D: start app with interaction recorder",
    )
    _run([cockpit_bin, "record", "start", "--capture-world"], cwd=demo_dir, env=env, label="record start")
    _run([cockpit_bin, "dev", "tap", 'text["Today"]'], cwd=demo_dir, env=env, label="Tap Today")
    _run([cockpit_bin, "dev", "wait", "--route", "/today"], cwd=demo_dir, env=env, label="Wait /today")
    _run([cockpit_bin, "dev", "tap", "#open-settings-action"], cwd=demo_dir, env=env, label="Open settings")
    _run([cockpit_bin, "dev", "wait", "--route", "/settings"], cwd=demo_dir, env=env, label="Wait /settings")
    rec_status = _run_json(
        cockpit_bin,
        ["record", "status"],
        cwd=demo_dir,
        env=env,
        label="record status (active)",
    )
    if rec_status.get("phase") != "recording":
        raise RuntimeError(f"Expected active recorder phase='recording', got: {rec_status}")
    rec_steps = _run_json(
        cockpit_bin,
        ["record", "steps"],
        cwd=demo_dir,
        env=env,
        label="record steps",
    )
    if not isinstance(rec_steps.get("steps"), list) or not rec_steps["steps"]:
        raise RuntimeError(f"Expected non-empty recorded steps, got: {rec_steps}")
    _run([cockpit_bin, "dev", "scroll", 'btn["Run check"]', "--align", "center"], cwd=demo_dir, env=env, label="Reveal Run check")
    _run([cockpit_bin, "dev", "tap", 'btn["Run check"]'], cwd=demo_dir, env=env, label="Tap Run check")
    _run([cockpit_bin, "dev", "wait", "--visible", 'text["Relay ready"]'], cwd=demo_dir, env=env, label="Wait Relay ready")
    _run([cockpit_bin, "dev", "back"], cwd=demo_dir, env=env, label="dev back")
    _run([cockpit_bin, "dev", "wait", "--route", "/today"], cwd=demo_dir, env=env, label="Wait /today after back")
    _run([cockpit_bin, "dev", "tap", 'text["Inbox"]'], cwd=demo_dir, env=env, label="Tap Inbox")
    _run([cockpit_bin, "dev", "wait", "--route", "/inbox"], cwd=demo_dir, env=env, label="Wait /inbox")
    _run([cockpit_bin, "record", "stop"], cwd=demo_dir, env=env, label="record stop")

    replay_case = output_dir / "replay.case.yaml"
    replay_world = output_dir / "replay.world.yaml"
    _run(
        [
            cockpit_bin,
            "record",
            "export",
            "--capture-world",
            "--generate-assertions",
            "--out",
            str(replay_case),
            "--world-out",
            str(replay_world),
        ],
        cwd=demo_dir,
        env=env,
        label="record export with world + assertions",
    )
    _run([cockpit_bin, "dev", "stop"], cwd=demo_dir, env=env, label="Stop recorded dev session")

    case_text = replay_case.read_text(encoding="utf-8")
    if "type: back" not in case_text:
        raise RuntimeError(f"Exported case missing 'type: back':\n{case_text}")
    back_idx = case_text.index("type: back")
    if "route: /today" not in case_text[back_idx:]:
        raise RuntimeError(
            f"Exported case must contain 'route: /today' after 'type: back':\n{case_text}"
        )
    if "type: RichText" in case_text:
        raise RuntimeError(f"Exported case contains forbidden 'type: RichText' fallback:\n{case_text}")

    if not replay_world.is_file() or replay_world.stat().st_size == 0:
        raise RuntimeError(f"Exported world YAML missing or empty: {replay_world}")
    world_text = replay_world.read_text(encoding="utf-8")
    if re.search(r"host:\s*['\"]?127\.0\.0\.1:\d+", world_text):
        raise RuntimeError(f"Exported world leaked ephemeral loopback port:\n{world_text}")
    if not re.search(r"host:\s*['\"]?127\.0\.0\.1['\"]?\s*$", world_text, re.MULTILINE):
        raise RuntimeError(f"Exported world missing normalized 'host: 127.0.0.1':\n{world_text}")

    _run(
        [
            cockpit_bin,
            "verify",
            "--case",
            str(replay_case),
            "--platform",
            platform,
            "--device",
            device,
            "--output-dir",
            str(output_dir / "replay-run"),
        ],
        cwd=demo_dir,
        env=env,
        label="Replay exported case in fresh process",
    )
    return {"replayCase": str(replay_case), "replayWorld": str(replay_world)}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cockpit-bin", required=True)
    parser.add_argument("--repo-root", type=Path, required=True)
    parser.add_argument(
        "--platform",
        required=True,
        choices=("linux", "macos", "windows"),
    )
    parser.add_argument("--device", required=True)
    parser.add_argument("--output-dir", type=Path, required=True)
    args = parser.parse_args()

    output_dir = args.output_dir.resolve()
    repo_root = args.repo_root.resolve()
    demo_dir = repo_root / "examples" / "cockpit_demo"
    tmp_world_dir = demo_dir / "cockpit" / "worlds" / "_ci_full_mock_tmp"
    home_dir = output_dir / "home"
    home_dir.mkdir(parents=True, exist_ok=True)

    env = os.environ.copy()
    env["COCKPIT_HOME"] = str(home_dir)

    try:
        _run(
            [args.cockpit_bin, "daemon", "start", "--yolo"],
            cwd=demo_dir,
            env=env,
            label="Start isolated Cockpit daemon",
        )
        gate_a = _gate_a_mock_and_dev_cli(
            args.cockpit_bin, demo_dir, args.platform, args.device, output_dir, tmp_world_dir, env
        )
        gate_e1 = _gate_e1_dev_commands(
            args.cockpit_bin, demo_dir, args.platform, env
        )
        gate_b = _gate_b_mcp_stdio(args.cockpit_bin, demo_dir, env)
        gate_c = _gate_c_device_lease(
            args.cockpit_bin, demo_dir, args.platform, args.device, output_dir, env
        )
        gate_d = _gate_d_record2(
            args.cockpit_bin, demo_dir, args.platform, args.device, output_dir, env
        )
        gate_e2 = _gate_e2_management_cli(
            args.cockpit_bin, demo_dir, args.platform, args.device, output_dir, env
        )
    finally:
        subprocess.run(
            [args.cockpit_bin, "dev", "stop"],
            cwd=str(demo_dir),
            env=env,
            capture_output=True,
            check=False,
        )
        subprocess.run(
            [args.cockpit_bin, "daemon", "stop"],
            cwd=str(demo_dir),
            env=env,
            capture_output=True,
            check=False,
        )
        shutil.rmtree(tmp_world_dir, ignore_errors=True)

    print(
        json.dumps(
            {
                "status": "passed",
                "platform": args.platform,
                "device": args.device,
                "gateA": gate_a,
                "gateB": gate_b,
                "gateC": gate_c,
                "gateD": gate_d,
                "gateE1": gate_e1,
                "gateE2": gate_e2,
            },
            indent=2,
        )
    )
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as exc:
        print(f"Full feature E2E failed: {exc}", file=sys.stderr)
        raise SystemExit(1)
