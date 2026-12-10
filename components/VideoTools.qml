import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// The video's own controls, over its foot: another video, the video a half
// second back or ahead with how far it runs ahead of the song, the clip on
// YouTube; then pin (on Now) or move and close (when pinned). Shown on hover,
// and kept up while the clip may be out of step, so the nudge is easy to find.
Rectangle {
  id: root

  property var clip: null
  property var tr: null
  property bool hovered: false
  property bool pinned: false       // the pinned window's: corner and close, no pin

  signal pinRequested()
  signal cornerRequested()
  signal closeRequested()

  function t(key) { return tr ? tr.t(key) : key }

  readonly property bool flagged: !!clip && clip.unsure && !clip.nudged
  // A watched episode's picture and sound are one file: nothing to move.
  readonly property bool steady: !!clip && clip.episode

  height: tools.implicitHeight + Style.space(8)
  color: Qt.rgba(0, 0, 0, 0.62)
  opacity: hovered || flagged || (!!clip && clip.nudged) ? 1 : 0
  visible: opacity > 0
  Behavior on opacity { NumberAnimation { duration: 140 } }

  Row {
    id: tools
    anchors.verticalCenter: parent.verticalCenter
    anchors.left: parent.left
    anchors.leftMargin: Style.space(4)
    spacing: Style.space(2)

    Button {
      iconText: "\u{F0450}"
      tooltipText: root.t("video.another")
      foreground: "white"
      onClicked: root.clip.tryAgain()
    }
    Button {
      iconText: "\u{F0141}"
      visible: !root.steady
      tooltipText: root.t("video.back").arg(Commons.I18n.formatNumber(root.clip ? root.clip.nudgeStep : 0.5, 1))
                   + (root.pinned ? "" : " ([)")
      foreground: "white"
      onClicked: root.clip.nudge(-root.clip.nudgeStep)
    }
    Text {
      anchors.verticalCenter: parent.verticalCenter
      visible: !root.steady
      textFormat: Text.PlainText
      // Signed: + the clip runs ahead of the song, − behind.
      text: {
        var o = root.clip ? root.clip.offset : 0
        return (o > 0 ? "+" : o < 0 ? "−" : "") + Commons.I18n.formatNumber(Math.abs(o), 1) + " s"
      }
      color: root.flagged ? Commons.Color.accent : "white"
      font.family: Style.font.family
      font.pixelSize: Style.font.caption
    }
    Button {
      iconText: "\u{F0142}"
      visible: !root.steady
      tooltipText: root.t("video.ahead").arg(Commons.I18n.formatNumber(root.clip ? root.clip.nudgeStep : 0.5, 1))
                   + (root.pinned ? "" : " (])")
      foreground: "white"
      onClicked: root.clip.nudge(root.clip.nudgeStep)
    }
  }

  Text {
    anchors.verticalCenter: parent.verticalCenter
    anchors.left: tools.right
    anchors.right: ends.left
    anchors.leftMargin: Style.space(6)
    anchors.rightMargin: Style.space(4)
    textFormat: Text.PlainText
    text: root.flagged ? root.t("video.unsureHint")
          : root.clip && root.clip.info ? String(root.clip.info.channel || "") : ""
    color: Qt.rgba(1, 1, 1, 0.75)
    font.family: Style.font.family
    font.pixelSize: Style.font.caption
    elide: Text.ElideRight
  }

  Row {
    id: ends
    anchors.verticalCenter: parent.verticalCenter
    anchors.right: parent.right
    anchors.rightMargin: Style.space(4)
    spacing: Style.space(2)

    Button {
      iconText: "\u{F05C3}"
      tooltipText: root.t("video.youtube")
      foreground: "white"
      onClicked: root.clip.openOnYouTube()
    }
    Button {
      iconText: "\u{F0403}"
      tooltipText: root.t("video.pin")
      foreground: "white"
      visible: !root.pinned
      onClicked: root.pinRequested()
    }
    Button {
      iconText: "\u{F01BE}"
      tooltipText: root.t("video.corner")
      foreground: "white"
      visible: root.pinned
      onClicked: root.cornerRequested()
    }
    Button {
      iconText: "\u{F0156}"
      tooltipText: root.t("video.unpin")
      foreground: "white"
      visible: root.pinned
      onClicked: root.closeRequested()
    }
  }
}
