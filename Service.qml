import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.Mpris
import Quickshell.Hyprland
import "OctoModel.js" as Model

// One Octo player for the whole shell. The bar widget exists once per monitor,
// so every piece of state lives here and the widgets and the panel read it.
//
// What is playing comes from one of three places, and the widget follows
// whichever is in use:
//
//   local    the plugin's mpv, driven over its JSON IPC socket.
//   app      Octo Player, Octo's desktop app, on this computer, found over
//            MPRIS by its name; or a web player in a browser, recognised as
//            Octo by finding its song in the play queue saved on the server.
//            Its state is live (MPRIS pushes changes) and it is controlled
//            over MPRIS: play/pause, next, previous, seek.
//   remote   only the server's saved queue: Octo played last on another
//            device. Shown in the panel with "Play here".
//
// Only one plays at a time: when one starts, the other is paused. What the
// plugin plays is saved to the server as the queue, so other apps that read
// it show the same song.
//
// All server traffic goes through backend/octo.py, a worker that starts on
// the first request and exits after a few idle minutes.
Item {
  id: root

  readonly property string pluginDir: String(Qt.resolvedUrl(".")).replace(/^file:\/\//, "")
  readonly property string script: pluginDir + "backend/octo.py"
  readonly property string socketPath: (Quickshell.env("XDG_RUNTIME_DIR") || "/tmp") + "/omarchy-octo/mpv.sock"

  signal starToggled(string id, bool on)

  // ---- config -----------------------------------------------------------------

  property bool statusKnown: false
  property bool configured: false
  property string serverUrl: ""
  property string lastError: ""
  property string notice: ""

  function refreshStatus(done) {
    request("status", {}, function(ok, r) {
      root.statusKnown = true
      root.configured = ok && r.configured === true
      root.serverUrl = ok && r.url ? String(r.url) : ""
      if (done) done(root.configured)
    })
  }

  function configure(url, user, password, done) {
    request("configure", { url: url, username: user, password: password }, function(ok, r, err) {
      if (ok) {
        root.configured = true
        root.serverUrl = String(r.url || "")
        root.lastError = ""
        root.refreshServer(true)
      }
      if (done) done(ok, err)
    })
  }

  function say(message) {
    notice = String(message || "")
    noticeTimer.restart()
  }

  Timer { id: noticeTimer; interval: 4000; onTriggered: root.notice = "" }

  // ---- the worker ---------------------------------------------------------------

  property int nextRequestId: 1
  property var callbacks: ({})
  property var outbox: []

  // cb(ok, result, error)
  function request(cmd, args, cb) {
    var id = nextRequestId++
    if (cb) callbacks[id] = cb
    var line = JSON.stringify({ id: id, cmd: cmd, args: args || {} }) + "\n"
    if (worker.running && worker.ready) {
      worker.write(line)
    } else {
      outbox.push(line)
      if (!worker.running) worker.running = true
    }
    return id
  }

  function onWorkerLine(line) {
    var msg
    try { msg = JSON.parse(line) } catch (e) { return }
    if (!msg || typeof msg !== "object") return
    var cb = callbacks[msg.id]
    if (!cb) return
    delete callbacks[msg.id]
    var err = msg.ok ? "" : String(msg.error || "helper failed")
    if (err === "auth failed" || err === "not configured") {
      root.configured = err !== "not configured" && root.configured
      root.lastError = err
    }
    try {
      cb(msg.ok === true, msg.ok ? (msg.result || {}) : {}, err)
    } catch (e) {
      console.warn("lexcode.octo: callback failed: " + e)
    }
  }

  Process {
    id: worker
    property bool ready: false
    command: ["python3", "-I", root.script, "serve"]
    stdinEnabled: true
    onStarted: {
      ready = true
      var lines = root.outbox
      root.outbox = []
      for (var i = 0; i < lines.length; i++) write(lines[i])
    }
    onRunningChanged: {
      if (running) return
      var started = ready
      ready = false
      // Whatever was asked and not answered is answered now, as a failure.
      var err = started ? "helper stopped" : "helper did not start"
      var pending = root.callbacks
      root.callbacks = ({})
      for (var id in pending) {
        try { pending[id](false, {}, err) } catch (e) {}
      }
      if (root.outbox.length === 0) return
      // Restarted only after a run that started: a python3 that cannot run
      // would otherwise be retried in a tight loop.
      if (started) running = true
      else { root.outbox = []; root.lastError = err }
    }
    stdout: SplitParser {
      splitMarker: "\n"
      onRead: function(data) { root.onWorkerLine(data) }
    }
  }

  // ---- covers -------------------------------------------------------------------
  // id + size -> "file://..." once fetched; callers wait on the same request.

  property var coverPaths: ({})
  property var coverWaiters: ({})

  function cover(id, size, cb) {
    if (!id) return
    var key = id + "@" + (size > 160 ? 512 : 160)
    if (coverPaths[key] !== undefined) { cb(coverPaths[key]); return }
    if (coverWaiters[key]) { coverWaiters[key].push(cb); return }
    coverWaiters[key] = [cb]
    request("cover", { id: id, size: size }, function(ok, r, err) {
      var url = ok && r.path ? "file://" + String(r.path) : ""
      // A network failure is asked again next time; "no cover" is final.
      if (ok || err === "no cover") root.coverPaths[key] = url
      var waiting = root.coverWaiters[key] || []
      delete root.coverWaiters[key]
      for (var i = 0; i < waiting.length; i++) {
        try { waiting[i](url) } catch (e) {}
      }
    })
  }

  // ---- likes ----------------------------------------------------------------------
  // The server's word for each item is in the item; a change made here wins
  // until the item is loaded again.

  property var starOverrides: ({})
  property int starRevision: 0

  function isStarred(item) {
    if (!item || !item.id) return false
    var o = starOverrides[item.id]
    return o !== undefined ? o : item.starred === true
  }

  function toggleStar(item) {
    if (!item || !item.id || Model.isEpisode(item)) return
    var on = !isStarred(item)
    var kind = item.type === "album" || item.type === "artist" ? item.type : "song"
    starOverrides[item.id] = on
    starRevision++
    request("star", { id: item.id, kind: kind, on: on }, function(ok, r, err) {
      if (!ok) {
        root.starOverrides[item.id] = !on
        root.starRevision++
        root.say(err)
        return
      }
      // A star on something found online has Octo download it.
      if (on && item.external === true) root.say("notice.keeping")
      root.starToggled(item.id, on)
    })
  }

  // ---- local player (mpv) --------------------------------------------------------

  readonly property bool localRunning: mpv.connected
  property bool localPaused: false
  property int localIndex: -1
  property real localPosition: 0
  property real localDuration: 0
  property real volume: 100
  property var localQueue: []
  property string repeatMode: "off"  // off | all | one
  property real pendingSeek: 0
  readonly property var localCurrent: localRunning && localIndex >= 0 && localIndex < localQueue.length ? localQueue[localIndex] : null
  readonly property bool localPlaying: localRunning && !localPaused && localCurrent !== null
  property bool starting: false

  function send(command, requestId) {
    if (!mpv.connected) return
    var msg = { command: command }
    if (requestId !== undefined) msg.request_id = requestId
    mpv.write(JSON.stringify(msg) + "\n")
    mpv.flush()
  }

  readonly property int reqPosition: 100
  readonly property int reqLoaded: 101

  function onMpvConnected() {
    send(["observe_property", 1, "pause"])
    send(["observe_property", 2, "playlist-pos"])
    send(["observe_property", 3, "duration"])
    send(["observe_property", 4, "volume"])
    send(["observe_property", 5, "loop-playlist"])
    send(["observe_property", 6, "loop-file"])
    send(["get_property", "time-pos"], root.reqPosition)
    // After a shell reload mpv is still playing, but this side forgot what;
    // the helper kept the queue on disk.
    if (root.localQueue.length === 0 && !root.starting) {
      request("localqueue", {}, function(ok, r) {
        if (!ok || !Array.isArray(r.queue)) return
        root.localQueue = r.queue
        var i = root.localIndex
        root.localIndex = -1
        if (i >= 0) root.setLocalIndex(i)
      })
    }
  }

  function onMpvGone() {
    // Saved now, not soon: from here on nothing says what mpv was playing.
    if (root.lastActive === "local" && root.localIndex >= 0) root.saveLocal()
    root.saveAfterPosition = false
    root.localPaused = false
    root.localIndex = -1
    root.localPosition = 0
    root.localDuration = 0
  }

  function handleMpv(line) {
    var msg
    try { msg = JSON.parse(line) } catch (e) { return }
    if (!msg || typeof msg !== "object") return
    if (msg.request_id === root.reqPosition) {
      if (typeof msg.data === "number" && isFinite(msg.data)) root.localPosition = msg.data
      root.noteEpisodePosition(root.saveAfterPosition || root.episodeSaveNext)
      root.episodeSaveNext = false
      if (root.saveAfterPosition) { root.saveAfterPosition = false; root.saveServer() }
      return
    }
    if (msg.request_id === root.reqLoaded) {
      if (typeof msg.data === "number") root.resumeEpisode(root.localQueue[msg.data])
      return
    }
    if (msg.event === "property-change") {
      var d = msg.data
      if (msg.name === "pause") { root.localPaused = d === true; root.saveServerSoon() }
      else if (msg.name === "playlist-pos") root.setLocalIndex(typeof d === "number" ? d : -1)
      else if (msg.name === "duration") root.localDuration = typeof d === "number" && isFinite(d) ? d : 0
      else if (msg.name === "volume" && typeof d === "number") root.volume = d
      else if (msg.name === "loop-file") { if (d === "inf" || d === true) root.repeatMode = "one"; else if (root.repeatMode === "one") root.repeatMode = "off" }
      else if (msg.name === "loop-playlist") { if (d === "inf" || d === true) root.repeatMode = "all"; else if (root.repeatMode === "all") root.repeatMode = "off" }
    } else if (msg.event === "file-loaded") {
      if (root.pendingSeek > 0) {
        send(["seek", root.pendingSeek, "absolute"])
        root.localPosition = root.pendingSeek
        root.pendingSeek = 0
      } else {
        // Asked, not taken from the last playlist-pos: which file loaded is
        // what decides whether an episode picks up where it was left.
        send(["get_property", "playlist-pos"], root.reqLoaded)
      }
    } else if (msg.event === "end-file" && msg.reason === "error" && Model.isEpisode(root.localCurrent)
               && root.localCurrent.source === "stream" && root.localCurrent.video === true) {
      // YouTube wouldn't stream it (yt-dlp breaks now and then): on in the
      // feed's audio, from where it was, rather than on to the next.
      root.say("notice.streamFailed")
      root.listenToEpisode(root.localCurrent)
    } else if (msg.event === "end-file" && msg.reason === "eof" && root.localCurrent) {
      if (Model.isEpisode(root.localCurrent)) root.markEpisode(root.localCurrent, true)
      else root.scrobble(root.localCurrent.id, true)
    }
  }

  function setLocalIndex(i) {
    if (i === root.localIndex) return
    // Where the episode left was: the last position known, before it resets.
    var left = root.localCurrent
    if (Model.isEpisode(left) && root.localPosition > 0) root.saveEpisode(left, root.localPosition, root.localDuration)
    root.localIndex = i
    root.localPosition = 0
    var track = root.localCurrent
    if (!track) return
    if (!Model.isEpisode(track)) root.scrobble(track.id, false)
    root.saveServerSoon()
    if (Model.needsMore(root.localQueue.length, i, root.localStation)) root.moreFromStation()
  }

  // A station keeps going: near the end of its songs, the next ones are
  // asked for and added to the queue.
  property string localStation: ""
  property bool stationLoading: false

  function moreFromStation() {
    if (stationLoading || !localStation) return
    stationLoading = true
    var id = localStation
    request("stationmore", { id: id, after: Model.queueIds(localQueue), count: 20 }, function(ok, r) {
      root.stationLoading = false
      var list = ok ? (r.songs || []) : []
      if (list.length === 0 || root.localStation !== id || !root.localRunning) return
      root.request("enqueue", { songs: list, queue: root.localQueue, index: Math.max(0, root.localIndex), mode: "end" },
        function(ok2, r2) {
          if (ok2 && root.localStation === id) root.localQueue = r2.queue || root.localQueue
        })
    })
  }

  function scrobble(id, played) {
    request("scrobble", { id: id, played: played }, null)
  }

  // ---- podcasts ------------------------------------------------------------------
  // Subscriptions are the helper's (a list of feeds beside the config). A
  // change made here wins until the lists load again, as with likes.

  signal podcastsChanged()
  property var subscribedOverrides: ({})
  property int podcastRevision: 0

  function isSubscribed(item) {
    if (!item || !item.feed) return false
    var o = subscribedOverrides[item.feed]
    return o !== undefined ? o : item.subscribed === true
  }

  function setSubscribed(feed, on) {
    subscribedOverrides[feed] = on
    podcastRevision++
    podcastsChanged()
  }

  // done(ok, show)
  function subscribePodcast(url, done) {
    request("subscribe", { url: url }, function(ok, r, err) {
      if (!ok) { root.say(err); if (done) done(false, null); return }
      root.setSubscribed(r.item.feed, true)
      root.say("notice.subscribed")
      if (done) done(true, r.item)
    })
  }

  function unsubscribePodcast(item) {
    request("unsubscribe", { feed: item.feed }, function(ok, r, err) {
      if (!ok) { root.say(err); return }
      root.setSubscribed(item.feed, false)
      root.say("notice.unsubscribed")
    })
  }

  function refreshPodcast(item, done) {
    request("podcast", { feed: item.feed, refresh: true }, function(ok, r, err) {
      if (!ok) root.say(err)
      else root.podcastsChanged()
      if (done) done(ok, r)
    })
  }

  // ---- podcast episodes --------------------------------------------------------
  // Where the listener is in each episode is kept by the helper, on this
  // computer only. Lists carry it as they load; what is saved since wins
  // until they load again. Saved every 15 s of play (as often as the
  // position is known: each second with the panel open, else every 45 s),
  // on pause, on skip and on stop.

  property var episodeSaved: ({})    // id -> { position, played, video }
  property int episodeRevision: 0
  property string episodeSavedFor: ""
  property real episodeSavedAt: -1
  property bool episodeSaveNext: false

  function episodeState(item) {
    return Model.episodeState(item, item ? episodeSaved[item.id] : null)
  }

  function rememberEpisode(id, r) {
    episodeSaved[id] = { position: Number(r.position) || 0, played: r.played === true, video: r.video === true }
    episodeRevision++
  }

  // `position` and `duration` are the file's: a watched episode's are its
  // video's, kept in the audio's time.
  function saveEpisode(item, position, duration) {
    if (!Model.isEpisode(item)) return
    var id = item.id
    episodeSavedFor = id
    episodeSavedAt = position
    var len = item.video === true && item.duration > 0 ? item.duration : duration > 0 ? duration : item.duration || 0
    request("episodeprogress", { id: id, position: Model.toAudioTime(item, position), duration: Math.round(len) },
      function(ok, r) { if (ok) root.rememberEpisode(id, r) })
  }

  function markEpisode(item, played) {
    if (!Model.isEpisode(item)) return
    var id = item.id
    request("episodeprogress", { id: id, played: played }, function(ok, r, err) {
      if (ok) root.rememberEpisode(id, r)
      else root.say(err)
    })
  }

  function noteEpisodePosition(force) {
    var item = localCurrent
    if (!Model.isEpisode(item) || localPosition <= 0) return
    if (!force && item.id === episodeSavedFor && Math.abs(localPosition - episodeSavedAt) < 15) return
    saveEpisode(item, localPosition, localDuration)
  }

  function resumeEpisode(item) {
    if (!Model.isEpisode(item)) return
    var len = item.video === true ? item.duration || 0 : localDuration > 0 ? localDuration : item.duration
    var at = Model.toPlayTime(item, Model.resumeAt(episodeState(item), len))
    episodeSavedFor = item.id
    episodeSavedAt = at
    if (at <= 0) return
    send(["seek", at, "absolute"])
    localPosition = at
  }

  // ---- watching an episode -------------------------------------------------------
  // "Watch video" finds the episode on YouTube and downloads it, picture and
  // sound (minutes, for an hour-long one); then mpv plays that file in the
  // audio's place and Now shows its picture. The choice is kept per episode.

  property string episodeVideoBusy: ""   // the episode whose video is being fetched
  property int episodeVideoRevision: 0   // a new video for an episode, so Now loads it again

  // Whether the episode is to be watched: as chosen here, else as it loaded.
  function isWatched(item) {
    if (!Model.isEpisode(item)) return false
    var saved = episodeSaved[item.id]
    return saved && saved.video !== undefined ? saved.video : item.video === true
  }

  // The episode as it should play: watched (its video's sound, from the
  // source the settings say) or listened to.
  function withWatch(item) {
    return Model.isEpisode(item) ? Object.assign({}, item, { video: isWatched(item), source: episodeSource }) : item
  }

  function watchEpisode(item, refresh) {
    if (!Model.isEpisode(item) || !videosEnabled || episodeVideoBusy) return
    var id = item.id
    var asked = Date.now()
    episodeVideoBusy = id
    say("notice.fetchingVideo")
    // Downloaded whole first (minutes), or found only: its sound streams.
    request("episodevideo", { id: id, title: item.title || "", show: item.show || item.artist || "",
                              duration: Math.round(item.duration || 0), height: videoHeight, keep: episodeVideoKeep, refresh: refresh === true,
                              fetch: episodeSource === "file" ? "av" : "none" },
      function(ok, r, err) {
        root.episodeVideoBusy = ""
        if (!ok) { root.say(err); return }
        if (!r.found) { root.say(r.exhausted ? "notice.noOtherEpisodeVideo" : "notice.noEpisodeVideo"); return }
        root.request("episodeprogress", { id: id, video: true }, function(ok2, r2) { if (ok2) root.rememberEpisode(id, r2) })
        root.noteWatched(item, true)
        root.episodeVideoRevision++
        // Swapped in if it is playing, or played if it was there at once.
        // A download takes minutes: by then something else may be on,
        // which it doesn't cut off; the episode is watched when next played.
        var cur = root.localCurrent
        if ((Model.isEpisode(cur) && cur.id === id) || Date.now() - asked < 3000)
          root.playEpisodeAs(item, true, Number(r.videoDuration) || 0)
        else root.say("notice.videoReady")
      })
  }

  // The choice holds here at once, before the helper has saved it.
  function noteWatched(item, on) {
    var was = episodeSaved[item.id] || { position: item.position || 0, played: item.played === true }
    episodeSaved[item.id] = Object.assign({}, was, { video: on })
    episodeRevision++
  }

  function listenToEpisode(item) {
    if (!Model.isEpisode(item)) return
    var id = item.id
    request("episodeprogress", { id: id, video: false }, function(ok, r) { if (ok) root.rememberEpisode(id, r) })
    noteWatched(item, false)
    // Playing now: on from the same moment, in the audio.
    var cur = localCurrent
    if (Model.isEpisode(cur) && cur.id === id && cur.video === true) playEpisodeAs(cur, false, 0)
  }

  // Plays the episode from where it is (or was left), as its video or its
  // audio. The one playing keeps its place in the queue.
  function playEpisodeAs(item, video, videoDuration) {
    var cur = localCurrent
    var here = Model.isEpisode(cur) && cur.id === item.id
    var from = here ? cur : item
    var audioAt = here && localPosition > 0 ? Model.toAudioTime(cur, localPosition)
                       : Model.resumeAt(episodeState(item), item.duration || 0)
    var next = Object.assign({}, from, { video: video, source: episodeSource,
                                         videoDuration: videoDuration || from.videoDuration || 0 })
    var opts = { position: Model.toPlayTime(next, audioAt) }
    if (!here) { playSongs([next], 0, opts); return }
    var q = localQueue.slice()
    q[localIndex] = next
    playSongs(q, localIndex, opts)
  }

  Socket {
    id: mpv
    path: root.socketPath
    connected: false
    onConnectedChanged: {
      if (connected) root.onMpvConnected()
      else root.onMpvGone()
    }
    parser: SplitParser {
      onRead: function(line) { root.handleMpv(line) }
    }
  }

  function connectMpv() {
    // Reset first: a connect that failed earlier can leave it set.
    mpv.connected = false
    mpv.connected = true
  }

  // ---- playing things --------------------------------------------------------------

  // Plays `songs` on this computer from `index`, `position` seconds in.
  function playSongs(songs, index, opts) {
    if (!songs || songs.length === 0) return
    opts = opts || {}
    root.lastError = ""
    // An episode replaced by something else is left where it was.
    root.noteEpisodePosition(true)
    root.starting = true
    root.lastActive = "local"
    root.pauseApp()
    // Each episode watched or listened to, as last chosen.
    songs = songs.map(root.withWatch)
    root.pendingSeek = opts.position > 1 ? opts.position : 0
    root.localStation = opts.station || ""
    request("play", { songs: songs, index: index || 0, shuffle: opts.shuffle === true }, function(ok, r, err) {
      root.starting = false
      if (!ok) { root.lastError = err; root.say(err); return }
      root.localQueue = Array.isArray(r.queue) ? r.queue : []
      root.localIndex = -1
      // A new mpv (one that can stream took over): connected to again.
      if (mpv.connected && r.fresh !== true) root.setLocalIndex(Number(r.index) || 0)
      else root.connectMpv()
    })
  }

  // Loads an item's songs (album, playlist, mix, artist, genre, mood, ...)
  // and plays them.
  function playItem(item, opts) {
    if (!item) return
    if (item.type === "song" || Model.isEpisode(item)) { playSongs([withWatch(item)], 0, opts); return }
    loadSongs(item, function(list) {
      if (list.length === 0) { root.say("notice.nothingToPlay"); return }
      var o = {}
      for (var k in opts || {}) o[k] = opts[k]
      if (item.type === "station" && !o.shuffle) o.station = item.id
      root.playSongs(list, 0, o)
    })
  }

  function loadSongs(item, cb) {
    var cmd = { album: "album", playlist: "playlist", station: "station", chart: "chart", artist: "artistsongs",
                genre: "genre" }[item.type]
    if (!cmd) { cb([]); return }
    request(cmd, { id: item.id }, function(ok, r, err) {
      if (!ok) { root.say(err); return }
      cb(r.songs || [])
    })
  }

  function shuffleLibrary() {
    request("shuffle", {}, function(ok, r, err) {
      if (!ok) { root.say(err); return }
      root.playSongs(r.songs || [], 0)
    })
  }

  // A radio from a song: it and the songs like it.
  function startRadio(song) {
    if (!song || song.type !== "song") return
    request("radio", { id: song.id, seed: song }, function(ok, r, err) {
      if (!ok) { root.say(err); return }
      root.playSongs(r.songs || [], 0)
    })
  }

  // Play next / add to queue. With nothing playing here, it starts playing.
  function enqueue(item, mode) {
    var add = function(list) {
      if (!list || list.length === 0) return
      if (!root.localRunning || root.localQueue.length === 0) { root.playSongs(list, 0); return }
      root.request("enqueue", { songs: list, queue: root.localQueue, index: Math.max(0, root.localIndex), mode: mode },
        function(ok, r, err) {
          if (!ok) { root.say(err); return }
          root.localQueue = r.queue || root.localQueue
          if (r.fresh === true) { root.localIndex = -1; root.connectMpv() }
          root.say(mode === "next" ? "notice.playingNext" : "notice.added")
          root.saveServerSoon()
        })
    }
    if (item.type === "song" || Model.isEpisode(item)) add([withWatch(item)])
    else loadSongs(item, add)
  }

  function jumpTo(index) {
    if (source === "local") {
      send(["playlist-play-index", index])
      send(["set_property", "pause", false])
    } else if (queue.length > 0) {
      playSongs(queue, index)
    }
  }

  function removeFromQueue(index) {
    if (source !== "local" || index < 0 || index >= localQueue.length || index === localIndex) return
    send(["playlist-remove", index])
    var q = Model.removeAt(localQueue, index)
    if (index < localIndex) localIndex--
    localQueue = q
    request("persist", { queue: q }, null)
    saveServerSoon()
  }

  function moveInQueue(from, to) {
    if (source !== "local" || from === to || from < 0 || to < 0 || from >= localQueue.length || to >= localQueue.length) return
    // mpv's playlist-move puts the entry before `to`; one past moves it down.
    send(["playlist-move", from, to > from ? to + 1 : to])
    var cur = localIndex
    if (from === cur) cur = to
    else if (from < cur && to >= cur) cur--
    else if (from > cur && to <= cur) cur++
    localQueue = Model.moveItem(localQueue, from, to)
    localIndex = cur
    request("persist", { queue: localQueue }, null)
    saveServerSoon()
  }

  function cycleRepeat() {
    if (source !== "local") return
    if (repeatMode === "off") { send(["set_property", "loop-playlist", "inf"]); send(["set_property", "loop-file", "no"]) }
    else if (repeatMode === "all") { send(["set_property", "loop-playlist", "no"]); send(["set_property", "loop-file", "inf"]) }
    else { send(["set_property", "loop-playlist", "no"]); send(["set_property", "loop-file", "no"]) }
  }

  // Shuffles what is left of the queue after the song playing.
  function shuffleQueue() {
    if (source !== "local" || localQueue.length < 3) return
    var head = localQueue.slice(0, localIndex + 1)
    var rest = localQueue.slice(localIndex + 1)
    for (var i = rest.length - 1; i > 0; i--) {
      var j = Math.floor(Math.random() * (i + 1))
      var t = rest[i]; rest[i] = rest[j]; rest[j] = t
    }
    playSongs(head.concat(rest), localIndex, { position: localPosition, station: localStation })
    say("notice.shuffled")
  }

  // ---- another Octo player on this computer (over MPRIS) ------------------------

  readonly property var mprisPlayers: Mpris.players ? Mpris.players.values : []
  property var appPlayer: null
  property var appTrack: null
  property real appPosition: 0
  readonly property bool appPlaying: !!appPlayer && appPlayer.isPlaying === true
  readonly property bool appIsOcto: !!appPlayer && Model.isOctoApp(appPlayer.identity, appPlayer.desktopEntry)
  // Octo Player is Octo whatever it plays; any other player (a web app in a
  // browser) only once its song is found in the server's queue.
  readonly property bool appKnown: !!appTrack || appIsOcto
  // When a followed player that is not Octo Player moved to a song the
  // server does not know; 0 while its song is known.
  property double appUnmatchedMs: 0
  readonly property int followUnmatchedMs: 8000

  // A song shown by a player that is not in the server's queue yet is looked
  // up again a few times: a player saves its queue a moment after a song
  // starts.
  property string lookupKey: ""
  property int lookupTries: 0
  readonly property var lookupDelays: [0, 2500, 7000, 20000]

  function playerKey(p) {
    return p ? String(p.trackTitle || "") + "\u0001" + String(p.trackArtist || "") : ""
  }

  // Octo Player keeps its queue to itself, so its song is found by a search
  // for its title and artist, once per song: playerKey -> song, or null when
  // the search found none.
  property var searchFound: ({})

  function findBySearch(p) {
    var key = playerKey(p)
    if (root.searchFound[key] !== undefined || !root.configured) return
    var found = Object.keys(root.searchFound).length > 50 ? {} : root.searchFound
    found[key] = null
    root.searchFound = found
    var title = String(p.trackTitle || ""), artist = String(p.trackArtist || "")
    request("search", { q: title + " " + artist }, function(ok, r) {
      if (!ok) { delete root.searchFound[key]; return }
      root.searchFound[key] = Model.matchSong(title, artist, r.songs || [])
      scanTimer.restart()
    })
  }

  function scanPlayers() {
    var best = null
    var bestTrack = null
    var unknown = null
    var known = root.server ? root.server.queue : []
    for (var i = 0; i < mprisPlayers.length; i++) {
      var p = mprisPlayers[i]
      if (!p || Model.isMpvIdentity(p.identity, p.desktopEntry) || !p.trackTitle) continue
      var octo = Model.isOctoApp(p.identity, p.desktopEntry)
      var m = Model.matchSong(p.trackTitle, p.trackArtist, known)
      if (!m && octo) {
        m = root.searchFound[playerKey(p)] || null
        if (!m) findBySearch(p)
      }
      if (m || octo) {
        if (!best || (p.isPlaying && !best.isPlaying)) { best = p; bestTrack = m }
      } else if (p === root.appPlayer
                 && (!root.appUnmatchedMs || Date.now() - root.appUnmatchedMs < root.followUnmatchedMs)) {
        // A web player moved to a song the server has not heard of yet: keep
        // following it for a few seconds while that song is looked up. Not
        // longer: a browser has one MPRIS player for all its tabs, so this
        // may as well be a video in another tab.
        if (!best) { best = p; bestTrack = null }
        unknown = p
      } else if (p.isPlaying && !unknown) {
        unknown = p
      }
    }
    root.appPlayer = best
    root.appTrack = bestTrack
    if (best && !bestTrack && !Model.isOctoApp(best.identity, best.desktopEntry)) {
      if (!root.appUnmatchedMs) root.appUnmatchedMs = Date.now()
      forgetTimer.interval = Math.max(50, root.followUnmatchedMs - (Date.now() - root.appUnmatchedMs) + 50)
      forgetTimer.restart()
    } else {
      root.appUnmatchedMs = 0
      forgetTimer.stop()
    }
    if (best) root.appPosition = best.position || 0

    var key = unknown ? playerKey(unknown) : ""
    if (key !== root.lookupKey) {
      root.lookupKey = key
      root.lookupTries = 0
    }
    if (key && root.lookupTries < root.lookupDelays.length) {
      lookupTimer.interval = root.lookupDelays[root.lookupTries]
      lookupTimer.restart()
    } else if (key && unknown === root.appPlayer && !bestTrack && !root.appIsOcto) {
      // Never found: not Octo after all.
      root.appPlayer = null
    }
  }

  Timer {
    id: lookupTimer
    onTriggered: {
      root.lookupTries++
      root.refreshServer(true)
    }
  }

  Timer {
    id: scanTimer
    interval: 150
    onTriggered: root.scanPlayers()
  }

  // Ends following an unmatched web player song when its few seconds are up.
  Timer { id: forgetTimer; onTriggered: root.scanPlayers() }

  onMprisPlayersChanged: scanTimer.restart()

  Instantiator {
    model: root.mprisPlayers
    delegate: Connections {
      required property var modelData
      target: modelData
      function onTrackTitleChanged() { scanTimer.restart() }
      function onTrackArtistChanged() { scanTimer.restart() }
      function onIsPlayingChanged() { scanTimer.restart() }
    }
  }

  function pauseApp() {
    var p = root.appPlayer
    if (!p || !p.isPlaying) return
    if (p.canPause) p.pause()
    else if (p.canTogglePlaying) p.togglePlaying()
  }

  // Brings the player that plays forward: Octo Player or the browser.
  function openApp() {
    if (appPlayer && appPlayer.canRaise) appPlayer.raise()
  }

  // ---- the server's playback ---------------------------------------------------

  property var server: null          // { queue, index, position, changed, changedBy }
  property double serverFetchedMs: 0
  property bool serverLoading: false

  function refreshServer(force) {
    if (!configured && statusKnown) return
    if (serverLoading) return
    if (!force && Date.now() - serverFetchedMs < 15000) return
    serverLoading = true
    request("playqueue", {}, function(ok, r) {
      root.serverLoading = false
      root.serverFetchedMs = Date.now()
      if (ok) root.server = r
      root.scanPlayers()
    })
  }

  // What this computer plays goes to the server as the queue, a moment after
  // each change, and every 45 s while playing.
  function saveServerSoon() {
    if (root.source === "local") saveTimer.restart()
  }

  // mpv is asked where it is first; the reply, in handleMpv, saves. With the
  // panel closed nothing else asks, and localPosition is stale.
  property bool saveAfterPosition: false

  function saveServerWithPosition() {
    if (!mpv.connected) { saveServer(); return }
    saveAfterPosition = true
    send(["get_property", "time-pos"], root.reqPosition)
  }

  function saveServer() {
    if (root.source === "local") saveLocal()
  }

  function saveLocal() {
    if (localQueue.length === 0) return
    // Taken now: by the answer, mpv may be gone and these reset.
    var queue = localQueue, index = Math.max(0, localIndex), position = localPosition
    // Octo hears of songs only: while an episode plays, its saved queue stays
    // what it was.
    var saved = Model.serverQueue(queue, index)
    if (!saved) return
    request("savequeue", { ids: saved.ids, index: saved.index, position: position },
      function(ok) {
        if (ok) root.server = { queue: queue, index: index, position: position,
                                changed: new Date().toISOString(), changedBy: Model.CLIENT }
      })
  }

  Timer { id: saveTimer; interval: 2000; onTriggered: root.saveServerWithPosition() }

  Timer {
    interval: 45000
    repeat: true
    running: root.localPlaying
    onTriggered: root.saveServerWithPosition()
  }

  // Takes over what Octo plays elsewhere: the server's queue, from the song
  // and the place it is at, on this computer.
  function continueHere() {
    var take = function() {
      var s = root.server
      var app = root.source === "app" && root.appPlayer
      if (app) {
        if (!root.appTrack) { root.say("notice.nothingToContinue"); return }
        // The song another player plays: with the saved queue around it when
        // it is in there, else on its own (Octo Player keeps its queue).
        var at = s && s.queue ? Model.indexOfId(s.queue, root.appTrack.id) : -1
        var position = root.appPlayer.position || 0
        if (at >= 0) root.playSongs(s.queue, at, { position: position })
        else root.playSongs([root.appTrack], 0, { position: position })
        return
      }
      if (!s || !s.queue || s.queue.length === 0) { root.say("notice.nothingToContinue"); return }
      root.playSongs(s.queue, Math.max(0, s.index), { position: s.position })
    }
    if (Date.now() - serverFetchedMs < 3000) { take(); return }
    // Asked fresh, whatever else is asking: the web player may have moved on.
    request("playqueue", {}, function(ok, r) {
      root.serverFetchedMs = Date.now()
      if (ok) root.server = r
      take()
    })
  }

  // ---- what is playing, wherever -----------------------------------------------

  property string lastActive: ""

  onLocalPlayingChanged: if (localPlaying) { lastActive = "local"; pauseApp() }

  // Another player takes over only once it is known to be Octo: a YouTube
  // video in a browser must not pause the music here.
  function appTakeover() {
    if (!appPlaying || !appKnown) return
    lastActive = "app"
    if (localPlaying) send(["set_property", "pause", true])
  }
  onAppPlayingChanged: appTakeover()
  onAppKnownChanged: appTakeover()

  readonly property string source: Model.pickSource({
    localPlaying: localPlaying, appPlaying: appPlaying, lastActive: lastActive,
    hasLocal: localCurrent !== null, hasApp: !!appPlayer,
    hasRemote: !!server && server.index >= 0 && !!server.queue && server.queue.length > 0
  })

  readonly property var current: {
    if (source === "local") return localCurrent
    if (source === "app") {
      if (appTrack) return appTrack
      var p = appPlayer
      return { type: "song", id: "", title: String(p.trackTitle || ""), artist: String(p.trackArtist || ""),
               album: String(p.trackAlbum || ""), cover: "", duration: Math.round(p.length || 0), artUrl: String(p.trackArtUrl || "") }
    }
    if (source === "remote") return server.queue[server.index] || null
    return null
  }

  readonly property bool playing: source === "local" ? localPlaying : source === "app" ? appPlaying : false
  // Paused in a player that is still open. A finished queue is not paused:
  // mpv has exited, or Octo Player has stopped.
  readonly property bool paused: source === "local" ? localRunning && localPaused && localCurrent !== null
    : source === "app" && !!appPlayer && appPlayer.playbackState === MprisPlaybackState.Paused
  readonly property bool hasMedia: current !== null
  readonly property real position: source === "local" ? localPosition : source === "app" ? appPosition
    : source === "remote" ? server.position : 0
  readonly property real duration: {
    if (source === "local") return localDuration
    if (source === "app" && appPlayer && appPlayer.lengthSupported && appPlayer.length > 0) return appPlayer.length
    return current && current.duration ? current.duration : 0
  }
  // Another player's queue is known only when its song is in the saved one.
  readonly property var queue: source === "local" ? localQueue
    : source === "remote" || (source === "app" && index >= 0) ? server.queue : []
  readonly property int index: source === "local" ? localIndex
    : source === "app" ? (appTrack && server ? Model.indexOfId(server.queue, appTrack.id) : -1)
    : source === "remote" ? server.index : -1
  readonly property bool canControl: source === "local" || source === "app"
  readonly property bool canSeek: source === "local" || (source === "app" && !!appPlayer && appPlayer.canSeek)
  readonly property string sourceName: source === "app" && appPlayer ? String(appPlayer.identity || "")
    : source === "remote" && server ? String(server.changedBy || "") : ""

  // Cover of the song playing, full size.
  property string coverUrl: ""
  property string coverFor: ""

  onCurrentChanged: {
    Qt.callLater(prefetchVideos)
    var c = current
    var id = c && c.cover ? c.cover : ""
    if (id === coverFor && coverUrl !== "") return
    coverFor = id
    if (!id) {
      coverUrl = c && c.artUrl ? c.artUrl : ""
      return
    }
    coverUrl = ""
    cover(id, 512, function(url) { if (root.coverFor === id) root.coverUrl = url })
  }

  // ---- transport, wherever it plays -------------------------------------------

  function togglePause() {
    if (source === "local") send(["cycle", "pause"])
    else if (source === "app") {
      var p = appPlayer
      if (p.canTogglePlaying) p.togglePlaying()
      else if (p.isPlaying) p.pause()
      else p.play()
    } else if (source === "remote") continueHere()
    else shuffleLibrary()
    return true
  }

  function next() {
    if (source === "local") send(["playlist-next", "force"])
    else if (source === "app" && appPlayer.canGoNext) appPlayer.next()
  }

  function previous() {
    // Like every player: back to the start first, the previous song second.
    if (source === "local") {
      if (localPosition > 3) send(["seek", 0, "absolute"])
      else send(["playlist-prev", "force"])
    } else if (source === "app" && appPlayer.canGoPrevious) appPlayer.previous()
  }

  function seek(seconds) {
    var s = Math.max(0, seconds)
    if (source === "local") {
      localPosition = s
      send(["seek", s, "absolute"])
    } else if (source === "app" && appPlayer.canSeek) {
      appPlayer.position = s
      appPosition = s
    }
  }

  function seekRelative(delta) { seek(position + delta) }

  function stop() {
    if (source === "local") {
      // mpv answers before it quits; onMpvGone then saves where it stopped.
      episodeSaveNext = true
      send(["get_property", "time-pos"], root.reqPosition)
      send(["quit"])
    }
    else if (source === "app") pauseApp()
  }

  function setVolume(v) {
    if (source === "app" && appPlayer && appPlayer.volumeSupported) {
      appPlayer.volume = Model.clamp(v / 100, 0, 1)
      return
    }
    volume = v
    send(["set_property", "volume", Math.round(Model.clamp(v, 0, 130))])
  }

  readonly property real shownVolume: source === "app" && appPlayer && appPlayer.volumeSupported
    ? appPlayer.volume * 100 : volume

  // ---- music videos -------------------------------------------------------------
  // The settings come from the bar widget's entry in shell.json; BarWidget
  // hands them over (applySettings), since a service is given none. With
  // videos off nothing is looked up or downloaded. `videoHidden` is Now's
  // button (or `v`): the video steps aside for now, but songs are still
  // fetched ahead, so showing it again is instant.

  property bool videosEnabled: true
  // Where a video comes from: "download" (whole, before it plays), "both"
  // (a watched episode's sound streams at once while its picture
  // downloads; a song's video downloads, its sound being Octo's anyway) or
  // "stream" (nothing downloaded: the picture streams in a window).
  property string videoSource: "both"
  readonly property string episodeSource: videoSource === "download" ? "file" : "stream"
  property int videoHeight: 480
  property int videoKeep: 60
  property int episodeVideoKeep: 1    // hour-long videos: few kept
  property bool videoHidden: false

  function applySettings(s) {
    s = s || {}
    videosEnabled = s.videos !== false
    videoSource = ["download", "both", "stream"].indexOf(s.videoSource) >= 0 ? s.videoSource : "both"
    var h = parseInt(s.videoHeight, 10)
    videoHeight = h > 0 ? Model.clamp(h, 144, 2160) : 480
    var k = parseInt(s.videoKeep, 10)
    videoKeep = k > 0 ? Model.clamp(k, 5, 1000) : 60
    var e = parseInt(s.episodeVideoKeep, 10)
    episodeVideoKeep = e > 0 ? Model.clamp(e, 1, 20) : 1
  }

  // cb(ok, result, error). `extra.refresh` turns the clip down for the next.
  function video(track, duration, extra, cb) {
    if (!videosEnabled || !track || !track.title || (Model.isEpisode(track) && track.video !== true)) {
      if (cb) cb(false, {}, "videos off")
      return
    }
    // An episode is never looked up here: only watchEpisode() does, when
    // asked. This finds the video it downloaded.
    if (Model.isEpisode(track)) {
      // Its picture: with the sound when that is the file playing, alone
      // when the sound streams.
      request("episodevideo", { id: track.id, title: track.title, show: track.show || track.artist || "",
                                duration: Math.round(track.duration || 0), height: videoHeight, keep: episodeVideoKeep,
                                fetch: videoSource === "stream" ? "none" : track.source === "stream" ? "v" : "av" }, cb)
      return
    }
    var args = { artist: track.artist || "", title: track.title || "", id: track.id || "",
                 duration: Math.round(duration), height: videoHeight, keep: videoKeep }
    if (extra && extra.refresh) args.refresh = true
    if (videoSource === "stream") args.stream = true
    request("video", args, cb)
  }

  // Pinned: the video plays in its own window in a corner of the screen,
  // panel open or closed, until it is unpinned or the music stops. The
  // corner and the screen hold for the session.
  property bool videoPinned: false
  property string videoCorner: "bottom-right"
  property string videoScreen: ""
  readonly property var videoCorners: ["top-left", "top-right", "bottom-right", "bottom-left"]

  function pinVideo() {
    var m = Hyprland.focusedMonitor
    videoScreen = m ? String(m.name || "") : ""
    videoHidden = false
    videoPinned = true
  }

  function unpinVideo() { videoPinned = false }

  function nextVideoCorner() {
    var i = videoCorners.indexOf(videoCorner)
    videoCorner = videoCorners[(i + 1) % videoCorners.length]
  }

  // Unpinned once the music has stopped for a moment: between two songs the
  // player may briefly have none.
  onHasMediaChanged: if (hasMedia) unpinTimer.stop(); else if (videoPinned) unpinTimer.restart()
  Timer {
    id: unpinTimer
    interval: 3000
    onTriggered: if (!root.hasMedia) root.videoPinned = false
  }

  // Streamed (the settings' Stream), the video plays in a window of its own.
  property bool videoWindowOpen: false
  LazyLoader {
    active: root.videosEnabled && root.videoSource === "stream"
    source: Qt.resolvedUrl("components/VideoWindow.qml")
    onItemChanged: if (item) item.octo = root
    onActiveChanged: if (!active) root.videoWindowOpen = false
  }

  LazyLoader {
    active: root.videoPinned && root.videosEnabled && root.videoSource !== "stream"
    source: Qt.resolvedUrl("components/PinnedVideo.qml")
    onItemChanged: if (item) item.octo = root
  }

  function setVideoOffset(track, offset, cb) {
    request("videooffset", { artist: track.artist || "", title: track.title || "", offset: offset }, cb)
  }

  // As a song starts, its video and the next song's are fetched, panel open
  // or not, so Now has them ready. Only once a length is known: the backend
  // lines a clip up against it, and keeps what it found.
  property string prefetchedFor: ""

  function prefetchVideos() {
    var c = current
    if (!videosEnabled || !configured || !playing || !c || !c.title || Model.isEpisode(c)) return
    var len = Math.round(duration > 0 ? duration : c.duration || 0)
    if (len <= 0) return
    var key = String(c.artist || "") + "\u001f" + String(c.title || "")
    if (key === prefetchedFor) return
    prefetchedFor = key
    video(c, len, null, null)
    var q = queue
    var nx = index >= 0 && index + 1 < q.length ? q[index + 1] : null
    if (nx && nx.title && nx.duration > 0 && !Model.isEpisode(nx)) video(nx, nx.duration, null, null)
  }

  onPlayingChanged: Qt.callLater(prefetchVideos)
  onDurationChanged: Qt.callLater(prefetchVideos)
  onVideosEnabledChanged: Qt.callLater(prefetchVideos)
  onIndexChanged: Qt.callLater(prefetchVideos)

  // ---- watchers -----------------------------------------------------------------
  // The panel counts itself in while open: only then (or while a video is
  // pinned) is the position polled, and the server's queue looked at every 30 s.

  property int watchers: 0

  function panelOpenChanged(open) {
    watchers = Math.max(0, watchers + (open ? 1 : -1))
    if (open) {
      if (!statusKnown) refreshStatus(function(ok) { if (ok) root.refreshServer(true) })
      else refreshServer(false)
    }
  }

  Timer {
    interval: 1000
    repeat: true
    // A pinned video follows the position too, panel closed or not.
    running: (root.watchers > 0 || root.videoPinned || root.videoWindowOpen) && root.playing
    triggeredOnStart: true
    onTriggered: {
      if (root.source === "local") root.send(["get_property", "time-pos"], root.reqPosition)
      else if (root.source === "app" && root.appPlayer) {
        root.appPlayer.positionChanged()
        root.appPosition = root.appPlayer.position || 0
      }
    }
  }

  Timer {
    interval: 30000
    repeat: true
    running: root.watchers > 0 && root.configured && root.source !== "local"
    onTriggered: root.refreshServer(false)
  }

  // ---- IPC: omarchy-shell lexcode.octo <fn> -------------------------------------

  IpcHandler {
    target: "octo"
    function playPause(): void { root.togglePause() }
    function next(): void { root.next() }
    function previous(): void { root.previous() }
    function stop(): void { root.stop() }
    function shuffle(): void { root.shuffleLibrary() }
    function continueHere(): void { root.continueHere() }
    function volumeUp(): void { root.setVolume(Math.min(100, Math.round(root.shownVolume) + 5)) }
    function volumeDown(): void { root.setVolume(Math.max(0, Math.round(root.shownVolume) - 5)) }
    function setVolume(percent: int): void { root.setVolume(Model.clamp(percent, 0, 100)) }
    function pinVideo(): void { if (root.videoPinned) root.unpinVideo(); else root.pinVideo() }
    function videoCorner(): void { root.nextVideoCorner() }
    function status(): string {
      var c = root.current
      return JSON.stringify({ source: root.source, playing: root.playing, id: c && c.id ? c.id : "",
        title: c ? c.title : "", artist: c ? c.artist : "", album: c ? c.album : "",
        position: Math.round(root.position), duration: Math.round(root.duration) })
    }
  }

  Component.onCompleted: {
    // Looks once for an mpv left playing by a previous shell. When none is
    // there the connect just fails; nothing retries until something plays.
    mpv.connected = true
    refreshStatus(function(ok) { if (ok) root.refreshServer(true) })
  }
}
