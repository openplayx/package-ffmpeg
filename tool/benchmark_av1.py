#!/usr/bin/env python3
"""Development-only AV1 pilot. The application never launches FFmpeg.

Compare the shipped libaom bridge against a host FFmpeg with libsvtav1,
at the same requested bitrate. Report actual size, elapsed time and VMAF.
This small host pilot does not substitute for mobile/power/package benchmarks.
"""
import argparse
import ctypes
import json
from pathlib import Path
import platform
import re
import subprocess
import time


class Event(ctypes.Structure):
    _fields_ = [("state", ctypes.c_int32), ("error", ctypes.c_int32),
                ("processed", ctypes.c_int64), ("total", ctypes.c_int64),
                ("sequence", ctypes.c_int64)]


def bridge_job(library, plan):
    lib = ctypes.CDLL(str(Path(library).resolve()))
    lib.opx_media_job_create.argtypes = [ctypes.c_char_p, ctypes.POINTER(ctypes.c_void_p)]
    for name in ["start", "join", "destroy", "cancel"]:
        getattr(lib, "opx_media_job_" + name).argtypes = [ctypes.c_void_p]
    lib.opx_media_job_poll.argtypes = [ctypes.c_void_p, ctypes.POINTER(Event)]
    job = ctypes.c_void_p()
    code = lib.opx_media_job_create(json.dumps(plan).encode(), ctypes.byref(job))
    if code:
        raise RuntimeError(f"create: {code}")
    started = False
    try:
        code = lib.opx_media_job_start(job)
        if code:
            raise RuntimeError(f"start: {code}")
        started = True
        event = Event()
        while True:
            lib.opx_media_job_poll(job, ctypes.byref(event))
            if event.state in (4, 5, 6):
                break
            time.sleep(0.02)
        if event.state != 4:
            raise RuntimeError(f"job: {event.state}/{event.error}")
    finally:
        if started:
            lib.opx_media_job_cancel(job)
            lib.opx_media_job_join(job)
        lib.opx_media_job_destroy(job)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bridge", required=True)
    parser.add_argument("--input", required=True)
    parser.add_argument("--output-dir", required=True)
    parser.add_argument("--bitrate", type=int, default=300000)
    parser.add_argument("--seconds", type=int, default=4)
    args = parser.parse_args()
    out = Path(args.output_dir).resolve()
    out.mkdir(parents=True, exist_ok=True)
    source = str(Path(args.input).resolve())
    report = {"machine": platform.platform(), "requested_bitrate": args.bitrate,
              "seconds": args.seconds, "host_ffmpeg": subprocess.check_output(
                  ["ffmpeg", "-version"], text=True).splitlines()[0], "results": []}
    for encoder in ["libaom-av1", "libsvtav1"]:
        output = out / (encoder + ".mp4")
        if output.exists():
            raise FileExistsError(output)
        start = time.perf_counter()
        if encoder == "libaom-av1":
            bridge_job(args.bridge, {"operation": "transcode", "format": "mp4",
                "input": source, "output": str(output), "video_stream": 0,
                "video_mode": "encode", "video_codec": encoder,
                "video_bitrate": args.bitrate, "end_us": args.seconds * 1000000,
                "timeout_ms": 600000})
        else:
            subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-i", source,
                "-t", str(args.seconds), "-an", "-c:v", encoder, "-b:v", str(args.bitrate),
                "-preset", "6", "-svtav1-params", "lp=4", "-pix_fmt", "yuv420p",
                str(output)], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
        elapsed = time.perf_counter() - start
        log = subprocess.run(["ffmpeg", "-nostdin", "-i", str(output), "-i", source,
            "-t", str(args.seconds), "-lavfi",
            "[0:v]setpts=PTS-STARTPTS[d];[1:v]setpts=PTS-STARTPTS[r];[d][r]libvmaf",
            "-f", "null", "-"], capture_output=True, text=True, check=True).stderr
        match = re.search(r"VMAF score:\s*([\d.]+)", log)
        report["results"].append({"encoder": encoder, "elapsed_seconds": round(elapsed, 3),
            "bytes": output.stat().st_size, "vmaf": float(match.group(1)) if match else None,
            "preset": "bridge default, 4 threads" if encoder == "libaom-av1" else "6, lp=4"})
    (out / "report.json").write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
