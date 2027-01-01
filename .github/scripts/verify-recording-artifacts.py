#!/usr/bin/env python3
"""Verify recorded MP4 artifacts contain valid multi-frame video with UI motion."""

import argparse
import json
import math
import shutil
import subprocess
import sys
from pathlib import Path


def _require_tool(name: str) -> str:
    path = shutil.which(name)
    if not path:
        raise RuntimeError(f"Required tool not found on PATH: {name}")
    return path


def _probe_stream(ffprobe: str, mp4: Path) -> dict:
    cmd = [
        ffprobe,
        "-v",
        "error",
        "-select_streams",
        "v:0",
        "-count_frames",
        "-show_entries",
        "stream=codec_name,width,height,nb_read_frames,duration",
        "-of",
        "json",
        str(mp4),
    ]
    proc = subprocess.run(cmd, capture_output=True, text=True, check=False)
    if proc.returncode != 0:
        raise RuntimeError(
            f"ffprobe failed on {mp4} (exit {proc.returncode}): {proc.stderr.strip()}"
        )
    payload = json.loads(proc.stdout)
    streams = payload.get("streams") or []
    if not streams:
        raise RuntimeError(f"No video stream found in {mp4}: {proc.stdout.strip()}")
    return streams[0]


def _decode_rgb24(ffmpeg: str, mp4: Path, vf: str) -> bytes:
    cmd = [
        ffmpeg,
        "-v",
        "error",
        "-i",
        str(mp4),
        "-vf",
        vf,
        "-f",
        "rawvideo",
        "-pix_fmt",
        "rgb24",
        "-",
    ]
    proc = subprocess.run(cmd, capture_output=True, check=False)
    if proc.returncode != 0:
        stderr = proc.stderr.decode("utf-8", errors="replace").strip()
        raise RuntimeError(f"ffmpeg decode failed on {mp4} (vf={vf}): {stderr}")
    return proc.stdout


def _split_frames(raw: bytes, width: int, height: int) -> list[bytes]:
    scaled_w = 160
    row_bytes = scaled_w * 3
    if not raw or len(raw) % row_bytes != 0:
        raise RuntimeError(
            f"Decoded rawvideo length {len(raw)} is not divisible by row size {row_bytes}"
        )
    expected_h = max(1, round(height * scaled_w / width))
    total_rows = len(raw) // row_bytes
    scaled_h = None
    for candidate in (expected_h, expected_h - 1, expected_h + 1):
        if candidate > 0 and total_rows % candidate == 0:
            scaled_h = candidate
            break
    if scaled_h is None:
        raise RuntimeError(
            f"Could not infer scaled frame height for {width}x{height} "
            f"(expected ~{expected_h}, total_rows={total_rows})"
        )
    frame_bytes = row_bytes * scaled_h
    return [raw[i : i + frame_bytes] for i in range(0, len(raw), frame_bytes)]


def _frame_stats(frame: bytes) -> tuple[float, float]:
    pixel_count = len(frame) // 3
    luma_sum = 0.0
    luma_sq_sum = 0.0
    for i in range(0, len(frame), 3):
        luma = 0.299 * frame[i] + 0.587 * frame[i + 1] + 0.114 * frame[i + 2]
        luma_sum += luma
        luma_sq_sum += luma * luma
    mean = luma_sum / pixel_count
    variance = max(0.0, (luma_sq_sum / pixel_count) - (mean * mean))
    return mean, math.sqrt(variance)


def _mean_abs_delta(a: bytes, b: bytes) -> float:
    return sum(abs(x - y) for x, y in zip(a, b)) / len(a)


def _verify_mp4(
    ffprobe: str,
    ffmpeg: str,
    mp4: Path,
    min_frames: int,
    min_duration: float,
) -> dict:
    stream = _probe_stream(ffprobe, mp4)
    width = int(stream.get("width") or 0)
    height = int(stream.get("height") or 0)
    raw_frames = stream.get("nb_read_frames")
    raw_duration = stream.get("duration")

    if width <= 0 or height <= 0:
        raise RuntimeError(f"Invalid dimensions in {mp4}: {width}x{height}")
    if raw_frames in (None, "N/A"):
        raise RuntimeError(f"Missing nb_read_frames in {mp4}: {stream}")
    if raw_duration in (None, "N/A"):
        raise RuntimeError(f"Missing duration in {mp4}: {stream}")

    nb_read_frames = int(raw_frames)
    duration = float(raw_duration)
    if nb_read_frames < min_frames:
        raise RuntimeError(
            f"{mp4}: nb_read_frames={nb_read_frames} < min_frames={min_frames}"
        )
    if duration < min_duration:
        raise RuntimeError(
            f"{mp4}: duration={duration:.3f}s < min_duration={min_duration:.3f}s"
        )

    vf = "fps=2,scale=160:-1"
    raw = _decode_rgb24(ffmpeg, mp4, vf)
    frames = _split_frames(raw, width, height) if raw else []
    if len(frames) < 2:
        vf = "scale=160:-1"
        raw = _decode_rgb24(ffmpeg, mp4, vf)
        frames = _split_frames(raw, width, height) if raw else []
    if len(frames) < 2:
        raise RuntimeError(f"{mp4}: decoded only {len(frames)} frame(s); need >= 2")

    stats = [_frame_stats(frame) for frame in frames]
    non_black = sum(1 for mean, stddev in stats if mean > 12.0 and stddev > 8.0)
    max_delta = max(
        _mean_abs_delta(frames[i - 1], frames[i]) for i in range(1, len(frames))
    )

    if non_black < 2:
        raise RuntimeError(
            f"{mp4}: only {non_black} non-black frame(s) (need >= 2); "
            f"stats={[(round(m, 2), round(s, 2)) for m, s in stats]}"
        )
    if max_delta <= 0.5:
        raise RuntimeError(
            f"{mp4}: max_frame_delta={max_delta:.3f} <= 0.5 (video appears frozen)"
        )

    return {
        "file": str(mp4),
        "bytes": mp4.stat().st_size,
        "codec": stream.get("codec_name"),
        "width": width,
        "height": height,
        "nbReadFrames": nb_read_frames,
        "durationSec": round(duration, 3),
        "decodeFilter": vf,
        "decodedFrames": len(frames),
        "nonBlackFrames": non_black,
        "maxFrameDelta": round(max_delta, 3),
        "frameLumaStats": [
            {"mean": round(m, 2), "stddev": round(s, 2)} for m, s in stats
        ],
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output_dir", type=Path)
    parser.add_argument("--platform", required=True, choices=("android", "ios", "macos"))
    parser.add_argument("--min-frames", type=int, default=4)
    parser.add_argument("--min-duration", type=float, default=0.5)
    args = parser.parse_args()

    if not args.output_dir.is_dir():
        print(f"Recording output directory does not exist: {args.output_dir}", file=sys.stderr)
        return 1

    mp4_files = sorted(
        path for path in args.output_dir.rglob("*.mp4") if path.is_file()
    )
    non_empty = [path for path in mp4_files if path.stat().st_size > 0]
    if not non_empty:
        print(
            f"No non-empty .mp4 files found under {args.output_dir} "
            f"(found {len(mp4_files)} total).",
            file=sys.stderr,
        )
        return 1

    ffprobe = _require_tool("ffprobe")
    ffmpeg = _require_tool("ffmpeg")
    results = [
        _verify_mp4(ffprobe, ffmpeg, mp4, args.min_frames, args.min_duration)
        for mp4 in non_empty
    ]
    print(
        json.dumps(
            {
                "status": "passed",
                "platform": args.platform,
                "verifiedCount": len(results),
                "artifacts": results,
            },
            indent=2,
        )
    )
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as exc:
        print(f"Recording verification failed: {exc}", file=sys.stderr)
        raise SystemExit(1)
