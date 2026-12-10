import QtQuick
import Quickshell
import Quickshell.Io
import "../OctoModel.js" as Model

// The video streamed in a window of its own (the settings' Stream): nothing
// is downloaded. The helper opens an mpv window, muted, that plays the
// song's clip or a watched episode's video from YouTube; this keeps it in
// step with what plays, over its socket, as VideoClip does for the video on
// Now. A seek in a stream takes a moment, so the window is let be until it
// has played on from the last one, and only moved when well apart.
// Made by Service.qml while the setting is Stream; closing the window hides
// videos for now (`v`, or Now's video button, brings them back).
Item {
  id: root

  property var octo: null

  readonly property string socketPath: (Quickshell.env("XDG_RUNTIME_DIR") || "/tmp") + "/omarchy-octo/video.sock"
  readonly property var track: octo ? octo.current : null
  readonly property bool episode: Model.isEpisode(track)
  readonly property bool wanted: !!octo && octo.videosEnabled && !octo.videoHidden && octo.hasMedia
                                 && !!track && !!track.title && (!episode || track.video === true)
  readonly property string trackKey: !track ? ""
    : episode ? String(track.id) + "\u001f" + (octo ? octo.episodeVideoRevision : 0)
    : String(track.artist || "") + "\u001f" + String(track.title || "")
  readonly property int trackLength: Math.round(octo && octo.duration > 0 ? octo.duration
                                                : track && track.duration > 0 ? track.duration : 0)

  property var info: null           // the helper's answer for infoFor
  property string infoFor: ""
  property bool open: false         // the window shows info's video
  property bool closing: false
  property bool seeking: false      // loading or seeking: left alone until it plays on
  readonly property real offset: info && info.found ? Number(info.offset || 0) : 0
  // How far apart picture and sound may drift before the picture is moved.
  readonly property real tolerance: 1.5
  readonly property int reqTime: 1

  onOpenChanged: if (octo) octo.videoWindowOpen = open

  // Between two songs the player may briefly have none: the window is
  // closed only once nothing has wanted it for a few seconds, or it would
  // open again, yt-dlp's wait and all, for every song.
  Timer { id: closeSoon; interval: 3000; onTriggered: if (!root.wanted) root.close() }

  function load() {
    if (!wanted) { if (open) closeSoon.restart(); else close(); return }
    closeSoon.stop()
    if (trackLength <= 0) return
    if (trackKey === infoFor) return
    var key = trackKey
    infoFor = key
    info = null
    octo.video(track, trackLength, null, function(ok, r) {
      if (root.infoFor !== key) return
      if (!ok || !r.found || !r.videoId) { root.close(); return }
      root.info = r
      root.show()
    })
  }

  // Into the window (opened, or the one there loads it), where the sound is.
  function show() {
    var key = infoFor
    var start = Math.max(0, Math.floor(octo.position + offset))
    seeking = true
    octo.request("videowindow", { videoId: info.videoId, start: start, height: octo.videoHeight,
                                  corner: octo.videoCorner }, function(ok, r, err) {
      if (root.infoFor !== key) return
      if (!ok) { root.seeking = false; root.octo.say(err); return }
      root.open = true
      // Reset first: a connect that failed earlier can leave it set.
      if (!sock.connected) { sock.connected = false; sock.connected = true }
    })
  }

  function close() {
    infoFor = ""
    info = null
    if (!open && !sock.connected) return
    closing = true
    open = false
    sock.connected = false
    octo.request("videowindow", { close: true }, function() { root.closing = false })
  }

  function send(command, requestId) {
    if (!sock.connected) return
    var msg = { command: command }
    if (requestId !== undefined) msg.request_id = requestId
    sock.write(JSON.stringify(msg) + "\n")
    sock.flush()
  }

  // Asks where the picture is; sync() moves it from the answer.
  function check() {
    if (!open || !sock.connected) return
    send(["set_property", "pause", !octo.playing || octo.position + offset < 0])
    if (!seeking && octo.playing) send(["get_property", "time-pos"], reqTime)
  }

  function sync(at) {
    var want = octo.position + offset
    if (want < 0) { send(["seek", 0, "absolute"]); return }    // the song's intro is longer
    if (Math.abs(at - want) > tolerance) {
      seeking = true
      send(["seek", want, "absolute"])
    }
  }

  Socket {
    id: sock
    path: root.socketPath
    connected: false
    onConnectedChanged: {
      if (connected) { root.check(); return }
      // The window was closed by hand: videos are hidden for now.
      if (root.open && !root.closing) {
        root.open = false
        root.infoFor = ""
        root.octo.videoHidden = true
      }
    }
    parser: SplitParser {
      onRead: function(line) {
        var msg
        try { msg = JSON.parse(line) } catch (e) { return }
        if (!msg || typeof msg !== "object") return
        if (msg.event === "playback-restart") { root.seeking = false; root.check() }
        else if (msg.event === "end-file" && msg.reason === "error") root.seeking = false
        else if (msg.request_id === root.reqTime && typeof msg.data === "number") root.sync(msg.data)
      }
    }
  }

  // A stream that never starts doesn't hold the checks off for good.
  onSeekingChanged: if (seeking) giveUp.restart()
  Timer { id: giveUp; interval: 20000; onTriggered: root.seeking = false }

  onTrackKeyChanged: load()
  onTrackLengthChanged: load()
  onWantedChanged: load()
  Component.onCompleted: load()
  Component.onDestruction: if (open || sock.connected) octo.request("videowindow", { close: true }, null)

  Connections {
    target: root.octo
    function onPositionChanged() { root.check() }
    function onPlayingChanged() { root.check() }
  }
}
