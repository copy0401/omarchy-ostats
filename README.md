# OStats

![OStats preview](preview.png)

Compact Omarchy shell **bar-widget** (Quickshell/QML, inside `omarchy-shell`, no second process).

Shows, every second (configurable, 500 ms minimum):

- **CPU** usage %
- **RAM** usage %
- **GPU** usage %
- **VRAM** usage %
- **↑ UP** total upload speed
- **↓ DOWN** total download speed

- **Bars are vertical** progress bars. Percent metrics (CPU/RAM/GPU/VRAM) show **only the bar**;
  **hover** to reveal `NN %` **plus the top 5 processes** using that metric in a themed tooltip just below
  the bar (each row shows `name (pid)` and a right-aligned value). UP/DOWN also show a tooltip on hover
  listing the top 5 uploaders/downloaders.
- **Per-process usage** (tooltip top-5) sources, all built-in and vendor-agnostic:
  CPU `proc/<pid>/stat` delta, RAM `proc/<pid>/status` `VmRSS`, GPU/VRAM `proc/<pid>/fdinfo`
  (`amdgpu` only; empty on NVIDIA/Intel), network `ss -etinp` bytes delta (own-user processes only).
  Processes with the same name are merged into one row (pid of the biggest instance).
- **Network unit auto-switches**: ` B/s` / `KB/s` / `MB/s`; number unpadded; **reserved width**
  (`000.0` number cell + widest-unit cell) so B/s↔KB/s↔MB/s switches don't shift layout.
- **Network is summed over all non-loopback interfaces** (`/proc/net/dev`, delta).
- **GPU**: NVIDIA (`nvidia-smi`), AMD (`amdgpu` sysfs `gpu_busy_percent`, `mem_info_vram_*`),
  Intel (sysfs probe; usage/VRAM when exposed). Unknown metrics are hidden.
- **Safe**: `Text.PlainText`, helper output validated/bounded, no network downloads,
  no pipe-to-shell, no privileged commands, no `/tmp` PID files, no symlinks.
- **Themed**: `qs.Commons` (`Commons.Color`, `Style.*`), transparent-bar safe; **horizontal & vertical bars**.
- **i18n**: `qs.Commons.Translations`, `i18n/en.json`; falls back `en`.
- **Order**: UP/DOWN first (left), then CPU, RAM, GPU, VRAM.

## Requirements

- Omarchy 4.5 / 4.6+ shell (Quickshell), Qt 6.12
- `python3` on `PATH` (reads `/proc`, `/sys`; `nvidia-smi` optional for NVIDIA)
- Linux

## Install

```bash
omarchy plugin add https://github.com/<your-username>/<repo>.git --enable
# or local copy:
cp -r copy0401.ostats ~/.config/omarchy/plugins/copy0401.ostats
omarchy plugin enable copy0401.ostats
omarchy-shell shell rescanPlugins
```

Git repository layout (one plugin per repo, files at root):

```
manifest.json
OStats.qml
stats.py
i18n/en.json
README.md
LICENSE
```

## Usage

- Bar widget **OStats** (`copy0401.ostats`). Placement default `right`.
- **CPU/RAM/GPU/VRAM**: vertical bar; hover → `NN %` tooltip plus the **top 5 processes**
  (by that metric), each `name (pid)` with a right-aligned value (`%` / `MB`).
- **↑ UP / ↓ DOWN**: total speed, ` B/s`/`KB/s`/`MB/s`, fixed-width cells; no bar.
  Hover shows the **top 5 uploaders/downloaders** (`name (pid)` + `KB/s`/`MB/s`).
- **1 s** update; configure `updateIntervalMs` (min 500, max 10000).

> Per-process GPU/VRAM lists come from the kernel `amdgpu` fdinfo (`drm-engine-gfx`,
> `drm-resident-vram`) and are therefore **empty on NVIDIA/Intel** GPUs. Per-process
> network lists come from `ss -etinp` and only show **sockets owned by your own user**
> (revealing other users' processes requires root).

```bash
omarchy bar move copy0401.ostats --section right
omarchy bar set copy0401.ostats updateIntervalMs 1000 --json   # 1 s (default); 500 = min
omarchy plugin disable copy0401.ostats
```

## Dependencies

- `python3` (required)
- `nvidia-smi` (optional, NVIDIA GPU stats)
- no other external commands; reads `/proc/stat`, `/proc/meminfo`, `/proc/net/dev`, `/sys/class/drm`

## Removal

```bash
omarchy plugin remove copy0401.ostats
# or:
omarchy plugin disable copy0401.ostats
rm -rf ~/.config/omarchy/plugins/copy0401.ostats
omarchy-shell shell rescanPlugins
```

## Validation

```bash
omarchy plugin validate ~/.config/omarchy/plugins/copy0401.ostats
qmllint -I "$OMARCHY_PATH/shell" ~/.config/omarchy/plugins/copy0401.ostats/*.qml
omarchy-shell shell rescanPlugins && omarchy plugin list --json
```

## License

MIT — see `LICENSE`.
