import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "../OctoModel.js" as Model

// Now's music video: the song's official clip above the player (VideoClip
// finds it and keeps it in step), its controls on hover (VideoTools), and a
// status line in its place while it is looked up, missing or pinned.
// Off in the settings, or hidden from Now, it takes no room at all; pinned,
// it plays in its own window (PinnedVideo) and this one steps aside.
Item {
  id: root

  property var octo: null
  property var tr: null
  property bool active: false
  property color foreground: Commons.Color.foreground
  // The most height the video may take, so the queue under it keeps room.
  property real maxVideoHeight: width * 9 / 16

  readonly property var track: octo ? octo.current : null
  // Off in the settings, or hidden for now from Now's button. A podcast
  // episode has one only once it is watched (or while its video downloads).
  readonly property bool episode: Model.isEpisode(track)
  readonly property bool fetching: episode && !!octo && octo.episodeVideoBusy === track.id
  readonly property bool watched: episode && track.video === true
  // Streamed, the picture plays in a window of its own (VideoWindow), not here.
  readonly property bool wanted: !!octo && octo.videosEnabled && !octo.videoHidden && octo.videoSource !== "stream"
                                 && (!episode || watched || fetching)
  readonly property bool pinned: !!octo && octo.videoPinned
  readonly property alias clip: vclip

  function t(key) { return tr ? tr.t(key) : key }

  // Full width at 16:9 when there is room; less, and the clip is cropped to a
  // strip; too little for a useful strip, and it is not shown.
  readonly property real videoHeight: {
    var h = Math.min(width * 9 / 16, maxVideoHeight)
    return h >= Style.space(72) ? Math.round(h) : 0
  }
  // The height the video wants at full width, so the panel can grow by it.
  readonly property real wantedHeight: vclip.ready && vclip.active ? Math.round(width * 9 / 16) : 0
  // Whether the video itself shows, at whatever height it has room for.
  readonly property bool showing: vclip.ready && vclip.active && videoHeight > 0
  // The status line takes the video's place; while the video shows, the cover,
  // title and artist under it already say what it is.
  height: !wanted ? 0 : showing ? videoHeight : statusRow.height
  visible: !!track && wanted

  function nudge(delta) { if (showing) vclip.nudge(delta) }

  Rectangle {
    id: frame
    width: parent.width
    height: root.videoHeight
    visible: root.showing
    radius: Style.spacing.labelGap
    color: "black"
    clip: true

    VideoClip {
      id: vclip
      anchors.fill: parent
      octo: root.octo
      active: root.active && root.wanted && !root.pinned && (!root.episode || root.watched)
    }

    HoverHandler { id: hover }

    VideoTools {
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.bottom: parent.bottom
      clip: vclip
      tr: root.tr
      hovered: hover.hovered
      onPinRequested: root.octo.pinVideo()
    }
  }

  // Instead of the video: what it is doing, and a way to try again or unpin.
  Item {
    id: statusRow
    anchors.bottom: parent.bottom
    width: parent.width
    height: Math.max(statusText.implicitHeight, action.visible ? action.height : 0)
    visible: !root.showing

    Text {
      id: statusText
      anchors.verticalCenter: parent.verticalCenter
      anchors.left: parent.left
      anchors.right: action.visible ? action.left : parent.right
      textFormat: Text.PlainText
      // Built in the binding, so it follows a change of language.
      text: {
        if (root.fetching) return root.t("video.downloading")
        if (root.pinned) return root.t("video.pinned")
        var i = vclip.info
        switch (vclip.phase) {
        case "looking": return root.t(!root.episode ? "video.looking" : root.track.source === "stream" ? "video.pictureLoading" : "video.loading")
        case "none": return root.t(i && i.exhausted ? "video.noneOther" : "video.none")
        case "failed": return root.t("video.failed").arg(vclip.failure)
        case "unplayable": return root.t("video.unplayable")
        case "found":
          if (!i) return ""                              // a new song is starting
          var key = i.sure < 0.3 ? "video.foundUnsure" : Math.abs(i.offset) >= 0.5 ? "video.foundLinedUp" : "video.found"
          var line = root.t(key).arg(i.title).arg(i.channel)
          // Only "lined up by %3 s" has a third value to fill.
          return key === "video.foundLinedUp" ? line.arg(Commons.I18n.formatNumber(Math.abs(i.offset), 1)) : line
        }
        return ""
      }
      color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.62)
      font.family: Style.font.family
      font.pixelSize: Style.font.caption
      elide: Text.ElideRight
    }

    Button {
      id: action
      anchors.verticalCenter: parent.verticalCenter
      anchors.right: parent.right
      visible: !root.fetching && (root.pinned || vclip.phase === "none" || vclip.phase === "failed" || vclip.phase === "unplayable")
      iconText: root.pinned ? "\u{F0404}" : "\u{F0450}"
      text: root.t(root.pinned ? "video.unpin" : vclip.phase === "failed" ? "video.retry" : "video.another")
      foreground: root.foreground
      fontSize: Style.font.caption
      onClicked: root.pinned ? root.octo.unpinVideo() : vclip.tryAgain()
    }
  }
}
