import QtQuick
import QtMultimedia
import qs.Commons
import qs.Commons as Commons

// The song's own music video from YouTube, muted, kept in step
// with the audio (mpv or Octo Player). The backend's "video" command finds the
// official clip, downloads it, and says how far the clip runs ahead of the
// album track (`offset`, in seconds), since clips often have a longer intro.
Item {
  id: root

  property var octo: null
  property var tr: null
  property bool active: false
  property color foreground: Commons.Color.foreground
  // The most height the video may take, so the queue under it keeps room.
  property real maxVideoHeight: width * 9 / 16

  readonly property var track: octo ? octo.current : null
  readonly property string trackKey: track ? String(track.artist || "") + "\u001f" + String(track.title || "") : ""
  readonly property int trackLength: Math.round(octo && octo.duration > 0 ? octo.duration
                                                : track && track.duration > 0 ? track.duration : 0)

  property var info: null           // backend result for infoFor
  property string infoFor: ""
  property bool loading: false
  property string phase: ""        // looking | none | found | failed | unplayable
  property string failure: ""

  function t(key) { return tr ? tr.t(key) : key }

  readonly property bool ready: !!info && info.found && !!info.path
                                && player.mediaStatus !== MediaPlayer.InvalidMedia
  readonly property real offset: info && info.found ? Number(info.offset || 0) : 0
  // How far apart audio and video may drift before the video is moved back.
  readonly property real tolerance: 0.6

  // Full width at 16:9 when there is room; less, and the clip is cropped to a
  // strip; too little for a useful strip, and it is not shown.
  readonly property real videoHeight: {
    var h = Math.min(width * 9 / 16, maxVideoHeight)
    return h >= Style.space(72) ? Math.round(h) : 0
  }
  // The height the video wants at full width, so the panel can grow by it.
  readonly property real wantedHeight: ready && active ? Math.round(width * 9 / 16) : 0
  // Whether the video itself shows, at whatever height it has room for.
  readonly property bool showing: ready && active && videoHeight > 0
  // The status line takes the video's place; while the video shows, the cover,
  // title and artist under it already say what it is.
  height: showing ? videoHeight : statusText.implicitHeight
  visible: !!track

  function load() {
    // Wait for the length: it tells the backend how the clip may differ.
    if (!active || !octo || !track || !trackKey || trackKey === infoFor || trackLength <= 0) return
    var key = trackKey
    infoFor = key
    info = null
    player.stop()
    player.source = ""
    loading = true
    failure = ""
    phase = "looking"
    octo.request("video", { artist: track.artist || "", title: track.title || "", id: track.id || "",
                            duration: trackLength },
      function(ok, r, err) {
        if (root.infoFor !== key) return
        root.loading = false
        if (!ok) { root.failure = String(err || ""); root.phase = "failed"; return }
        root.info = r
        root.phase = r.found ? "found" : "none"
        if (r.found) player.source = "file://" + r.path
      })
  }

  onTrackKeyChanged: load()
  onTrackLengthChanged: load()
  onActiveChanged: { load(); follow() }
  Connections {
    target: root.octo
    function onPositionChanged() { root.sync(false) }
    function onPlayingChanged() { root.follow() }
  }

  // Where the clip should be for where the song is, in seconds.
  function clipTime() { return octo.position + offset }

  function follow() {
    if (!ready) return
    if (active && octo.playing && clipTime() >= 0) { sync(true); player.play() }
    else player.pause()
  }

  function sync(force) {
    if (!ready || !active || player.mediaStatus === MediaPlayer.LoadingMedia) return
    var want = clipTime()
    if (want < 0) {                                  // the song's intro is longer: hold the first frame
      if (player.playbackState === MediaPlayer.PlayingState) player.pause()
      if (player.position !== 0) player.position = 0
      return
    }
    if (octo.playing && player.playbackState !== MediaPlayer.PlayingState) player.play()
    if (force || Math.abs(player.position / 1000 - want) > tolerance) player.position = Math.round(want * 1000)
  }

  MediaPlayer {
    id: player
    videoOutput: output
    audioOutput: null
    onMediaStatusChanged: {
      if (mediaStatus === MediaPlayer.LoadedMedia) root.follow()
      if (mediaStatus === MediaPlayer.InvalidMedia) root.phase = "unplayable"
    }
  }

  Rectangle {
    width: parent.width
    height: root.videoHeight
    visible: root.showing
    radius: Style.spacing.labelGap
    color: "black"
    clip: true

    VideoOutput {
      id: output
      anchors.fill: parent
      // Edge to edge: a clip that is not 16:9, or a short panel, crops, never bars.
      fillMode: VideoOutput.PreserveAspectCrop
    }
  }

  Text {
    id: statusText
    anchors.bottom: parent.bottom
    visible: !root.showing
    width: parent.width
    textFormat: Text.PlainText
    // Built in the binding, so it follows a change of language.
    text: {
      var i = root.info
      switch (root.phase) {
      case "looking": return root.t("video.looking")
      case "none": return root.t("video.none")
      case "failed": return root.t("video.failed").arg(root.failure)
      case "unplayable": return root.t("video.unplayable")
      case "found":
        if (!i) return ""                              // a new song is starting
        var key = i.sure < 0.3 ? "video.foundUnsure" : Math.abs(i.offset) >= 0.5 ? "video.foundLinedUp" : "video.found"
        return root.t(key).arg(i.title).arg(i.channel).arg(Commons.I18n.formatNumber(Math.abs(i.offset), 1))
      }
      return ""
    }
    color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.62)
    font.family: Style.font.family
    font.pixelSize: Style.font.caption
    elide: Text.ElideRight
  }
}
