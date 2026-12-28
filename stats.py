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

Each metric can also carry a top-N list of the processes using it most:
  procCPU    [[name, percent-of-total], ...]   top5 CPU consumers (by delta)
  procRAM    [[name, MiB], ...]                top5 RAM consumers (VmRSS)
  procGPU    [[name, percent], ...]            top5 GPU consumers (drm-engine)
  procVRAM   [[name, MiB], ...]                top5 VRAM consumers (drm-vram)
  procUp     [[name, KB/s], ...]               top5 uploaders
  procDown   [[name, KB/s], ...]               top5 downloaders

Process names are the executable comm (e.g. "brave", "quickshell"). Entries
are capped (TOP_N) and sorted descending by usage. Sources deliberately avoid
external packages and are GPU-vendor agnostic:
  - CPU  : per-process /proc/<pid>/stat utime+stime delta
  - RAM  : /proc/<pid>/status VmRSS
  - GPU  : /proc/<pid>/fdinfo/<fd> drm-engine-gfx delta (amdgpu only)
  - VRAM : /proc/<pid>/fdinfo/<fd> drm-resident-vram (amdgpu only)
  - NET  : ss -etinp bytes_sent/bytes_received delta per socket inode
GPU/VRAM per-process data comes from the amdgpu fdinfo interface; NVIDIA and
Intel drivers do not expose per-process engine/vram residency this way, so on
those machines procGPU/procVRAM are simply empty.

Usage: stats.py [interval_ms]
"""

import json
import os
import re
import shutil
import subprocess
import sys
import time

PROC = "/proc"
SYS_DRM = "/sys/class/drm"
DEV_DRM = "/dev/dri"

# Safety bounds: never let a single read block forever or return huge data.
SUBPROCESS_TIMEOUT = 2.0
TOP_N = 5
HZ = 100  # jiffies per second (Linux SCHED_FREQ; os.sysconf SC_CLK_TCK)


def merge_rows(rows):
    """Aggregate raw [name, pid, value] entries by process name.

    Multiple processes sharing a comm (e.g. several brave renderers) collapse
    into one row summing their values; the reported pid is the one with the
    largest individual value. Returns sorted [[name, pid, value], ...] trimmed
    to TOP_N.
    """
    total = {}    # name -> sum of values
    best = {}     # name -> (pid, value) of the largest individual process
    for name, pid, value in rows:
        total[name] = total.get(name, 0.0) + value
        if name not in best or value > best[name][1]:
            best[name] = (pid, value)
    merged = [[name, best[name][0], total[name]] for name in total]
    merged.sort(key=lambda r: -r[2])
    return merged[:TOP_N]

# inode -> (up_total, down_total, pid) for network deltas
_net_prev = {}
# pid -> { fd: (gfx_ns, vram_kib) } for drm deltas
_drm_prev = {}
# pid -> (busy_jiffies, total_jiffies) for per-process cpu deltas
_cpu_prev = {}
_io_prev = None
_swap_tick = 0
_last_proc_swap = []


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


def pids():
    """Yield alive process pids; safest enumeration (skips kernel threads)."""
    try:
        entries = os.listdir(PROC)
    except OSError:
        return
    for e in entries:
        if e.isdigit():
            yield e


def prune_maps():
    """Drop state for pids/fds that no longer exist (keeps maps bounded)."""
    live = set(pids())
    for m in (_cpu_prev, _drm_prev):
        for pid in list(m):
            if pid not in live:
                del m[pid]


def proc_comm(pid):
    """Executable comm, e.g. 'brave'; from /proc/<pid>/comm."""
    c = read_text(os.path.join(PROC, pid, "comm"), 256)
    if c is None:
        return None
    return c.strip()[:32] or None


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
            idle = nums[3] + (nums[4] if len(nums) > 4 else 0)
            total = sum(nums)
            return (total - idle, total)
    return None


def proc_cpu_delta(pid, total_delta):
    """Percent of total CPU capacity this process used since last sample."""
    stat = read_text(os.path.join(PROC, pid, "stat"), 8192)
    if not stat:
        return None
    # The comm (in parens) may contain spaces; split on the last ')'.
    idx = stat.rfind(")")
    if idx < 0:
        return None
    rest = stat[idx + 1:].split()
    # rest[0]=state, rest[11]=utime, rest[12]=stime
    try:
        utime = int(rest[11])
        stime = int(rest[12])
    except (IndexError, ValueError):
        return None
    busy = utime + stime
    prev = _cpu_prev.get(pid)
    _cpu_prev[pid] = busy
    if prev is None or total_delta <= 0:
        return None
    delta = busy - prev
    if delta < 0:
        return None
    # delta jiffies / (total_delta jiffies) * 100 == % of total capacity
    return min(100.0, 100.0 * delta / total_delta)


def top_cpu(ncpu, total_delta):
    rows = []
    for pid in pids():
        pct = proc_cpu_delta(pid, total_delta)
        if pct is None or pct <= 0:
            continue
        name = proc_comm(pid)
        if not name:
            continue
        rows.append([name, pid, pct])
    return merge_rows(rows)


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


def proc_ram_mib(pid):
    status = read_text(os.path.join(PROC, pid, "status"), 65536)
    if not status:
        return None
    for line in status.splitlines():
        if line.startswith("VmRSS:"):
            try:
                kb = int(line.split()[1])
            except (IndexError, ValueError):
                return None
            return kb / 1024.0
    return None


def top_ram():
    rows = []
    for pid in pids():
        mib = proc_ram_mib(pid)
        if mib is None or mib <= 0:
            continue
        name = proc_comm(pid)
        if not name:
            continue
        rows.append([name, pid, mib])
    return merge_rows(rows)


# ---------------------------------------------------------------- DISK

def disk_stats():
    """Root-filesystem usage + list of all mounts.

    Returns (root_used_pct, root_total_kb, root_used_kb, root_free_kb, mounts)
    where mounts is [[mountpoint, used_pct], ...] for the tooltip. None when
    the root filesystem cannot be statted.
    """
    try:
        st = os.statvfs("/")
    except OSError:
        return None
    if not st.f_blocks:
        return None
    total = st.f_blocks * st.f_frsize
    free = st.f_bavail * st.f_frsize
    used = total - free
    pct = min(100.0, 100.0 * used / total) if total > 0 else 0.0

    mounts = []
    try:
        text = read_text(os.path.join(PROC, "mounts"), 65536)
    except Exception:
        text = None
    if text:
        seen = set()
        for line in text.splitlines():
            parts = line.split()
            if len(parts) < 3:
                continue
            dev, mount, fstype = parts[0], parts[1], parts[2]
            if mount in seen or mount not in ("/", "/home", "/boot", "/var", "/tmp"):
                continue
            seen.add(mount)
            try:
                ms = os.statvfs(mount)
            except OSError:
                continue
            if not ms.f_blocks:
                continue
            mtotal = ms.f_blocks * ms.f_frsize
            mfree = ms.f_bavail * ms.f_frsize
            mused = mtotal - mfree
            mpct = min(100.0, 100.0 * mused / mtotal) if mtotal > 0 else 0.0
            mounts.append([mount, mpct])
    return (pct, total // 1024, used // 1024, free // 1024, mounts)


# ---------------------------------------------------------------- DISK IO

def disk_io_sample():
    """Return (read_bytes, write_bytes) cumulative over physical disks.

    Physical block devices have a short name (sda, nvme0n1, vda...) with a
    whitespace-normalized row in /proc/diskstats; partition rows end in a digit.
    Only whole-disk rows that contain at least one letter are counted.
    """
    text = read_text(os.path.join(PROC, "diskstats"), 65536)
    if not text:
        return None
    r_bytes = 0
    w_bytes = 0
    for line in text.splitlines():
        fields = line.split()
        if len(fields) < 14:
            continue
        name = fields[2]
        # Whole-disk names are short and contain a letter (sdX, nvme0n1, vda).
        if len(name) > 12 or not any(c.isalpha() for c in name):
            continue
        try:
            rsect = int(fields[5])
            wsect = int(fields[9])
        except (IndexError, ValueError):
            continue
        r_bytes += rsect * 512
        w_bytes += wsect * 512
    return (r_bytes, w_bytes)


def disk_io_speed(elapsed):
    """(read_kbps, write_kbps) over the last interval; None when unavailable."""
    global _io_prev
    cur = disk_io_sample()
    if cur is None:
        return None
    prev = _io_prev
    _io_prev = cur
    if prev is None:
        return None
    rd = max(0, cur[0] - prev[0]) / elapsed / 1000.0
    wr = max(0, cur[1] - prev[1]) / elapsed / 1000.0
    return (rd, wr)


# ---------------------------------------------------------------- SWAP

def swap_stats():
    """(used_pct, used_kb, total_kb) from /proc/meminfo; None when no swap."""
    text = read_text(os.path.join(PROC, "meminfo"), 65536)
    if not text:
        return None
    total = None
    free = None
    for line in text.splitlines():
        if line.startswith("SwapTotal:"):
            try:
                total = int(line.split()[1])
            except (IndexError, ValueError):
                total = None
        elif line.startswith("SwapFree:"):
            try:
                free = int(line.split()[1])
            except (IndexError, ValueError):
                free = None
    if total is None or free is None:
        return None
    if total <= 0:
        return None
    used = max(0, total - free)
    pct = min(100.0, 100.0 * used / total)
    return (pct, used, total)


def proc_swap_kb(pid):
    """Swap Pss (kB) for one process from /proc/<pid>/smaps; None if unknown."""
    smaps = read_text(os.path.join(PROC, pid, "smaps"), 262144)
    if not smaps:
        return None
    total = 0
    for line in smaps.splitlines():
        if line.startswith("SwapPss:"):
            try:
                total += int(line.split()[1])
            except (IndexError, ValueError):
                pass
    return total


def top_swap():
    """Top-N processes by SwapPss; only the caller's own processes (root needed
    to read other users' smaps), so without root it is limited to own processes."""
    rows = []
    for pid in pids():
        kb = proc_swap_kb(pid)
        if kb is None or kb <= 0:
            continue
        name = proc_comm(pid)
        if not name:
            continue
        rows.append([name, pid, kb])
    return merge_rows(rows)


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


def _ss_output():
    exe = shutil.which("ss")
    if not exe:
        return None
    try:
        out = subprocess.run(
            [exe, "-etinp"],
            capture_output=True, text=True, timeout=SUBPROCESS_TIMEOUT, check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    if out.returncode != 0:
        return None
    return out.stdout


def top_net(elapsed):
    """Return (up_rows, down_rows) top-N uploaders/downloaders by KB/s.

    Per-process names come from `users:` which, without root, only reveals
    sockets owned by this process's user (child of the compositor). Sockets of
    other users appear but without a name/pid and are skipped.
    """
    out = _ss_output()
    if not out:
        return [], []
    current = {}  # inode -> (up_total, down_total, pid)
    for line in out.splitlines():
        pid = None
        up = down = ino = None
        for tok in line.split():
            if tok.startswith("ino:"):
                try:
                    ino = int(tok[4:])
                except ValueError:
                    ino = None
            elif tok.startswith("bytes_sent:"):
                try:
                    up = int(tok[11:])
                except ValueError:
                    up = None
            elif tok.startswith("bytes_received:"):
                try:
                    down = int(tok[15:])
                except ValueError:
                    down = None
            elif tok.startswith("users:") and "((" in tok:
                m = re.search(r"pid=(\d+)", tok)
                if m:
                    pid = m.group(1)
            if ino is not None and up is not None and down is not None and pid is not None:
                current[ino] = (up, down, pid)
                ino = up = down = pid = None
    # Reset tracking so closed sockets don't poison future deltas.
    global _net_prev
    prev = _net_prev
    _net_prev = {}
    acc_up = {}
    acc_down = {}
    for ino, (up_t, down_t, pid) in current.items():
        p = prev.get(ino)
        _net_prev[ino] = (up_t, down_t, pid)
        if p is None:
            continue
        up_delta = up_t - p[0]
        down_delta = down_t - p[1]
        if up_delta < 0 or down_delta < 0:
            continue
        kbps_up = up_delta / elapsed / 1000.0
        kbps_down = down_delta / elapsed / 1000.0
        name = proc_comm(pid)
        if not name:
            continue
        if kbps_up > 0:
            acc_up.setdefault(name, []).append([name, pid, kbps_up])
        if kbps_down > 0:
            acc_down.setdefault(name, []).append([name, pid, kbps_down])
    up_rows = merge_rows([e for v in acc_up.values() for e in v])
    down_rows = merge_rows([e for v in acc_down.values() for e in v])
    return up_rows, down_rows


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
    busy = read_int(os.path.join(dev, "gpu_busy_percent"))
    if busy is not None:
        gpu_pct = max(0, min(100, busy))
    used = read_int(os.path.join(dev, "mem_info_vram_used"))
    total = read_int(os.path.join(dev, "mem_info_vram_total"))
    if used is not None and total is not None and total > 0:
        vram_pct = max(0.0, min(100.0, 100.0 * used / total))
    return (gpu_pct, vram_pct)


def gpu_stats():
    """Return (vendor, gpu_pct, vram_pct); Nones when unknown."""
    nv = nvidia_gpu()
    if nv is not None:
        return ("nvidia", nv[0], nv[1])
    vendor, dev = _first_gpu_device()
    if dev is None:
        return (None, None, None)
    gpu_pct, vram_pct = sysfs_gpu(dev)
    return (vendor, gpu_pct, vram_pct)


def _drm_fds(pid):
    """Set of this pid's fds whose target is under /dev/dri (GPU clients)."""
    fds = set()
    try:
        names = os.listdir(os.path.join(PROC, pid, "fd"))
    except OSError:
        return fds
    for fd in names:
        if not fd.isdigit():
            continue
        try:
            target = os.readlink(os.path.join(PROC, pid, "fd", fd))
        except OSError:
            continue
        if target.startswith(DEV_DRM):
            fds.add(fd)
    return fds


def _drm_client(pid, fd):
    """(gfx_ns, vram_kib) for one drm fd; None if no engine data."""
    info = read_text(os.path.join(PROC, pid, "fdinfo", fd), 65536)
    if not info:
        return None
    gfx = None
    vram = None
    for line in info.splitlines():
        if line.startswith("drm-engine-gfx:"):
            try:
                gfx = int(line.split(":")[1])
            except (IndexError, ValueError):
                gfx = None
        elif line.startswith("drm-resident-vram:"):
            try:
                # "drm-resident-vram:\t255076 KiB"
                parts = line.split(":")
                vram = int(parts[1].split()[0])
            except (IndexError, ValueError):
                vram = None
    return (gfx, vram)


def top_drm():
    """(gpu_rows, vram_rows) top-N by drm-engine-gfx delta / drm-resident-vram.

    drm-engine-gfx / drm-resident-vram are exposed by amdgpu fdinfo; NVIDIA and
    Intel drivers do not provide these, so on those machines both lists are
    empty. GPU engines report a cumulative ns counter; deltas give per-process
    utilization over the sample window.
    """
    global _drm_prev
    prev = _drm_prev
    cur = {}
    acc_gfx = {}
    acc_vram = {}
    for pid in pids():
        fds = _drm_fds(pid)
        if not fds:
            continue
        per_fd = {}
        cur[pid] = per_fd
        prev_fds = prev.get(pid, {})
        total_vram = 0.0
        for fd in fds:
            cl = _drm_client(pid, fd)
            if cl is None:
                continue
            gfx, vram = cl
            per_fd[fd] = (gfx, vram)
            if vram is not None:
                total_vram += vram
            p = prev_fds.get(fd)
            if gfx is not None and p is not None and p[0] is not None:
                delta = gfx - p[0]
                if delta > 0:
                    acc_gfx[pid] = acc_gfx.get(pid, 0.0) + delta
        if total_vram > 0:
            acc_vram[pid] = acc_vram.get(pid, 0.0) + total_vram
    _drm_prev = cur

    gpu_rows = []
    vram_rows = []
    for pid, ns in acc_gfx.items():
        name = proc_comm(pid)
        if not name:
            continue
        gpu_rows.append([name, pid, ns])
    for pid, kib in acc_vram.items():
        name = proc_comm(pid)
        if not name:
            continue
        vram_rows.append([name, pid, kib / 1024.0])
    return merge_rows(gpu_rows), merge_rows(vram_rows)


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
    ncpu = os.cpu_count() or 1

    while True:
        time.sleep(interval)
        prune_maps()

        now = time.monotonic()
        elapsed = max(1e-6, now - prev_time)

        cpu_pct = None
        cur_cpu = cpu_sample()
        total_delta = None
        if prev_cpu is not None and cur_cpu is not None:
            busy_delta = cur_cpu[0] - prev_cpu[0]
            total_delta = cur_cpu[1] - prev_cpu[1]
            if total_delta > 0:
                cpu_pct = max(0.0, min(100.0, 100.0 * busy_delta / total_delta))
        prev_cpu = cur_cpu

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

        proc_up, proc_down = top_net(elapsed)
        proc_cpu = top_cpu(ncpu, total_delta) if total_delta else []
        proc_ram = top_ram()
        proc_gpu, proc_vram = top_drm() if gpu_vendor == "amd" else ([], [])

        # Disk / IO / Swap.
        ds = disk_stats()
        io = disk_io_speed(elapsed)
        sw = swap_stats()
        # Per-process swap reads /proc/<pid>/smaps, which is expensive; sample
        # it every 3rd tick instead of every tick (cached between samples).
        global _swap_tick, _last_proc_swap
        _swap_tick += 1
        if _swap_tick % 3 == 1:
            _last_proc_swap = top_swap()
        proc_swap = _last_proc_swap

        record = {
            "cpu": cpu_pct,
            "mem": mem_percent(),
            "gpu": gpu_pct,
            "vram": vram_pct,
            "up": up_kbps,
            "down": down_kbps,
            "gpuVendor": gpu_vendor,
            "procCPU": proc_cpu,
            "procRAM": proc_ram,
            "procGPU": proc_gpu,
            "procVRAM": proc_vram,
            "procUp": proc_up,
            "procDown": proc_down,
            "diskPct": ds[0] if ds else -1,
            "diskTotal": ds[1] if ds else -1,
            "diskUsed": ds[2] if ds else -1,
            "diskFree": ds[3] if ds else -1,
            "diskMounts": ds[4] if ds else [],
            "ioRead": io[0] if io else -1,
            "ioWrite": io[1] if io else -1,
            "swapPct": sw[0] if sw else -1,
            "swapUsed": sw[1] if sw else -1,
            "swapTotal": sw[2] if sw else -1,
            "procSwap": proc_swap,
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
