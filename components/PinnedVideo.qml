import QtQuick
import Quickshell
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons

// The music video pinned to a corner of the screen, over every window, while
// the panel is closed or open. It follows the songs: each one's video plays
// as it starts, and the window hides for a song that has none. Its controls
// show on hover: the same as Now's, then the next corner and unpin. Made by
// Service.qml while a video is pinned, and gone once the music stops.
PanelWindow {
  id: win

  property var octo: null
  // top-left | top-right | bottom-right | bottom-left
  readonly property string corner: octo ? octo.videoCorner : "bottom-right"
  readonly property bool atTop: corner.indexOf("top") === 0
  readonly property bool atLeft: corner.indexOf("left") > 0
  readonly property real gap: Style.space(16)

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("../i18n") }

  screen: {
    var name = octo ? octo.videoScreen : ""
    var all = Quickshell.screens
    for (var i = 0; i < all.length; i++) if (all[i].name === name) return all[i]
    return all.length > 0 ? all[0] : null
  }

  WlrLayershell.layer: WlrLayer.Overlay
  WlrLayershell.namespace: "omarchy-octo-video"
  WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
  // Clear of the bar, and taking no room from the windows under it.
  exclusionMode: ExclusionMode.Normal
  exclusiveZone: 0

  anchors.top: atTop
  anchors.bottom: !atTop
  anchors.left: atLeft
  anchors.right: !atLeft
  margins.top: gap
  margins.bottom: gap
  margins.left: gap
  margins.right: gap

  implicitWidth: Math.round(Style.space(400))
  implicitHeight: Math.round(implicitWidth * 9 / 16)
  color: "transparent"
  // Hidden for a song with no video, or while videos are hidden; the pin holds.
  visible: vclip.ready && vclip.active

  Rectangle {
    anchors.fill: parent
    radius: Style.spacing.labelGap
    color: "black"
    border.width: 1
    border.color: Qt.rgba(1, 1, 1, 0.12)
    clip: true

    VideoClip {
      id: vclip
      anchors.fill: parent
      octo: win.octo
      active: !!win.octo && win.octo.videosEnabled && !win.octo.videoHidden
    }

    HoverHandler { id: hover }

    VideoTools {
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.bottom: parent.bottom
      clip: vclip
      tr: strings
      pinned: true
      hovered: hover.hovered
      onCornerRequested: win.octo.nextVideoCorner()
      onCloseRequested: win.octo.unpinVideo()
    }
  }
}
