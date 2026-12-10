import QtQuick
import qs.Ui
import qs.Commons
import qs.Commons as Commons
import "OctoModel.js" as Model
import "components"

// Octo in the bar: a note and the song while something plays, here or in
// Octo Player; a pause sign while it is paused; Octo's octopus otherwise. Left or right click opens the panel,
// middle click plays or pauses, the wheel skips. All state lives in
// Service.qml; the panel is built on first open and dropped a while after
// it closes.
BarWidget {
  id: root
  moduleName: Model.PLUGIN_ID

  property var octo: null
  readonly property var track: octo ? octo.current : null
  readonly property bool playing: !!octo && octo.playing
  readonly property bool paused: !!octo && octo.paused
  readonly property bool hasMedia: !!octo && octo.hasMedia
  readonly property string title: track ? String(track.title || "") : ""
  readonly property string artist: track ? String(track.artist || "") : ""

  // The shell injects `bar` after the widget is built; these keep the first
  // bindings from reading through null.
  readonly property color barFg: bar ? bar.barForeground : Commons.Color.foreground
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  readonly property bool showTitle: setting("showTitle", true) !== false
  readonly property real maxLabelWidth: Math.max(60, Number(setting("maxLabelWidth", 200)) || 200)
  readonly property bool acceptsUnderFullscreen: true

  readonly property string iconMusic: "\u{F0387}"
  readonly property string iconPause: "\u{F03E4}"

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  function resolveService() {
    var found = bar && bar.shell && typeof bar.shell.serviceFor === "function" ? bar.shell.serviceFor(Model.PLUGIN_ID) : null
    if (found !== octo) octo = found
  }

  Timer {
    interval: 250
    repeat: true
    running: root.octo === null && root.bar !== null
    onTriggered: root.resolveService()
  }

  // ---- the panel -----------------------------------------------------------------
  // Bar.findPanelWidget (the hotkey's panel = "lexcode.octo") wants open,
  // close and opened on the widget itself.

  readonly property bool opened: panelLoader.item ? panelLoader.item.opened === true : false
  readonly property bool popoutSwitchClosing: panelLoader.item ? panelLoader.item.popoutSwitchClosing === true : false
  property bool panelWanted: false
  property bool openWhenLoaded: false
  property bool reportedOpen: false

  function open() {
    panelWanted = true
    if (panelLoader.item) panelLoader.item.open()
    else openWhenLoaded = true
  }

  function close() {
    openWhenLoaded = false
    if (panelLoader.item) panelLoader.item.close()
  }

  function toggle() { opened ? close() : open() }

  function closeForPopoutSwitch() {
    if (panelLoader.item) panelLoader.item.closeForPopoutSwitch()
  }

  function injectPanel() {
    var target = panelLoader.item
    if (!target) return
    target.bar = root.bar
    target.settings = root.settings
    target.anchorItem = root
    target.hostWidget = root
    target.octo = root.octo
  }

  function syncOpenReport() {
    if (!octo || opened === reportedOpen) return
    reportedOpen = opened
    octo.panelOpenChanged(opened)
  }

  onBarChanged: { resolveService(); injectPanel() }
  // The service is given no settings of its own: the video ones come from here.
  function pushSettings() { if (octo) octo.applySettings(settings) }

  onSettingsChanged: { injectPanel(); pushSettings() }
  onOctoChanged: { injectPanel(); pushSettings(); syncOpenReport() }
  onOpenedChanged: {
    if (opened) unloadTimer.stop()
    else unloadTimer.restart()
    syncOpenReport()
  }
  Component.onDestruction: if (reportedOpen && octo) octo.panelOpenChanged(false)

  Timer {
    id: unloadTimer
    interval: 60000
    onTriggered: {
      if (root.opened) return
      root.panelWanted = false
      Qt.callLater(gc)
    }
  }

  Loader {
    id: panelLoader
    active: root.panelWanted
    source: Qt.resolvedUrl("Panel.qml")
    visible: false
    onLoaded: {
      root.injectPanel()
      if (root.openWhenLoaded) {
        root.openWhenLoaded = false
        item.open()
      }
    }
  }

  // ---- in the bar ------------------------------------------------------------------

  implicitWidth: row.implicitWidth + Style.space(14)
  implicitHeight: barSize

  Row {
    id: row
    anchors.centerIn: parent
    spacing: Style.space(6)

    OctoLogo {
      anchors.verticalCenter: parent.verticalCenter
      visible: !root.playing && !root.paused
      height: Math.round(glyph.implicitHeight * 0.8)
      width: Math.round(height * implicitWidth / implicitHeight)
      color: root.barFg
    }

    Text {
      id: glyph
      textFormat: Text.PlainText
      anchors.verticalCenter: parent.verticalCenter
      visible: root.playing || root.paused
      text: root.playing ? root.iconMusic : root.iconPause
      property real dim: root.playing ? 1 : 1.5
      color: Qt.darker(root.barFg, dim)
      font.family: root.fontFamily
      font.pixelSize: Style.font.body
      Behavior on dim {
        enabled: !root.bar || root.bar.foregroundAnimationEnabled
        NumberAnimation { duration: Style.duration(160) }
      }
    }

    Item {
      id: scrollClip
      width: Math.min(root.maxLabelWidth, labelText.implicitWidth)
      height: glyph.height
      clip: true
      anchors.verticalCenter: parent.verticalCenter
      visible: root.showTitle && (root.playing || root.paused) && !root.vertical && root.title !== ""

      Text {
        id: labelText
        textFormat: Text.PlainText
        text: root.title + (root.artist ? "  ·  " + root.artist : "")
        color: root.barFg
        font.family: root.fontFamily
        font.pixelSize: Style.font.body
        anchors.verticalCenter: parent.verticalCenter

        property bool needsScroll: implicitWidth > scrollClip.width

        // Every frame of the scroll redraws the bar: only while playing and
        // actually on screen.
        NumberAnimation on x {
          running: labelText.needsScroll && scrollClip.visible && root.playing && root.visible
            && !!root.bar && !root.bar.barHidden && !root.underFullscreen && !root.bar.sessionLocked
            && !root.opened && !Style.reduceMotion
          onRunningChanged: if (!running) labelText.x = 0
          loops: Animation.Infinite
          duration: Style.duration(Math.max(6000, labelText.implicitWidth * 25))
          from: scrollClip.width
          to: -labelText.implicitWidth
          easing.type: Easing.Linear
        }
      }
    }
  }

  property real wheelRemainder: 0
  property real lastWheelAt: 0

  MouseArea {
    anchors.fill: parent
    hoverEnabled: true
    cursorShape: Qt.PointingHandCursor
    acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton

    onClicked: function(mouse) {
      if (mouse.button === Qt.MiddleButton && root.octo) root.octo.togglePause()
      else root.toggle()
    }
    onWheel: function(wheel) {
      if (!root.octo || !root.octo.canControl) return
      var now = Date.now()
      if (now - root.lastWheelAt < 250) return
      root.lastWheelAt = now
      if (wheel.angleDelta.y > 0) root.octo.previous()
      else if (wheel.angleDelta.y < 0) root.octo.next()
    }
    onEntered: if (root.bar && !root.opened) root.bar.showTooltip(root, root.tooltip())
    onExited: if (root.bar) root.bar.hideTooltip(root)
  }

  function tooltip() {
    if (!root.hasMedia) return strings.t("tooltip.idle")
    var line = Model.plain(root.title + (root.artist ? " — " + root.artist : ""))
    if (root.octo.source === "app") return strings.t("tooltip.app").arg(line).arg(Model.plain(root.octo.sourceName || "Octo"))
    if (root.octo.source === "remote") return strings.t("tooltip.remote").arg(line)
    return line
  }
}
