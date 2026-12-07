import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// A cover from Octo, fetched through the helper into the local cache, with a
// glyph while it loads or when there is none. `url` skips the fetch.
BorderSurface {
  id: root

  property var octo: null
  property string coverId: ""
  property string url: ""
  property int fetchSize: 160
  property string glyph: "\u{F0387}"
  property color foreground: Commons.Color.foreground
  property bool round: false

  property string loaded: ""
  property string loadedFor: ""

  radius: round ? width / 2 : Style.spacing.labelGap
  color: Style.normalFillFor(foreground, Commons.Color.accent)
  borderSpec: Border.none()
  clip: true

  function load() {
    if (url !== "") { loaded = url; loadedFor = ""; return }
    var id = coverId
    if (id === loadedFor && loaded !== "") return
    loadedFor = id
    loaded = ""
    if (!id || !octo) return
    octo.cover(id, fetchSize, function(path) { if (root.loadedFor === id) root.loaded = path })
  }

  onCoverIdChanged: load()
  onUrlChanged: load()
  onOctoChanged: load()
  Component.onCompleted: load()

  SizedImage {
    id: art
    anchors.fill: parent
    crop: true
    url: root.loaded
    visible: root.loaded !== "" && status === Image.Ready
  }

  Text {
    anchors.centerIn: parent
    visible: !art.visible
    textFormat: Text.PlainText
    text: root.glyph
    color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.45)
    font.family: Style.font.family
    font.pixelSize: Math.max(Style.font.body, Math.round(root.height * 0.42))
  }
}
