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

  // Slowly-decaying auto-scale peaks for the network bars.
  property real upPeak: 100
  property real downPeak: 100

  // Top-N processes per metric: array of [name, displayString].
  property var topCpu: []
  property var topRam: []
  property var topGpu: []
  property var topVram: []
  property var topUp: []
  property var topDown: []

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

    topCpu = buildTop(obj.procCPU, "pct")
    topRam = buildTop(obj.procRAM, "mem")
    topGpu = buildTop(obj.procGPU, "pct")
    topVram = buildTop(obj.procVRAM, "mem")
    topUp = buildTop(obj.procUp, "net")
    topDown = buildTop(obj.procDown, "net")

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

    Metric {
      label: strings.t("ostats.up")
      valueText: root.upSpeed.num
      unit: root.upSpeed.unit
      unitWidest: "MB/s"
      showBar: false
      showTooltip: true
      reserveSample: "000.0"
      topProcs: root.topUp
      visible: root.upKbps >= 0
    }

    Metric {
      label: strings.t("ostats.down")
      valueText: root.downSpeed.num
      unit: root.downSpeed.unit
      unitWidest: "MB/s"
      showBar: false
      showTooltip: true
      reserveSample: "000.0"
      topProcs: root.topDown
      visible: root.downKbps >= 0
    }

    Metric {
      label: strings.t("ostats.cpu")
      unit: "%"
      valueText: root.formatPct(root.cpuPct)
      ratio: root.pctRatio(root.cpuPct)
      revealOnHover: true
      topProcs: root.topCpu
      visible: root.cpuPct >= 0
    }

    Metric {
      label: strings.t("ostats.ram")
      unit: "%"
      valueText: root.formatPct(root.memPct)
      ratio: root.pctRatio(root.memPct)
      revealOnHover: true
      topProcs: root.topRam
      visible: root.memPct >= 0
    }

    Metric {
      label: strings.t("ostats.gpu")
      unit: "%"
      valueText: root.formatPct(root.gpuPct)
      ratio: root.pctRatio(root.gpuPct)
      revealOnHover: true
      topProcs: root.topGpu
      visible: root.gpuPct >= 0
    }

    Metric {
      label: strings.t("ostats.vram")
      unit: "%"
      valueText: root.formatPct(root.vramPct)
      ratio: root.pctRatio(root.vramPct)
      revealOnHover: true
      topProcs: root.topVram
      visible: root.vramPct >= 0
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
    readonly property bool alarming: showBar && ratio >= 0.9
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
      if (tipHovered) tipDelay.restart()
      else {
        tipDelay.stop()
        tipOpen = false
      }
    }

    onTipOpenChanged: { if (tipOpen) tip.place() }

    Timer {
      id: tipDelay
      interval: 400
      onTriggered: if (metric.tipHovered) {
        metric.tipOpen = true
        tip.place()
      }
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

      onVisibleChanged: if (!visible) placed = false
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
    // column (and units align across rows) regardless of name lengths.
    readonly property real tipNameColumnWidth: {
      var w = Commons.Style.space(120)
      for (var i = 0; i < metric.topProcs.length; i++) {
        var nm = tipNameMetrics
        nm.text = metric.topProcs[i][0] + " (" + metric.topProcs[i][1] + ")"
        w = Math.max(w, nm.advanceWidth + Commons.Style.space(8))
      }
      return w
    }
    readonly property real tipValueColumnWidth: {
      var w = Commons.Style.space(28)
      for (var i = 0; i < metric.topProcs.length; i++) {
        var vm = tipValueMetrics
        vm.text = metric.topProcs[i][2]
        w = Math.max(w, vm.advanceWidth)
      }
      return w
    }
    TextMetrics { id: tipNameMetrics; font.family: root.fontFamily; font.pixelSize: Commons.Style.font.caption }
    TextMetrics { id: tipValueMetrics; font.family: root.fontFamily; font.pixelSize: Commons.Style.font.caption }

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
        alarming: metric.alarming
      }

      // Numeric cell (reserved width when reserveSample set; number unpadded).
      Text {
        anchors.verticalCenter: parent.verticalCenter
        visible: !metric.revealOnHover
        textFormat: Text.PlainText
        text: metric.valueText
        color: metric.alarming ? root.urgent : root.fg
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
    property bool alarming: false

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
        color: mini.alarming ? root.urgent : root.accent

        Behavior on height {
          NumberAnimation { duration: Commons.Style.duration(160); easing.type: Easing.OutCubic }
        }
      }
    }
  }
}
