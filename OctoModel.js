.pragma library

// Pure helpers shared by the service and the views. No QML types here, so
// tests/model.test.mjs can run them under node.

var PLUGIN_ID = "lexcode.octo"
var CLIENT = "omarchy-octo"

// What every player identity that is mpv looks like over MPRIS: the plugin's
// own mpv shows up there too (mpv-mpris), and is followed over its socket.
function isMpvIdentity(identity, desktopEntry) {
  return /(^|\W)mpv(\W|$)/i.test(String(identity || "")) || String(desktopEntry || "") === "mpv"
}

// The glyph of each kind of row (Material Design Icons in the Nerd Font).
var GLYPHS = {
  song: "\u{F0387}", album: "\u{F0025}", artist: "\u{F0803}", playlist: "\u{F0CB8}",
  station: "\u{F043B}", chart: "\u{F012A}", genre: "\u{F04FC}", download: "\u{F0B8F}",
  radio: "\u{F0439}", action: "\u{F049F}", podcast: "\u{F0994}", episode: "\u{F036C}"
}

// A podcast episode: the widget's own, played from its feed's host. Never
// starred, scrobbled, kept or saved to Octo's queue.
function isEpisode(item) {
  return !!item && item.type === "episode"
}

// Octo Player, Octo's own desktop app, as it shows itself over MPRIS
// (identity "Octo", desktop entry "octo-Octo"). It is followed whatever it
// plays: every song it plays is an Octo song.
function isOctoApp(identity, desktopEntry) {
  return /^octo( player)?$/i.test(String(identity || "").trim()) || /^octo([-.]|$)/i.test(String(desktopEntry || ""))
}

// Title and artist folded so a player's MPRIS text matches the
// server's: case, accents, punctuation and spacing differences go.
function fold(value) {
  var s = String(value || "").toLowerCase()
  if (typeof s.normalize === "function") s = s.normalize("NFKD").replace(/[̀-ͯ]/g, "")
  // Latin letters and digits, and any character past Latin-1 (other scripts)
  // except general punctuation, symbols and CJK punctuation.
  return s.replace(/[ -⯿　-〿︰-﹏＀-／]/g, " ")
    .replace(/[^0-9a-zÀ-￿]+/g, " ").replace(/\s+/g, " ").trim()
}

// The song of `songs` that a player showing title/artist is playing, or null.
// A player may show only the first of a song's artists,
// so the artist only has to be part of the server's artist text.
function matchSong(title, artist, songs) {
  var t = fold(title)
  if (!t || !songs) return null
  var a = fold(artist)
  var titleOnly = null
  for (var i = 0; i < songs.length; i++) {
    var s = songs[i]
    if (!s || fold(s.title) !== t) continue
    var sa = fold(s.artist)
    if (!a || !sa || sa === a || sa.indexOf(a) >= 0 || a.indexOf(sa) >= 0) return s
    if (!titleOnly) titleOnly = s
  }
  // "Unknown Artist" in a player is an empty artist on the server.
  return a === "unknown artist" ? titleOnly : null
}

function indexOfId(songs, id) {
  if (!songs || !id) return -1
  for (var i = 0; i < songs.length; i++) if (songs[i] && songs[i].id === id) return i
  return -1
}

// Which player the widget follows: "local" (mpv), "app" (Octo Player or a web player over MPRIS),
// "remote" (only the server's saved queue) or "". What plays wins; then the
// one used last; then whichever has a song.
// s: { localPlaying, appPlaying, lastActive, hasLocal, hasApp, hasRemote }
function pickSource(s) {
  if (s.localPlaying) return "local"
  if (s.appPlaying) return "app"
  if (s.lastActive === "local" && s.hasLocal) return "local"
  if (s.lastActive === "app" && s.hasApp) return "app"
  if (s.hasLocal) return "local"
  if (s.hasApp) return "app"
  if (s.hasRemote) return "remote"
  return ""
}

// m:ss or h:mm:ss, never negative.
function formatTime(seconds) {
  var s = Math.max(0, Math.floor(Number(seconds) || 0))
  var h = Math.floor(s / 3600)
  var m = Math.floor((s % 3600) / 60)
  var r = s % 60
  var rs = (r < 10 ? "0" : "") + r
  if (h > 0) return h + ":" + (m < 10 ? "0" : "") + m + ":" + rs
  return m + ":" + rs
}

function clamp(v, lo, hi) { return Math.max(lo, Math.min(hi, v)) }

// The line of synced lyrics at `position` seconds: the last one started.
function lyricIndex(lines, position) {
  if (!lines || lines.length === 0) return -1
  var found = -1
  for (var i = 0; i < lines.length; i++) {
    if (lines[i].t < 0) return -1
    if (lines[i].t <= position + 0.15) found = i
    else break
  }
  return found
}

// Rows for a list view out of sections { key, title, items, cap }: a header
// row (none when the title is empty), then the items. A section with a cap
// shows that many and a "more" row titled `moreTitle`, unless
// `expanded[key]`.
function sectionRows(sections, expanded, moreTitle) {
  var rows = []
  var ex = expanded || {}
  for (var i = 0; i < (sections || []).length; i++) {
    var sec = sections[i]
    if (!sec || !sec.items || sec.items.length === 0) continue
    if (sec.title) rows.push({ kind: "header", key: sec.key, title: sec.title })
    var cap = sec.cap > 0 && !ex[sec.key] ? sec.cap : 0
    var n = cap > 0 ? Math.min(cap, sec.items.length) : sec.items.length
    for (var j = 0; j < n; j++) rows.push({ kind: "item", item: sec.items[j], section: sec.key })
    if (n < sec.items.length) rows.push({ kind: "more", key: sec.key, title: moreTitle || "More" })
  }
  return rows
}

function withKey(map, key) {
  var copy = {}
  for (var k in map || {}) copy[k] = map[k]
  copy[key] = true
  return copy
}

// The songs of the row's section and where the row is in them: what plays
// when a song is chosen in a list (the album from that song on, and so on).
// An episode plays on its own: the show's older ones are not what comes next.
function songsAround(rows, index) {
  var row = rows && rows[index]
  if (row && isEpisode(row.item)) return { songs: [row.item], index: 0 }
  if (!row || !row.item || row.item.type !== "song") return { songs: [], index: -1 }
  var songs = []
  var at = -1
  for (var i = 0; i < rows.length; i++) {
    var r = rows[i]
    if (r.kind !== "item" || !r.item || r.item.type !== "song" || r.section !== row.section) continue
    if (i === index) at = songs.length
    songs.push(r.item)
  }
  return { songs: songs, index: at }
}

function itemRows(list) {
  var rows = []
  for (var i = 0; i < (list || []).length; i++) rows.push({ kind: "item", item: list[i] })
  return rows
}

function isSelectable(row) {
  return !!row && row.kind !== "header"
}

// The next selectable row from `from` in direction `delta`; `from` when none.
function stepCursor(rows, from, delta) {
  if (!rows || rows.length === 0) return -1
  var i = from
  var step = delta < 0 ? -1 : 1
  var moves = Math.abs(delta) || 1
  var last = from
  while (moves > 0) {
    i += step
    if (i < 0 || i >= rows.length) break
    if (isSelectable(rows[i])) { last = i; moves-- }
  }
  if (last < 0) return firstSelectable(rows)
  return last
}

function firstSelectable(rows) {
  for (var i = 0; i < (rows || []).length; i++) if (isSelectable(rows[i])) return i
  return -1
}

function lastSelectable(rows) {
  for (var i = (rows || []).length - 1; i >= 0; i--) if (isSelectable(rows[i])) return i
  return -1
}

// Case-insensitive filter over title and subtitle-ish fields.
function filterItems(list, query) {
  var q = fold(query)
  if (!q) return list || []
  var out = []
  for (var i = 0; i < (list || []).length; i++) {
    var it = list[i]
    var hay = fold([it.title, it.artist, it.album, it.subtitle].join(" "))
    if (hay.indexOf(q) >= 0) out.push(it)
  }
  return out
}

// Whether a station's queue needs its next songs: playing one of its last
// three.
function needsMore(length, index, station) {
  return !!station && index >= 0 && length - index <= 3
}

// Whether any download is still on its way (not done, not failed).
function downloadsBusy(list) {
  for (var i = 0; i < (list || []).length; i++) {
    var st = list[i] && list[i].state
    if (st && st !== "done" && st !== "failed") return true
  }
  return false
}

// The ids sent to Octo (savePlayQueue, a station's next songs): songs only.
function queueIds(queue) {
  var ids = []
  for (var i = 0; i < (queue || []).length; i++) if (queue[i] && queue[i].id && !isEpisode(queue[i])) ids.push(queue[i].id)
  return ids
}

// What is saved to Octo as the queue: its songs, and where the one playing
// is among them; null while an episode plays, or with no songs at all.
function serverQueue(queue, index) {
  var q = queue || []
  if (index < 0 || index >= q.length || isEpisode(q[index])) return null
  var at = queueIds(q.slice(0, index)).length
  var ids = queueIds(q)
  return ids.length > 0 ? { ids: ids, index: at } : null
}

// Where an episode stands: the item's word, unless one saved since says
// otherwise. { position, played }
function episodeState(item, saved) {
  var s = saved || item || {}
  return { position: Math.max(0, Number(s.position) || 0), played: s.played === true }
}

// Where an episode starts: where it was left, unless it was played (then
// from the start) or barely begun.
function resumeAt(state, duration) {
  var p = state && !state.played ? Number(state.position) || 0 : 0
  if (p < 5) return 0
  if (duration > 0 && p > duration - 5) return 0
  return p
}

// An episode being watched plays its video, which runs longer or shorter
// than the feed's audio (other ads, or none). Where the listener is stays
// in the audio's time, so it holds whichever one plays next; these turn a
// position from one into the other, in proportion.
function videoScale(item) {
  var a = item ? Number(item.duration) || 0 : 0
  var v = item ? Number(item.videoDuration) || 0 : 0
  return item && item.video === true && a > 0 && v > 0 ? v / a : 1
}

// To a tenth of a second, as the helper keeps it.
function toPlayTime(item, position) { return Math.round((Number(position) || 0) * videoScale(item) * 10) / 10 }
function toAudioTime(item, position) { return Math.round((Number(position) || 0) / videoScale(item) * 10) / 10 }

// What the podcast field holds: a feed address, an OPML file to import, or
// words to search for.
function podcastInput(text) {
  var s = String(text || "").trim()
  if (!s) return { kind: "", value: "" }
  if (/^https?:\/\/\S+$/i.test(s)) return { kind: "url", value: s }
  if (/^(\/|~\/)\S.*\.(opml|xml)$/i.test(s)) return { kind: "opml", value: s }
  return { kind: "search", value: s }
}

function removeAt(list, index) {
  var copy = (list || []).slice()
  if (index >= 0 && index < copy.length) copy.splice(index, 1)
  return copy
}

function moveItem(list, from, to) {
  var copy = (list || []).slice()
  if (from < 0 || from >= copy.length || to < 0 || to >= copy.length) return copy
  var it = copy.splice(from, 1)[0]
  copy.splice(to, 0, it)
  return copy
}

// Plain text for any sink that might read markup: tooltips and notifications
// built by the shell. Angle brackets and ampersands become look-alikes.
function plain(value) {
  return String(value === undefined || value === null ? "" : value)
    .replace(/&/g, "＆").replace(/</g, "‹").replace(/>/g, "›")
}

// The key a typed character runs in the panel, or "" for none.
var KEYS = {
  "1": "tab:now", "2": "tab:search", "3": "tab:library", "4": "tab:home", "5": "tab:explore", "6": "tab:podcasts",
  "/": "search", "j": "down", "k": "up", "g": "top", "G": "bottom",
  "n": "playNext", "a": "addToQueue", "L": "like", "A": "artist", "o": "album",
  "m": "menu", ".": "menu", "s": "shuffle", "r": "repeat", "x": "remove", "R": "radio",
  "h": "left", "l": "right", "y": "pane", "c": "continueHere", "J": "moveDown", "K": "moveUp",
  "v": "video", "[": "videoBack", "]": "videoAhead"
}

function keyAction(text) {
  return Object.prototype.hasOwnProperty.call(KEYS, text) ? KEYS[text] : ""
}

if (typeof module !== "undefined") module.exports = {
  GLYPHS: GLYPHS, isEpisode: isEpisode, serverQueue: serverQueue, episodeState: episodeState, resumeAt: resumeAt,
  podcastInput: podcastInput, toPlayTime: toPlayTime, toAudioTime: toAudioTime,
  isMpvIdentity: isMpvIdentity, isOctoApp: isOctoApp, fold: fold, matchSong: matchSong, indexOfId: indexOfId, pickSource: pickSource,
  formatTime: formatTime, clamp: clamp, lyricIndex: lyricIndex, sectionRows: sectionRows,
  withKey: withKey, songsAround: songsAround,
  itemRows: itemRows, isSelectable: isSelectable, stepCursor: stepCursor,
  firstSelectable: firstSelectable, lastSelectable: lastSelectable, filterItems: filterItems,
  queueIds: queueIds, needsMore: needsMore, downloadsBusy: downloadsBusy, removeAt: removeAt, moveItem: moveItem, plain: plain, keyAction: keyAction
}
