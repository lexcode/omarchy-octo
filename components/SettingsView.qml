import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "../OctoModel.js" as Model

// The panel's Settings, behind the gear in the tab row: music videos on or
// off, where they come from (downloaded, streamed, or both), their quality
// and how many stay on disk. Shown from the service's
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
  readonly property int keepStep: 10
  // A 480p video is about 10 MB; the size grows with the lines.
  readonly property real mbPerVideo: 10 * Math.pow(quality / 480, 1.6)

  function setKeep(n) {
    var next = Model.clamp(n, 10, 500)
    if (next !== keep) changeRequested({ videoKeep: next })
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

      // Kept on disk
      Column {
        width: parent.width
        spacing: Style.space(6)
        opacity: root.videos ? 1 : 0.45
        enabled: root.videos

        Text {
          textFormat: Text.PlainText
          text: root.t("settings.keep")
          color: root.foreground
          font.family: Style.font.family
          font.pixelSize: Style.font.subtitle
        }
        Row {
          spacing: Style.space(6)
          Button {
            iconText: "\u{F0374}"
            tooltipText: "−" + root.keepStep
            foreground: root.foreground
            bordered: true
            enabled: root.keep > 10
            onClicked: root.setKeep(Math.ceil(root.keep / root.keepStep) * root.keepStep - root.keepStep)
          }
          Text {
            anchors.verticalCenter: parent.verticalCenter
            width: Style.space(44)
            horizontalAlignment: Text.AlignHCenter
            textFormat: Text.PlainText
            text: String(root.keep)
            color: root.foreground
            font.family: Style.font.family
            font.pixelSize: Style.font.body
            font.bold: true
          }
          Button {
            iconText: "\u{F0415}"
            tooltipText: "+" + root.keepStep
            foreground: root.foreground
            bordered: true
            enabled: root.keep < 500
            onClicked: root.setKeep(Math.floor(root.keep / root.keepStep) * root.keepStep + root.keepStep)
          }
        }
        Text {
          width: parent.width
          wrapMode: Text.WordWrap
          textFormat: Text.PlainText
          text: root.t("settings.keepHint")
                .arg(Commons.I18n.formatNumber(root.keep * root.mbPerVideo / 1000, 1))
          color: root.muted
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
        }
      }
    }
  }
}
