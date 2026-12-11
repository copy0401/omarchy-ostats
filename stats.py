#!/usr/bin/env python3
"""OStats collector: print one JSON line per interval on stdout.

Fields (null when a metric is not available on this machine):
  cpu        CPU utilization percent (all cores, delta since last sample)
  mem        RAM used percent (100 - MemAvailable/MemTotal)
  gpu        GPU utilization percent (first GPU found; NVIDIA / AMD / Intel)
  vram       VRAM used percent (null for Intel shared memory / unknown)
  up         total upload speed KB/s summed over all non-loopback interfaces
  down       total download speed KB/s summed over all non-loopback interfaces
  gpuVendor  "nvidia" | "amd" | "intel" | null

Usage: stats.py [interval_ms]
"""

import json
import os
import shutil
import subprocess
import sys
import time

PROC = "/proc"
SYS_DRM = "/sys/class/drm"

# Safety bounds: never let a single read block forever or return huge data.
SUBPROCESS_TIMEOUT = 2.0


def read_text(path, limit=65536):
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as fh:
            return fh.read(limit)
    except (OSError, ValueError):
        return None


def read_int(path):
    text = read_text(path, 4096)
    if text is None:
        return None
    try:
        return int(text.strip())
    except ValueError:
        return None


# ---------------------------------------------------------------- CPU

def cpu_sample():
    """Return (busy, total) jiffies summed over all CPUs."""
    text = read_text(os.path.join(PROC, "stat"))
    if not text:
        return None
    for line in text.splitlines():
        if line.startswith("cpu "):
            parts = line.split()
            try:
                nums = [int(x) for x in parts[1:]]
            except ValueError:
                return None
            if len(nums) < 4:
                return None
            # user nice system idle iowait irq softirq steal ...
            idle = nums[3] + (nums[4] if len(nums) > 4 else 0)
            total = sum(nums)
            return (total - idle, total)
    return None


# ---------------------------------------------------------------- MEM

def mem_percent():
    text = read_text(os.path.join(PROC, "meminfo"))
    if not text:
        return None
    total = None
    available = None
    for line in text.splitlines():
        if line.startswith("MemTotal:"):
            try:
                total = int(line.split()[1])
            except (IndexError, ValueError):
                return None
        elif line.startswith("MemAvailable:"):
            try:
                available = int(line.split()[1])
            except (IndexError, ValueError):
                available = None
        if total is not None and available is not None:
            break
    if not total or total <= 0:
        return None
    if available is None:
        # Fall back to MemFree if MemAvailable is missing (very old kernels).
        available = 0
        for line in text.splitlines():
            if line.startswith("MemFree:"):
                try:
                    available = int(line.split()[1])
                except (IndexError, ValueError):
                    available = 0
                break
    used = total - available
    pct = 100.0 * used / total
    return max(0.0, min(100.0, pct))


# ---------------------------------------------------------------- NET

def net_sample():
    """Return (rx_bytes, tx_bytes) summed over all non-loopback interfaces."""
    text = read_text(os.path.join(PROC, "net", "dev"))
    if not text:
        return None
    rx_total = 0
    tx_total = 0
    for line in text.splitlines()[2:]:
        if ":" not in line:
            continue
        name, rest = line.split(":", 1)
        name = name.strip()
        if name == "lo":
            continue
        fields = rest.split()
        if len(fields) < 9:
            continue
        try:
            rx_total += int(fields[0])
            tx_total += int(fields[8])
        except ValueError:
            continue
    return (rx_total, tx_total)


# ---------------------------------------------------------------- GPU

def _first_gpu_device():
    """Find the main GPU device dir under /sys/class/drm; return (vendor, path)."""
    try:
        cards = sorted(os.listdir(SYS_DRM))
    except OSError:
        return (None, None)
    best = None
    for card in cards:
        if not card.startswith("card") or "-" in card:
            continue
        dev = os.path.join(SYS_DRM, card, "device")
        vendor_text = read_text(os.path.join(dev, "vendor"), 4096)
        if vendor_text is None:
            continue
        vendor_id = vendor_text.strip().lower()
        if vendor_id == "0x10de":
            vendor = "nvidia"
        elif vendor_id == "0x1002":
            vendor = "amd"
        elif vendor_id == "0x8086":
            vendor = "intel"
        else:
            vendor = None
        # Prefer the GPU with the most dedicated VRAM, so a discrete card wins
        # over an integrated one that happens to sort first (card0).
        vram_total = read_int(os.path.join(dev, "mem_info_vram_total")) or 0
        if best is None or vram_total > best[0]:
            best = (vram_total, vendor, dev)
    if best is None:
        return (None, None)
    return (best[1], best[2])


def nvidia_gpu():
    """(gpu_pct, vram_pct) via nvidia-smi, first GPU; None when unavailable."""
    exe = shutil.which("nvidia-smi")
    if not exe:
        return None
    try:
        out = subprocess.run(
            [exe,
             "--query-gpu=utilization.gpu,memory.used,memory.total",
             "--format=csv,noheader,nounits"],
            capture_output=True, text=True, timeout=SUBPROCESS_TIMEOUT, check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    if out.returncode != 0:
        return None
    line = out.stdout.strip().splitlines()
    if not line:
        return None
    parts = [p.strip() for p in line[0].split(",")]
    if len(parts) < 3:
        return None
    try:
        gpu_pct = float(parts[0])
        used = float(parts[1])
        total = float(parts[2])
    except ValueError:
        return None
    vram_pct = (100.0 * used / total) if total > 0 else None
    return (max(0.0, min(100.0, gpu_pct)),
            None if vram_pct is None else max(0.0, min(100.0, vram_pct)))


def sysfs_gpu(dev):
    """AMD (amdgpu) / Intel (i915, xe) stats from sysfs; (gpu, vram)."""
    gpu_pct = None
    vram_pct = None
    # AMD amdgpu exposes busy percent; Intel generally does not.
    busy = read_int(os.path.join(dev, "gpu_busy_percent"))
    if busy is not None:
        gpu_pct = max(0, min(100, busy))
    # AMD VRAM; Intel uses shared system memory and has no mem_info_vram_*.
    used = read_int(os.path.join(dev, "mem_info_vram_used"))
    total = read_int(os.path.join(dev, "mem_info_vram_total"))
    if used is not None and total is not None and total > 0:
        vram_pct = max(0.0, min(100.0, 100.0 * used / total))
    return (gpu_pct, vram_pct)


def gpu_stats():
    """Return (vendor, gpu_pct, vram_pct); Nones when unknown."""
    # NVIDIA first: most reliable source when the driver is installed.
    nv = nvidia_gpu()
    if nv is not None:
        return ("nvidia", nv[0], nv[1])
    vendor, dev = _first_gpu_device()
    if dev is None:
        return (None, None, None)
    gpu_pct, vram_pct = sysfs_gpu(dev)
    return (vendor, gpu_pct, vram_pct)


# ---------------------------------------------------------------- LOOP

def main():
    try:
        interval_ms = int(sys.argv[1]) if len(sys.argv) > 1 else 1000
    except ValueError:
        interval_ms = 1000
    interval_ms = max(200, min(60000, interval_ms))
    interval = interval_ms / 1000.0

    prev_cpu = cpu_sample()
    prev_net = net_sample()
    prev_time = time.monotonic()

    while True:
        time.sleep(interval)

        now = time.monotonic()
        elapsed = max(1e-6, now - prev_time)

        # CPU delta
        cpu_pct = None
        cur_cpu = cpu_sample()
        if prev_cpu is not None and cur_cpu is not None:
            busy_delta = cur_cpu[0] - prev_cpu[0]
            total_delta = cur_cpu[1] - prev_cpu[1]
            if total_delta > 0:
                cpu_pct = max(0.0, min(100.0, 100.0 * busy_delta / total_delta))
        prev_cpu = cur_cpu

        # Network delta (KB/s = 1000 bytes/s, decimal kilobytes)
        up_kbps = None
        down_kbps = None
        cur_net = net_sample()
        if prev_net is not None and cur_net is not None:
            rx_delta = max(0, cur_net[0] - prev_net[0])
            tx_delta = max(0, cur_net[1] - prev_net[1])
            down_kbps = rx_delta / elapsed / 1000.0
            up_kbps = tx_delta / elapsed / 1000.0
        prev_net = cur_net
        prev_time = now

        gpu_vendor, gpu_pct, vram_pct = gpu_stats()

        record = {
            "cpu": cpu_pct,
            "mem": mem_percent(),
            "gpu": gpu_pct,
            "vram": vram_pct,
            "up": up_kbps,
            "down": down_kbps,
            "gpuVendor": gpu_vendor,
        }
        try:
            line = json.dumps(record, separators=(",", ":"))
        except (TypeError, ValueError):
            continue
        sys.stdout.write(line + "\n")
        sys.stdout.flush()


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        pass
    except BrokenPipeError:
        pass
