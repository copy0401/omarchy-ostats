import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import qs.Commons as Commons
import qs.Ui

// OStats — compact bar widget.
//
// Shows CPU %, RAM %, GPU %, VRAM % and total network up/down speed
// (unit auto-switches B/s / KB/s / MB/s; summed over all non-loopback
// interfaces) as small progress bars, refreshed
// every `updateIntervalMs` (default 1000 ms = once per second; 500 ms practical
// minimum). Data comes from a local, bundled python3 helper (stats.py) run as
// a child process; its output is untrusted and validated before display.
//
// GPU support: NVIDIA (nvidia-smi), AMD (amdgpu sysfs gpu_busy_percent +
// mem_info_vram_*), Intel (sysfs probe; usage/VRAM reported when exposed).
// Metrics with no data on this machine are hidden.
BarWidget {
  id: root
  moduleName: "copy0401.ostats"

  // ---------------------------------------------------------------- theme
  readonly property color fg: bar ? bar.foreground : Commons.Color.foreground
  readonly property color accent: Commons.Color.accent
  readonly property color urgent: Commons.Color.urgent
  readonly property string fontFamily: bar ? bar.fontFamily : Commons.Style.font.family

  // ---------------------------------------------------------------- settings
  // 1 second = one update per second; 500 ms practical floor; clamp anything
  // a shell.json edit throws in.
  readonly property int updateIntervalMs: {
    var v = Number(setting("updateIntervalMs", 1000))
    if (!isFinite(v)) return 1000
    return Math.max(500, Math.min(10000, Math.round(v)))
  }

  // ---------------------------------------------------------------- state
  // Percent metrics use -1 for "unknown"; such metrics are hidden.
  readonly property bool showNetwork: setting("showNetwork", true) !== false

  property real cpuPct: -1
  property real memPct: -1
  property real gpuPct: -1
  property real vramPct: -1
  // Network speeds in KB/s; -1 unknown.
  property real upKbps: -1
  property real downKbps: -1
  readonly property var upSpeed: formatSpeed(upKbps)
  readonly property var downSpeed: formatSpeed(downKbps)
  property string gpuVendor: ""

  // Disk usage / IO / swap. -1 unknown; MB for sizes, KB/s for speeds.
  property real diskPct: -1
  property real diskTotalMB: -1
  property real diskUsedMB: -1
  property real diskFreeMB: -1
  property var diskMounts: []
  property real ioReadKbps: -1
  property real ioWriteKbps: -1
  readonly property var ioReadSpeed: formatSpeed(ioReadKbps)
  readonly property var ioWriteSpeed: formatSpeed(ioWriteKbps)
  property real swapPct: -1
  property real swapUsedMB: -1
  property real swapTotalMB: -1

  // Slowly-decaying auto-scale peaks for the network bars.
  property real upPeak: 100
  property real downPeak: 100

  // Top-N processes per metric: array of [name, pid, displayString].
  property var topCpu: []
  property var topRam: []
  property var topGpu: []
  property var topVram: []
  property var topUp: []
  property var topDown: []
  property var topSwap: []

  // ---------------------------------------------------------------- config
  // Which metrics are shown (toggled from the right-click settings panel).
  property bool showUp: setting("showUp", true)
  property bool showDown: setting("showDown", true)
  property bool showCpu: setting("showCpu", true)
  property bool showRam: setting("showRam", true)
  property bool showGpu: setting("showGpu", true)
  property bool showVram: setting("showVram", true)
  property bool showDisk: setting("showDisk", true)
  property bool showIo: setting("showIo", true)
  property bool showIoRead: setting("showIoRead", showIo)
  property bool showIoWrite: setting("showIoWrite", showIo)
  property bool showSwap: setting("showSwap", true)
  // Order index (lower = more left/up); settings panel reorders these.
  property int orderUp: setting("orderUp", 0)
  property int orderDown: setting("orderDown", 1)
  property int orderCpu: setting("orderCpu", 2)
  property int orderRam: setting("orderRam", 3)
  property int orderSwap: setting("orderSwap", 4)
  property int orderGpu: setting("orderGpu", 5)
  property int orderVram: setting("orderVram", 6)
  property int orderDisk: setting("orderDisk", 7)
  property int orderIoRead: setting("orderIoRead", 8)
  property int orderIoWrite: setting("orderIoWrite", 9)
  // Per-metric alert thresholds (%). warn < used < crit.
  property real cpuWarn: setting("cpuWarn", 70)
  property real cpuCrit: setting("cpuCrit", 90)
  property real ramWarn: setting("ramWarn", 80)
  property real ramCrit: setting("ramCrit", 95)
  property real gpuWarn: setting("gpuWarn", 70)
  property real gpuCrit: setting("gpuCrit", 90)
  property real vramWarn: setting("vramWarn", 80)
  property real vramCrit: setting("vramCrit", 95)
  property real diskWarn: setting("diskWarn", 90)
  property real diskCrit: setting("diskCrit", 97)
  property real swapWarn: setting("swapWarn", 80)
  property real swapCrit: setting("swapCrit", 95)

  // ---------------------------------------------------------------- metrics model
  // Raw metric descriptors; `orderedMetrics` sorts/filters them for the bar.
  readonly property var metricList: [
    { id: "up",   order: orderUp,   visible: showNetwork && showUp && upKbps >= 0,   label: strings.t("ostats.up"),   settingsLabel: "NET↑", unit: upSpeed.unit,   unitWidest: "MB/s", valueText: upSpeed.num, ratio: -1, showBar: false, revealOnHover: false, showTooltip: true, reserveSample: "000.0", top: topUp, warn: 0, crit: 0, details: [] },
    { id: "down", order: orderDown, visible: showNetwork && showDown && downKbps >= 0, label: strings.t("ostats.down"), settingsLabel: "NET↓", unit: downSpeed.unit, unitWidest: "MB/s", valueText: downSpeed.num, ratio: -1, showBar: false, revealOnHover: false, showTooltip: true, reserveSample: "000.0", top: topDown, warn: 0, crit: 0, details: [] },
    { id: "ioRead",  order: orderIoRead, visible: showIoRead && ioReadKbps >= 0, label: strings.t("ostats.ioR"), settingsLabel: "IO▲", unit: ioReadSpeed.unit, unitWidest: "MB/s", valueText: ioReadSpeed.num, ratio: -1, showBar: false, revealOnHover: false, showTooltip: true, reserveSample: "000.0", top: [], warn: 0, crit: 0, details: [] },
    { id: "ioWrite", order: orderIoWrite, visible: showIoWrite && ioWriteKbps >= 0, label: strings.t("ostats.ioW"), settingsLabel: "IO▼", unit: ioWriteSpeed.unit, unitWidest: "MB/s", valueText: ioWriteSpeed.num, ratio: -1, showBar: false, revealOnHover: false, showTooltip: true, reserveSample: "000.0", top: [], warn: 0, crit: 0, details: [] },
    { id: "cpu",  order: orderCpu,  visible: showCpu && cpuPct >= 0,  label: strings.t("ostats.cpu"),  unit: "%", unitWidest: "%", valueText: formatPct(cpuPct), ratio: pctRatio(cpuPct), showBar: true, revealOnHover: true, showTooltip: true, reserveSample: "", top: topCpu, warn: cpuWarn, crit: cpuCrit, details: [] },
    { id: "ram",  order: orderRam,  visible: showRam && memPct >= 0,  label: strings.t("ostats.ram"),  unit: "%", unitWidest: "%", valueText: formatPct(memPct), ratio: pctRatio(memPct), showBar: true, revealOnHover: true, showTooltip: true, reserveSample: "", top: topRam, warn: ramWarn, crit: ramCrit, details: [] },
    { id: "gpu",  order: orderGpu,  visible: showGpu && gpuPct >= 0,  label: strings.t("ostats.gpu"),  unit: "%", unitWidest: "%", valueText: formatPct(gpuPct), ratio: pctRatio(gpuPct), showBar: true, revealOnHover: true, showTooltip: true, reserveSample: "", top: topGpu, warn: gpuWarn, crit: gpuCrit, details: [] },
    { id: "vram", order: orderVram, visible: showVram && vramPct >= 0, label: strings.t("ostats.vram"), unit: "%", unitWidest: "%", valueText: formatPct(vramPct), ratio: pctRatio(vramPct), showBar: true, revealOnHover: true, showTooltip: true, reserveSample: "", top: topVram, warn: vramWarn, crit: vramCrit, details: [] },
    { id: "disk", order: orderDisk, visible: showDisk && diskPct >= 0, label: strings.t("ostats.hd"), unit: "%", unitWidest: "%", valueText: formatPct(diskPct), ratio: pctRatio(diskPct), showBar: true, revealOnHover: true, showTooltip: true, reserveSample: "", top: [], warn: diskWarn, crit: diskCrit, details: diskDetails() },
    { id: "swap", order: orderSwap, visible: showSwap && swapPct >= 0, label: strings.t("ostats.swp"), unit: "%", unitWidest: "%", valueText: formatPct(swapPct), ratio: pctRatio(swapPct), showBar: true, revealOnHover: true, showTooltip: true, reserveSample: "", top: topSwap, warn: swapWarn, crit: swapCrit, details: swapDetails() }
  ]

  readonly property var orderedMetrics: {
    var arr = []
    for (var i = 0; i < metricList.length; i++) {
      var m = metricList[i]
      if (m.visible) arr.push(m)
    }
    arr.sort(function(a, b) { return a.order - b.order })
    return arr
  }

  // Stable list of metric IDs in the configured order. Depends only on the
  // order settings (NOT on the once-a-second stat values), so the Repeater
  // below does not destroy/recreate its delegates on every stats update.
  // Recreating them also destroyed/recreated each metric's tooltip surface,
  // which made an open tooltip flash away every second.
  readonly property var orderedMetricIds: {
    var arr = [
      { id: "up", order: orderUp }, { id: "down", order: orderDown },
      { id: "ioRead", order: orderIoRead }, { id: "ioWrite", order: orderIoWrite },
      { id: "cpu", order: orderCpu }, { id: "ram", order: orderRam },
      { id: "gpu", order: orderGpu }, { id: "vram", order: orderVram },
      { id: "disk", order: orderDisk }, { id: "swap", order: orderSwap }
    ]
    arr.sort(function(a, b) { return a.order - b.order })
    var out = []
    for (var i = 0; i < arr.length; i++) out.push(arr[i].id)
    return out
  }

  // Items shown in the settings panel, in the same order as the bar
  // (sorted by the per-metric order index). Includes hidden metrics so they
  // can be toggled back on.
  readonly property var settingsItems: {
    var arr = []
    for (var i = 0; i < metricList.length; i++) arr.push(metricList[i])
    arr.sort(function(a, b) { return a.order - b.order })
    var out = []
    for (var j = 0; j < arr.length; j++) {
      var m = arr[j]
      out.push({ id: m.id, label: m.settingsLabel || m.label, visible: m.visible })
    }
    return out
  }

  // Detail lines shown in the disk tooltip: used/total + each mount.
  function diskDetails() {
    var d = []
    if (diskTotalMB >= 0 && diskUsedMB >= 0)
      d.push(strings.t("ostats.diskUsed") + " " + formatNum(diskUsedMB, true) + " / " + formatNum(diskTotalMB, true) + " MB")
    for (var i = 0; i < diskMounts.length; i++)
      d.push(diskMounts[i][0] + " " + diskMounts[i][1])
    return d
  }
  function swapDetails() {
    var d = []
    if (swapTotalMB >= 0 && swapUsedMB >= 0)
      d.push(strings.t("ostats.swapUsed") + " " + formatNum(swapUsedMB, true) + " / " + formatNum(swapTotalMB, true) + " MB")
    return d
  }

  // ---------------------------------------------------------------- settings panel
  property bool settingsOpen: false

  // Merge `values` into the widget's persisted shell.json entry (same pattern
  // as the built-in clock widget) so changes survive restart.
  function persistSettings(values) {
    var entry = { id: root.moduleName }
    for (var key in root.settings) if (key !== "id") entry[key] = root.settings[key]
    for (var k in values) entry[k] = values[k]
    root.settings = entry
    if (root.bar && root.bar.shell && typeof root.bar.shell.updateEntryInline === "function")
      root.bar.shell.updateEntryInline(root.moduleName, entry)
  }

  function setMetricVisible(id, on) {
    var key = (id === "ioRead") ? "showIoRead"
      : (id === "ioWrite") ? "showIoWrite" : ("show" + cap(id))
    persistSettings({ [key]: on })
  }
  function moveMetric(id, dir) {
    var orderKey = "order" + cap(id)
    var next = Math.max(0, Number(root[orderKey]) + dir)
    if (next !== Number(root[orderKey])) persistSettings({ [orderKey]: next })
  }
  function cap(s) { return s.charAt(0).toUpperCase() + s.slice(1) }

  // Reorder-arrow glyph for a settings row's up/down buttons.
  function reorderArrow(id, dir) { return dir < 0 ? "↑" : "↓" }

  // ---------------------------------------------------------------- helpers
  function clamp01(v) { return Math.max(0, Math.min(1, v)) }

  function pctRatio(p) { return p < 0 ? -1 : clamp01(p / 100.0) }

  function netRatio(v, peak) {
    if (v < 0) return -1
    return clamp01(v / Math.max(peak, 1))
  }

  function formatPct(p) {
    if (p < 0 || !isFinite(p)) return strings.t("ostats.unknown")
    return Commons.I18n.formatNumber(Math.round(p))
  }

  // Network speed formatting. Input is KB/s (1000 B/s per KB); output unit
  // auto-switches: B/s under 1 KB/s, KB/s under 1000 KB/s, MB/s at/above.
  // Number shown unpadded; one decimal under 100, integer at/above.
  function formatNum(n, decimalsUnder100) {
    var one = decimalsUnder100 !== false
    var r = n >= 100 ? Math.round(n) : Math.round(n * 10) / 10
    return Commons.I18n.formatNumber(r, (n >= 100 || !one) ? 0 : 1)
  }

  function formatSpeed(kbps) {
    if (kbps < 0 || !isFinite(kbps)) return { num: strings.t("ostats.unknown"), unit: "" }
    var bps = kbps * 1000.0
    if (bps < 1000) return { num: formatNum(bps, false), unit: " B/s" }  // B/s integer, leading space for reserved width
    if (kbps < 1000) return { num: formatNum(kbps, true), unit: "KB/s" }
    return { num: formatNum(kbps / 1000.0, true), unit: "MB/s" }
  }

  // Alert level for a percentage metric. 0 = normal, 1 = warn, 2 = crit.
  // Only percentage bars use thresholds; pure speed readouts never alert.
  function alertLevel(p, warn, crit) {
    if (p < 0 || !isFinite(p)) return 0
    if (p >= crit) return 2
    if (p >= warn) return 1
    return 0
  }

  // Interpolate between accent (level 0) and urgent (level 2). Level 1 is the
  // midpoint, so no new theme token is needed and it works in any theme.
  function alertColor(level, warnAmber) {
    if (level <= 0) return accent
    if (level >= 2) return urgent
    var t = warnAmber || 0.5
    var from = accent, to = urgent
    return Qt.rgba(from.r + (to.r - from.r) * t,
                   from.g + (to.g - from.g) * t,
                   from.b + (to.b - from.b) * t, 1.0)
  }

  // Build a display list from stats.py's top-N rows. Each row is
  // [name, pid, value] where `value` is a number whose meaning depends on `kind`:
  //   "pct"   percent    -> "12.3%"
  //   "mem"   MiB        -> "4563 MB"
  //   "net"   KB/s       -> "12.3 MB/s"
  // The process name is shown with its pid (the biggest instance of that name).
  function buildTop(rows, kind) {
    var out = []
    if (!rows || !Array.isArray(rows)) return out
    var n = Math.min(rows.length, 5)
    for (var i = 0; i < n; i++) {
      var row = rows[i]
      if (!row || row.length < 3) continue
      var name = String(row[0])
      var pid = String(row[1])
      var v = Number(row[2])
      if (!isFinite(v)) continue
      var val
      if (kind === "mem") val = Math.round(v) + " MB"
      else if (kind === "net") {
        var s = formatSpeed(v)
        val = s.num + " " + s.unit.trim()
      }
      else val = formatNum(v, true) + "%"
      out.push([name, pid, val])
    }
    return out
  }

  // Consume one JSON line from stats.py. Everything is untrusted:
  // bounded, type-checked, and anything malformed is dropped silently.
  function applyLine(line) {
    var text = String(line || "")
    if (text.length > 8192) return
    var obj = null
    try { obj = JSON.parse(text) } catch (e) { return }
    if (!obj || typeof obj !== "object" || Array.isArray(obj)) return

    function pct(v) {
      var n = Number(v)
      if (v === null || v === undefined || !isFinite(n)) return -1
      return Math.max(0, Math.min(100, n))
    }
    function speed(v) {
      var n = Number(v)
      if (v === null || v === undefined || !isFinite(n) || n < 0) return -1
      return Math.min(n, 1e12)
    }

    cpuPct = pct(obj.cpu)
    memPct = pct(obj.mem)
    gpuPct = pct(obj.gpu)
    vramPct = pct(obj.vram)
    upKbps = speed(obj.up)
    downKbps = speed(obj.down)

    // Whitelist vendor names; everything else is just hidden.
    var v = String(obj.gpuVendor || "")
    gpuVendor = (v === "nvidia" || v === "amd" || v === "intel") ? v : ""

    // Disk / IO / Swap. stats.py sends sizes in KB; convert to MB here.
    function mb(v) { var n = Number(v); return isFinite(n) && n >= 0 ? n / 1024.0 : -1 }

    diskPct = pct(obj.diskPct)
    diskTotalMB = mb(obj.diskTotal)
    diskUsedMB = mb(obj.diskUsed)
    diskFreeMB = mb(obj.diskFree)
    ioReadKbps = speed(obj.ioRead)
    ioWriteKbps = speed(obj.ioWrite)
    swapPct = pct(obj.swapPct)
    swapUsedMB = mb(obj.swapUsed)
    swapTotalMB = mb(obj.swapTotal)
    var mounts = []
    if (obj.diskMounts && Array.isArray(obj.diskMounts)) {
      for (var mi = 0; mi < obj.diskMounts.length; mi++) {
        var mr = obj.diskMounts[mi]
        if (mr && mr.length >= 2) mounts.push([String(mr[0]), formatPct(Number(mr[1]))])
      }
    }
    diskMounts = mounts

    topCpu = buildTop(obj.procCPU, "pct")
    topRam = buildTop(obj.procRAM, "mem")
    topGpu = buildTop(obj.procGPU, "pct")
    topVram = buildTop(obj.procVRAM, "mem")
    topUp = buildTop(obj.procUp, "net")
    topDown = buildTop(obj.procDown, "net")
    topSwap = buildTop(obj.procSwap, "mem")

    // Auto-scale peaks with slow decay for the network bars.
    if (upKbps >= 0) upPeak = Math.max(upKbps, upPeak * 0.985, 100)
    else upPeak = Math.max(upPeak * 0.985, 100)
    if (downKbps >= 0) downPeak = Math.max(downKbps, downPeak * 0.985, 100)
    else downPeak = Math.max(downPeak * 0.985, 100)
  }

  // ---------------------------------------------------------------- strings
  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  // ---------------------------------------------------------------- data source
  // Bundled local helper; never downloads anything. Interval in ms, argv only.
  readonly property string scriptPath: Qt.resolvedUrl("stats.py").toString().replace(/^file:\/\//, "")

  Process {
    id: proc
    command: ["python3", root.scriptPath, String(root.updateIntervalMs)]
    running: true
    stdout: SplitParser { onRead: function(line) { root.applyLine(line) } }
    // If the helper ever dies, bring it back shortly; never tight-loop.
    onExited: restartTimer.restart()
  }

  Timer {
    id: restartTimer
    interval: 2000
    repeat: false
    onTriggered: if (!proc.running) proc.running = true
  }

  // Restart the helper when the interval setting changes.
  onUpdateIntervalMsChanged: restartProc()

  function restartProc() {
    if (!proc) return            // fires before the child exists on load; proc starts correctly anyway
    proc.running = false
    restartTimer.interval = 50
    restartTimer.restart()
  }

  // ---------------------------------------------------------------- layout
  implicitWidth: row.implicitWidth
  // Fill the bar's full height and center the grid, so the widget sits
  // vertically centered regardless of bar size.
  implicitHeight: Math.max(row.implicitHeight, barSize)
  height: Math.max(implicitHeight, barSize)

  // Horizontal bar: metrics in a row. Vertical bar: metrics stacked.
  Grid {
    id: row
    columns: root.vertical ? 1 : 999
    verticalItemAlignment: Grid.AlignVCenter
    anchors.verticalCenter: parent.verticalCenter
    rowSpacing: Commons.Style.space(root.vertical ? 4 : 8)
    columnSpacing: Commons.Style.space(8)

    Repeater {
      id: metricRepeater
      model: root.orderedMetricIds
      delegate: Metric {
        readonly property string metricId: modelData
        // Live descriptor for this id. Re-evaluates whenever root.metricList
        // changes (every stats update), refreshing the displayed values in
        // place without rebuilding the delegate or its tooltip window.
        readonly property var desc: {
          for (var i = 0; i < root.metricList.length; i++)
            if (root.metricList[i].id === metricId) return root.metricList[i]
          return null
        }
        visible: desc ? desc.visible : false
        label: desc ? desc.label : ""
        unit: desc ? desc.unit : ""
        unitWidest: desc ? desc.unitWidest : ""
        valueText: desc ? desc.valueText : ""
        ratio: desc ? desc.ratio : -1
        showBar: desc ? desc.showBar : false
        revealOnHover: desc ? desc.revealOnHover : false
        showTooltip: desc ? desc.showTooltip : false
        reserveSample: desc ? desc.reserveSample : ""
        topProcs: desc ? desc.top : []
        warn: desc ? desc.warn : 90
        crit: desc ? desc.crit : 95
        tipDetails: desc ? desc.details : []
      }
    }
  }

  // ---------------------------------------------------------------- pieces

  // One metric: small label, vertical progress bar, numeric value (+optional unit).
  // Percent metrics (revealOnHover) show only the bar normally; the numeric
  // value appears on hover in a tooltip. Value-only metrics (network) reserve
  // fixed width (reserveSample, e.g. "000.0") so numbers never shift.
  component Metric: Item {
    id: metric
    property string label: ""
    property string valueText: ""
    property string unit: ""
    property real ratio: -1          // 0..1, -1 hides the bar
    property bool showBar: true      // false = value only, no bar
    property bool revealOnHover: false   // hide value until hovered
    property bool showTooltip: revealOnHover   // hover opens the tooltip
    property string reserveSample: ""    // reserve value-column width for this sample
    property string unitWidest: metric.unit   // widest possible unit for cell width
    property var topProcs: []                 // [[name, value], ...] top-N processes for this metric
    property real warn: 90                   // alert threshold (percent); > crit = crit
    property real crit: 95                   // crit threshold (percent)
    property var tipDetails: []              // extra tooltip lines (e.g. disk/swap info)
    readonly property int level: showBar && ratio >= 0 ? root.alertLevel(ratio * 100, warn, crit) : 0
    readonly property real reservedWidth: reserveSample !== "" ? Math.ceil(reserve.advanceWidth) : 0

    implicitWidth: inner.implicitWidth
    implicitHeight: inner.implicitHeight

    // Percent metrics reveal their value in a tooltip while hovered. It is a
    // tiny layer-shell surface of its own, so it can sit below the bar instead
    // of being clipped by it, and it takes no input: it never intercepts a
    // hover or a click meant for the bar beneath it.
    readonly property string tipText: metric.valueText + (metric.unit !== "" ? " " + metric.unit : "")
    readonly property bool tipHovered: metric.showTooltip && hover.containsMouse && metric.tipText !== ""
    property bool tipOpen: false

    onTipHoveredChanged: {
      if (tipHovered) {
        // On the metric: cancel any pending close and open after the delay.
        tipCloseTimer.stop()
        tipDelay.restart()
      } else {
        // Left the metric. Don't close instantly: percent metrics shift under a
        // stationary cursor every stats update (a network digit changing width
        // pushes the whole row), so containsMouse can flicker false for an
        // instant. Only close once the cursor has genuinely stayed away for the
        // full tipCloseTimer grace — content refreshes then never pop the
        // tooltip shut, the window just updates in place.
        tipDelay.stop()
        tipCloseTimer.restart()
      }
    }

    onTipOpenChanged: { if (tipOpen) tip.place(); else tipCloseTimer.stop() }

    Timer {
      id: tipDelay
      interval: 200
      onTriggered: if (metric.tipHovered) {
        metric.tipOpen = true
        tip.place()
      }
    }

    // Grace before dismissing. Re-armed every time the cursor leaves the metric,
    // and only closes if the cursor is STILL away when it fires. Kept at 1s so
    // the tooltip stays up through short hover flickers (the row shifting under
    // a stationary cursor on a stats update) but still closes promptly once the
    // cursor has genuinely been off the metric for 1s.
    Timer {
      id: tipCloseTimer
      interval: 1000
      onTriggered: if (!metric.tipHovered) metric.tipOpen = false
    }

    // The widget's width can change while the tooltip is up (network digits
    // move the slot), so keep it under the metric.
    Timer {
      interval: 150
      running: metric.tipOpen
      repeat: true
      onTriggered: tip.place()
    }

    PanelWindow {
      id: tip
      visible: metric.tipOpen && tip.placed
      screen: metric.QsWindow.window ? metric.QsWindow.window.screen : null
      color: "transparent"
      implicitWidth: tipBubble.implicitWidth
      implicitHeight: tipBubble.implicitHeight
      exclusionMode: ExclusionMode.Ignore
      focusable: false
      mask: Region {}
      WlrLayershell.layer: WlrLayer.Overlay
      WlrLayershell.namespace: "ostats-tooltip"
      WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

      anchors.top: tip.edge !== "bottom"
      anchors.bottom: tip.edge === "bottom"
      anchors.left: tip.edge !== "right"
      anchors.right: tip.edge === "right"
      margins.top: tip.topMargin
      margins.bottom: tip.bottomMargin
      margins.left: tip.leftMargin
      margins.right: tip.rightMargin

      property string edge: root.bar ? root.bar.position : "top"
      property real topMargin: 0
      property real bottomMargin: 0
      property real leftMargin: 0
      property real rightMargin: 0
      // Positioned before the surface maps, so it never flashes at 0,0.
      property bool placed: false

      onVisibleChanged: if (!visible && !metric.tipOpen) placed = false
      onImplicitWidthChanged: if (visible || metric.tipOpen) place()
      onImplicitHeightChanged: if (visible || metric.tipOpen) place()

      function place() {
        var win = metric.QsWindow.window
        if (!win || !win.screen) return
        var pos = tip.edge
        var localX = metric.width / 2 - tip.implicitWidth / 2
        var localY = metric.height + 6
        if (pos === "bottom") {
          localY = -tip.implicitHeight - 6
        } else if (pos === "left") {
          localX = metric.width + 6
          localY = metric.height / 2 - tip.implicitHeight / 2
        } else if (pos === "right") {
          localX = -tip.implicitWidth - 6
          localY = metric.height / 2 - tip.implicitHeight / 2
        }

        var point = win.contentItem.mapFromItem(metric, localX, localY)
        if (pos === "top" || pos === "bottom")
          point.x = Math.max(4, Math.min(point.x, win.width - tip.implicitWidth - 4))

        tip.leftMargin = Math.round(point.x)
        tip.rightMargin = Math.round(win.screen.width - point.x - tip.implicitWidth)
        tip.topMargin = Math.round(point.y)
        tip.bottomMargin = Math.round(win.screen.height - point.y - tip.implicitHeight)
        tip.placed = true
      }

      BorderSurface {
        anchors.fill: parent
        id: tipBubble
        color: Commons.Color.tooltip.background
        borderSpec: Commons.Border.surfaceSpec("tooltip", "border", Commons.Color.tooltip.border, 1)
        radius: Commons.Style.cornerRadius
        implicitWidth: tipColumn.implicitWidth + 20
        implicitHeight: tipColumn.implicitHeight + 14

        Column {
          id: tipColumn
          anchors.centerIn: parent
          spacing: Commons.Style.space(2)

          Text {
            id: tipLabel
            anchors.horizontalCenter: parent.horizontalCenter
            textFormat: Text.PlainText
            text: metric.tipText
            color: Commons.Color.tooltip.text
            font.family: root.fontFamily
            font.pixelSize: Commons.Style.font.body
            font.bold: true
          }

          // Extra detail lines (e.g. disk used/total, swap, mount list).
          Repeater {
            model: metric.tipDetails
            delegate: Text {
              anchors.horizontalCenter: parent.horizontalCenter
              textFormat: Text.PlainText
              text: modelData
              color: Commons.Color.tooltip.text
              opacity: 0.7
              font.family: root.fontFamily
              font.pixelSize: Commons.Style.font.caption
            }
          }

          // Top-N processes using this metric, when available.
          Repeater {
            id: tipRepeater
            model: metric.topProcs
            delegate: Row {
              spacing: Commons.Style.space(8)
              Text {
                text: modelData[0] + " (" + modelData[1] + ")"
                color: Commons.Color.tooltip.text
                opacity: 0.75
                font.family: root.fontFamily
                font.pixelSize: Commons.Style.font.caption
                elide: Text.ElideRight
                width: tipNameColumnWidth
              }
              Text {
                text: modelData[2]
                color: Commons.Color.tooltip.text
                font.family: root.fontFamily
                font.pixelSize: Commons.Style.font.caption
                horizontalAlignment: Text.AlignRight
                width: tipValueColumnWidth
              }
            }
          }
        }
      }
    }

    // Reserved column widths for the process list, so values line up in one
    // column (and units align across rows) regardless of name lengths. Fixed
    // widths (values right-align, names elide) avoid any TextMetrics mutation,
    // which previously caused a binding-loop WARN spam.
    property real tipNameColumnWidth: Commons.Style.space(140)
    property real tipValueColumnWidth: Commons.Style.space(72)

    // Hover sensor; doesn't block clicks or other interaction.
    // NOTE: anchors inside a Row break it — keep this on the outer Item.
    MouseArea {
      id: hover
      anchors.fill: parent
      hoverEnabled: true
      acceptedButtons: Qt.NoButton
    }

    // Measuring only — never rendered. Reserves column width; actual value
    // is shown unpadded (no leading zeros).
    TextMetrics {
      id: reserve
      font.family: root.fontFamily
      font.pixelSize: Commons.Style.font.bodySmall
      text: metric.reserveSample
    }

    // Measures the numeric part; used as width when not reserving.
    TextMetrics {
      id: valueMetrics
      font.family: root.fontFamily
      font.pixelSize: Commons.Style.font.bodySmall
      text: metric.valueText
    }

    // Reserves unit-cell width at the widest unit (e.g. "MB/s"/"KB/s")
    // so B/s <-> KB/s <-> MB/s switches don't shift left/right.
    TextMetrics {
      id: unitMetrics
      font.family: root.fontFamily
      font.pixelSize: Commons.Style.font.bodySmall
      text: metric.unitWidest
    }

    Row {
      id: inner
      anchors.fill: parent
      spacing: Commons.Style.space(4)

      Text {
        anchors.verticalCenter: parent.verticalCenter
        textFormat: Text.PlainText
        text: metric.label
        color: root.fg
        opacity: 0.7
        font.family: root.fontFamily
        font.pixelSize: Commons.Style.font.caption
      }

      MiniBar {
        anchors.verticalCenter: parent.verticalCenter
        visible: metric.showBar && ratio >= 0
        ratio: metric.ratio
        fill: root.alertColor(metric.level)
      }

      // Numeric cell (reserved width when reserveSample set; number unpadded).
      Text {
        anchors.verticalCenter: parent.verticalCenter
        visible: !metric.revealOnHover
        textFormat: Text.PlainText
        text: metric.valueText
        color: metric.level >= 2 ? root.urgent : root.fg
        font.family: root.fontFamily
        font.pixelSize: Commons.Style.font.bodySmall
        horizontalAlignment: Text.AlignRight
        width: metric.reservedWidth > 0 ? metric.reservedWidth : Math.ceil(valueMetrics.advanceWidth)
      }

      // Unit cell (e.g. %, B/s, KB/s, MB/s); separate so unit changes
      // don't shift the numeric cell; cell reserved at widest unit.
      Text {
        anchors.verticalCenter: parent.verticalCenter
        visible: !metric.revealOnHover && metric.unit !== ""
        textFormat: Text.PlainText
        text: metric.unit
        color: root.fg
        font.family: root.fontFamily
        font.pixelSize: Commons.Style.font.bodySmall
        width: Math.ceil(unitMetrics.advanceWidth)
      }
    }
  }

  // Small vertical progress bar, filled from the bottom.
  component MiniBar: Item {
    id: mini
    property real ratio: -1
    property color fill: root.accent

    implicitWidth: Math.max(3, Commons.Style.space(4))
    implicitHeight: Commons.Style.space(14)

    Rectangle {
      id: track
      anchors.fill: parent
      radius: width / 2
      color: Commons.Util.alpha(root.fg, 0.18)

      Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: track.height * root.clamp01(mini.ratio < 0 ? 0 : mini.ratio)
        radius: track.radius
        color: mini.fill

        Behavior on height {
          NumberAnimation { duration: Commons.Style.duration(160); easing.type: Easing.OutCubic }
        }
      }
    }
  }

  // Right-click anywhere on the widget opens/closes the settings panel.
  // The panel appears just below-right of the cursor, where the user clicked.
  property real settingsAnchorX: 0
  property real settingsAnchorY: 0
  MouseArea {
    anchors.fill: parent
    acceptedButtons: Qt.RightButton
    onClicked: {
      try {
        var scene = root.mapToScene(mouse.x, mouse.y)
        if (scene) { root.settingsAnchorX = scene.x; root.settingsAnchorY = scene.y }
      } catch (e) { }
      root.settingsOpen = !root.settingsOpen
    }
  }

  // Settings panel: toggle which metrics show and reorder them. It is a small
  // focusable layer window (unlike the hover tooltip), positioned at the bar
  // edge. Uses the same PanelWindow + margins pattern as the tooltip, which
  // maps reliably.
  PanelWindow {
    id: settingsWindow
    visible: root.settingsOpen
    screen: root.QsWindow.window ? root.QsWindow.window.screen : null
    color: "transparent"
    // Window sizes to the card; the card anchors.fill's the window and also
    // sizes to its own content column (implicitWidth). The binding-loop WARN
    // spam was fixed in the Metric delegate by making the tip column widths
    // fixed constants instead of TextMetrics-backed bindings.
    implicitWidth: settingsCard.implicitWidth
    implicitHeight: settingsCard.implicitHeight
    exclusionMode: ExclusionMode.Ignore
    focusable: true
    // Capture clicks over the card so its checkbox/reorder controls work;
    // unlike the click-through hover tooltip, this is an interactive panel.
    mask: Region { item: settingsCard }
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.namespace: "ostats-settings"
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive

    anchors.top: settingsEdge !== "bottom"
    anchors.bottom: settingsEdge === "bottom"
    anchors.left: settingsEdge !== "right"
    anchors.right: settingsEdge === "right"
    margins.top: settingsTopMargin
    margins.bottom: settingsBottomMargin
    margins.left: settingsLeftMargin
    margins.right: settingsRightMargin

    property string settingsEdge: root.bar ? root.bar.position : "top"
    property real settingsTopMargin: 0
    property real settingsBottomMargin: 0
    property real settingsLeftMargin: 0
    property real settingsRightMargin: 0

    onVisibleChanged: if (visible) Qt.callLater(placeSettings)

    function placeSettings() {
      var win = root.QsWindow.window
      if (!win || !win.screen) return
      // Position below the widget on the bar, centered on its slot. Map the
      // widget's midpoint through the bar window (which spans the screen) the
      // same way the tooltip does, so the panel lands under the widget.
      var mid = win.contentItem.mapFromItem(root, root.width / 2, root.height)
      var px = mid.x - settingsWindow.implicitWidth / 2
      var py = mid.y + 6
      px = Math.max(4, Math.min(px, win.screen.width - settingsWindow.implicitWidth - 4))
      py = Math.max(4, Math.min(py, win.screen.height - settingsWindow.implicitHeight - 4))
      settingsWindow.settingsLeftMargin = Math.round(px)
      settingsWindow.settingsRightMargin = Math.round(win.screen.width - px - settingsWindow.implicitWidth)
      settingsWindow.settingsTopMargin = Math.round(py)
      settingsWindow.settingsBottomMargin = Math.round(win.screen.height - py - settingsWindow.implicitHeight)
    }

    BorderSurface {
      id: settingsCard
      anchors.fill: parent
      color: Commons.Color.tooltip.background
      borderSpec: Commons.Border.surfaceSpec("tooltip", "border", Commons.Color.tooltip.border, 1)
      radius: Commons.Style.cornerRadius
      implicitWidth: settingsColumn.implicitWidth + 20
      implicitHeight: settingsColumn.implicitHeight + 14

      Column {
        id: settingsColumn
        anchors.centerIn: parent
        spacing: Commons.Style.space(2)

        // Title row with a close button at the top-right.
        Row {
          spacing: Commons.Style.space(24)
          Text {
            text: strings.t("ostats.settings")
            color: Commons.Color.tooltip.text
            font.family: root.fontFamily
            font.pixelSize: Commons.Style.font.body
            font.bold: true
          }
          Text {
            anchors.verticalCenter: parent.verticalCenter
            text: "✕"
            color: Commons.Color.tooltip.text
            opacity: 0.7
            font.family: root.fontFamily
            font.pixelSize: Commons.Style.font.body
            MouseArea {
              anchors.fill: parent
              onClicked: root.settingsOpen = false
            }
          }
        }

        // One row per metric: checkbox to show/hide + up/down reorder.
        Repeater {
          model: root.settingsItems
          delegate: Row {
            spacing: Commons.Style.space(8)
            Text {
              width: Commons.Style.space(20)
              font.family: root.fontFamily
              font.pixelSize: Commons.Style.font.bodySmall
              text: modelData.label
              color: Commons.Color.tooltip.text
            }
            // Toggle whether this metric shows.
            Text {
              width: Commons.Style.space(22)
              font.family: root.fontFamily
              font.pixelSize: Commons.Style.font.bodySmall
              text: modelData.visible ? "✓" : "✗"
              color: modelData.visible ? Commons.Color.tooltip.text : Commons.Util.alpha(Commons.Color.tooltip.text, 0.4)
              MouseArea {
                anchors.fill: parent
                onClicked: root.setMetricVisible(modelData.id, !modelData.visible)
              }
            }
            // up / down reorder buttons.
            Text {
              width: Commons.Style.space(34)
              font.family: root.fontFamily
              font.pixelSize: Commons.Style.font.bodySmall
              text: root.reorderArrow(modelData.id, -1)
              color: Commons.Color.tooltip.text
              MouseArea {
                anchors.fill: parent
                onClicked: root.moveMetric(modelData.id, -1)
              }
            }
            Text {
              width: Commons.Style.space(34)
              font.family: root.fontFamily
              font.pixelSize: Commons.Style.font.bodySmall
              text: root.reorderArrow(modelData.id, 1)
              color: Commons.Color.tooltip.text
              MouseArea {
                anchors.fill: parent
                onClicked: root.moveMetric(modelData.id, 1)
              }
            }
          }
        }
      }
    }
  }
}
