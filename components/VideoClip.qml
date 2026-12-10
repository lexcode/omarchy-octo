import QtQuick
import QtMultimedia
import "../OctoModel.js" as Model

// The playing song's music video, looked up, played muted and kept in step
// with the audio (mpv or Octo Player). Shared by Now's video and the pinned
// one, so both find, line up and nudge a clip the same way.
//
// The backend's "video" command finds the official clip, downloads it, and
// says how far it runs ahead of the album track (`offset`, in seconds), since
// clips often have a longer intro. A podcast episode being watched plays its
// video's own file in mpv, so its picture needs no lining up. Fills its
// parent edge to edge: a clip that is not the frame's shape crops, never bars.
Item {
  id: root

  property var octo: null
  // Looking up and playing; off, the clip pauses and nothing is fetched.
  property bool active: false

  readonly property var track: octo ? octo.current : null
  readonly property bool episode: Model.isEpisode(track)
  // An episode's video changes when another is picked for it.
  readonly property string trackKey: !track ? ""
    : episode ? String(track.id) + "\u001f" + (track.source || "") + "\u001f" + (octo ? octo.episodeVideoRevision : 0)
    : String(track.artist || "") + "\u001f" + String(track.title || "")
  readonly property int trackLength: Math.round(octo && octo.duration > 0 ? octo.duration
                                                : track && track.duration > 0 ? track.duration : 0)

  property var info: null           // backend result for infoFor
  property string infoFor: ""
  property bool loading: false
  property string phase: ""        // looking | none | found | failed | unplayable
  property string failure: ""
  // Set once the offset was moved by hand for this song: the nudge stays in
  // view, though the backend now calls it sure.
  property bool nudged: false

  readonly property bool ready: !!info && info.found && !!info.path
                                && player.mediaStatus !== MediaPlayer.InvalidMedia
  readonly property real offset: info && info.found ? Number(info.offset || 0) : 0
  readonly property bool unsure: !!info && info.found && Number(info.sure || 0) < 0.3
  // How far apart audio and video may drift before the video is moved back.
  readonly property real tolerance: 0.6
  readonly property real nudgeStep: 0.5

  // `refresh`: turn the clip found down and look for the next best.
  function load(refresh) {
    // Wait for the length: it tells the backend how the clip may differ.
    if (!active || !octo || !track || !trackKey || trackLength <= 0) return
    if (trackKey === infoFor && !refresh) return
    var key = trackKey
    if (key !== infoFor) nudged = false
    infoFor = key
    info = null
    player.stop()
    player.source = ""
    loading = true
    failure = ""
    phase = "looking"
    octo.video(track, trackLength, { refresh: !!refresh }, function(ok, r, err) {
      if (root.infoFor !== key) return
      root.loading = false
      if (!ok) { root.failure = String(err || ""); root.phase = "failed"; return }
      root.info = r
      root.phase = r.found ? "found" : "none"
      if (r.found) player.source = "file://" + r.path
    })
  }

  // The clip is not this song's: the next best, or, failed, the same again.
  function tryAgain() {
    // An episode's next video is downloaded, and then played in mpv.
    if (episode) { if (octo) octo.watchEpisode(track, phase !== "failed"); return }
    if (phase === "failed") { infoFor = ""; load(false) }
    else load(true)
  }

  // Moves the video `delta` seconds ahead of where it is (back when negative)
  // and keeps that for the song.
  function nudge(delta) {
    if (!info || !info.found || episode) return
    var next = Math.round((offset + delta) * 100) / 100
    info = Object.assign({}, info, { offset: next, sure: 1 })
    nudged = true
    sync(true)
    // Saved for this song, even if the next one starts before the timer ends.
    saveOffset.song = track
    saveOffset.value = next
    saveOffset.restart()
  }

  function openOnYouTube() {
    if (!info || !info.videoId) return
    var at = ready ? Math.max(0, Math.floor(clipTime())) : 0
    Qt.openUrlExternally("https://www.youtube.com/watch?v=" + info.videoId + (at > 0 ? "&t=" + at + "s" : ""))
  }

  Timer {
    id: saveOffset
    interval: 800
    property var song: null
    property real value: 0
    onTriggered: if (song) root.octo.setVideoOffset(song, value, null)
  }

  onTrackKeyChanged: load(false)
  onTrackLengthChanged: load(false)
  onActiveChanged: {
    if (active) { load(false); follow() }
    else player.pause()
  }
  Component.onCompleted: load(false)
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

  VideoOutput {
    id: output
    anchors.fill: parent
    fillMode: VideoOutput.PreserveAspectCrop
  }
}
