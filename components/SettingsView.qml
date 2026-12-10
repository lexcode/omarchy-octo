import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "../OctoModel.js" as Model

// The panel's Settings, behind the gear in the tab row: music videos on or
// off, where they come from (downloaded, streamed, or both), their quality
// and how many stay on disk, songs' and podcast episodes'. Shown from the service's
// values (what is in effect); a change is handed to the panel, which writes
// it to the widget's entry in shell.json.
Item {
  id: root

  property var octo: null
  property var tr: null
  property color foreground: Commons.Color.foreground

  // values: the keys to change, as stored in shell.json.
  signal changeRequested(var values)

  function t(key) { return tr ? tr.t(key) : key }

  readonly property color muted: Qt.rgba(foreground.r, foreground.g, foreground.b, 0.62)
  readonly property bool videos: !!octo && octo.videosEnabled
  readonly property int quality: octo ? octo.videoHeight : 480
  readonly property int keep: octo ? octo.videoKeep : 60
  readonly property string source: octo ? octo.videoSource : "both"
  readonly property var sources: ["download", "both", "stream"]
  readonly property var heights: [360, 480, 720, 1080]
  readonly property int episodeKeep: octo ? octo.episodeVideoKeep : 1
  // A 480p video is about 10 MB; the size grows with the lines.
  readonly property real mbPerVideo: 10 * Math.pow(quality / 480, 1.6)
  // An hour-long episode's picture is about 170 MB at 480p.
  readonly property real mbPerEpisode: 170 * Math.pow(quality / 480, 1.6)

  // A count kept on disk, moved by `step` between `low` and `high`.
  component Stepper: Column {
    id: stepper
    property string label
    property string hint
    property int value
    property int step
    property int low
    property int high
    signal picked(int n)

    function move(n) {
      var next = Model.clamp(n, low, high)
      if (next !== value) picked(next)
    }

    width: parent.width
    spacing: Style.space(6)
    opacity: root.videos ? 1 : 0.45
    enabled: root.videos

    Text {
      textFormat: Text.PlainText
      text: stepper.label
      color: root.foreground
      font.family: Style.font.family
      font.pixelSize: Style.font.subtitle
    }
    Row {
      spacing: Style.space(6)
      Button {
        iconText: "\u{F0374}"
        tooltipText: "−" + stepper.step
        foreground: root.foreground
        bordered: true
        enabled: stepper.value > stepper.low
        onClicked: stepper.move(Math.ceil(stepper.value / stepper.step) * stepper.step - stepper.step)
      }
      Text {
        anchors.verticalCenter: parent.verticalCenter
        width: Style.space(44)
        horizontalAlignment: Text.AlignHCenter
        textFormat: Text.PlainText
        text: String(stepper.value)
        color: root.foreground
        font.family: Style.font.family
        font.pixelSize: Style.font.body
        font.bold: true
      }
      Button {
        iconText: "\u{F0415}"
        tooltipText: "+" + stepper.step
        foreground: root.foreground
        bordered: true
        enabled: stepper.value < stepper.high
        onClicked: stepper.move(Math.floor(stepper.value / stepper.step) * stepper.step + stepper.step)
      }
    }
    Text {
      width: parent.width
      wrapMode: Text.WordWrap
      textFormat: Text.PlainText
      text: stepper.hint
      color: root.muted
      font.family: Style.font.family
      font.pixelSize: Style.font.caption
    }
  }

  Flickable {
    anchors.fill: parent
    contentHeight: column.implicitHeight
    clip: true
    boundsBehavior: Flickable.StopAtBounds

    Column {
      id: column
      width: parent.width
      spacing: Style.space(14)

      Text {
        textFormat: Text.PlainText
        text: root.t("settings.videos")
        color: root.foreground
        font.family: Style.font.family
        font.pixelSize: Style.font.title
        font.bold: true
      }

      Toggle {
        width: parent.width
        label: root.t("settings.videosOn")
        description: root.t("settings.videosOnHint")
        checked: root.videos
        foreground: root.foreground
        onClicked: root.changeRequested({ videos: !root.videos })
      }

      // Where videos come from
      Column {
        width: parent.width
        spacing: Style.space(6)
        opacity: root.videos ? 1 : 0.45
        enabled: root.videos

        Text {
          textFormat: Text.PlainText
          text: root.t("settings.source")
          color: root.foreground
          font.family: Style.font.family
          font.pixelSize: Style.font.subtitle
        }
        Row {
          spacing: Style.space(4)
          Repeater {
            model: root.sources
            Button {
              required property var modelData
              text: root.t("settings.source." + modelData)
              selected: root.source === modelData
              foreground: root.foreground
              fontSize: Style.font.bodySmall
              onClicked: if (!selected) root.changeRequested({ videoSource: modelData })
            }
          }
        }
        Text {
          width: parent.width
          wrapMode: Text.WordWrap
          textFormat: Text.PlainText
          text: root.t("settings.source." + root.source + "Hint")
          color: root.muted
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
        }
      }

      // Quality
      Column {
        width: parent.width
        spacing: Style.space(6)
        opacity: root.videos ? 1 : 0.45
        enabled: root.videos

        Text {
          textFormat: Text.PlainText
          text: root.t("settings.quality")
          color: root.foreground
          font.family: Style.font.family
          font.pixelSize: Style.font.subtitle
        }
        Row {
          spacing: Style.space(4)
          Repeater {
            model: root.heights
            Button {
              required property var modelData
              text: modelData + "p"
              selected: root.quality === modelData
              foreground: root.foreground
              fontSize: Style.font.bodySmall
              onClicked: if (!selected) root.changeRequested({ videoHeight: modelData })
            }
          }
        }
        Text {
          width: parent.width
          wrapMode: Text.WordWrap
          textFormat: Text.PlainText
          text: root.t("settings.qualityHint")
          color: root.muted
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
        }
      }

      // Kept on disk: songs' videos, then episodes' (much bigger)
      Stepper {
        label: root.t("settings.keep")
        hint: root.t("settings.keepHint").arg(Commons.I18n.formatNumber(root.keep * root.mbPerVideo / 1000, 1))
        value: root.keep
        step: 10
        low: 10
        high: 500
        onPicked: n => root.changeRequested({ videoKeep: n })
      }
      Stepper {
        label: root.t("settings.episodeKeep")
        hint: root.t("settings.episodeKeepHint").arg(Commons.I18n.formatNumber(root.episodeKeep * root.mbPerEpisode / 1000, 1))
        value: root.episodeKeep
        step: 1
        low: 1
        high: 20
        onPicked: n => root.changeRequested({ episodeVideoKeep: n })
      }
    }
  }
}
