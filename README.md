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
  **hover** to reveal `NN %` in a tooltip. UP/DOWN show numeric value + unit.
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
- **CPU/RAM/GPU/VRAM**: vertical bar; hover → `NN %` tooltip.
- **↑ UP / ↓ DOWN**: total speed, ` B/s`/`KB/s`/`MB/s`, fixed-width cells; no bar.
- **1 s** update; configure `updateIntervalMs` (min 500, max 10000).
- Hide UP/DOWN with `showNetwork` (default `true`).

```bash
omarchy bar move copy0401.ostats --section right
omarchy bar set copy0401.ostats updateIntervalMs 1000 --json   # 1 s (default); 500 = min
omarchy bar set copy0401.ostats showNetwork false --json       # hide network speed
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
