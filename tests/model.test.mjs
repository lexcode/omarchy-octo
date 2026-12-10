// Tests for OctoModel.js: node --test tests/
import { test } from "node:test"
import assert from "node:assert/strict"
import { readFileSync, readdirSync } from "node:fs"
import { dirname, join } from "node:path"
import { fileURLToPath } from "node:url"

const root = join(dirname(fileURLToPath(import.meta.url)), "..")
const source = readFileSync(join(root, "OctoModel.js"), "utf8").replace(/^\.pragma library/m, "")
const mod = { exports: {} }
new Function("module", source)(mod)
const M = mod.exports

test("fold evens out case, accents and punctuation", () => {
  assert.equal(M.fold("Beyoncé — Halo (Live)"), "beyonce halo live")
  assert.equal(M.fold("  Go   Easy "), "go easy")
  assert.equal(M.fold("宇多田ヒカル"), "宇多田ヒカル")
})

test("matchSong finds a player's song in the server queue", () => {
  const queue = [
    { id: "a", title: "Flower In A Hurricane", artist: "Grand Theft Auto VI" },
    { id: "b", title: "Starting From Zero (feat. Michael McDonald)", artist: "Grand Theft Auto VI" },
  ]
  assert.equal(M.matchSong("Starting From Zero (feat. Michael McDonald)", "Grand Theft Auto VI", queue).id, "b")
  assert.equal(M.matchSong("starting from zero feat michael mcdonald", "grand theft auto vi", queue).id, "b")
  // A player may show the first artist; the server may list more.
  assert.equal(M.matchSong("Go", "A", [{ id: "c", title: "Go", artist: "A & B" }]).id, "c")
  // Same title, other artist: another player's song, not Octo's.
  assert.equal(M.matchSong("Flower In A Hurricane", "Someone Else", queue), null)
  assert.equal(M.matchSong("", "x", queue), null)
  assert.equal(M.matchSong("Untitled", "Unknown Artist", [{ id: "d", title: "Untitled", artist: "" }]).id, "d")
})

test("Octo Player is known by its MPRIS identity", () => {
  assert.ok(M.isOctoApp("Octo", "octo-Octo"))
  assert.ok(M.isOctoApp("Octo Player", ""))
  assert.ok(M.isOctoApp("", "octo"))
  assert.ok(!M.isOctoApp("Chrome", ""))
  assert.ok(!M.isOctoApp("Octopus Radio", "octopus"))
  assert.ok(!M.isOctoApp("mpv", "mpv"))
})

test("own mpv is never taken for another player", () => {
  assert.ok(M.isMpvIdentity("mpv", ""))
  assert.ok(M.isMpvIdentity("mpv Media Player", ""))
  assert.ok(!M.isMpvIdentity("Chrome", "google-chrome"))
  assert.ok(!M.isMpvIdentity("Chromium", ""))
})

test("pickSource: which player the widget follows", () => {
  const base = { localPlaying: false, appPlaying: false, lastActive: "", hasLocal: false, hasApp: false, hasRemote: false }
  const cases = [
    [{}, ""],
    [{ hasRemote: true }, "remote"],
    [{ localPlaying: true, hasLocal: true, appPlaying: true, hasApp: true }, "local"],
    [{ appPlaying: true, hasApp: true, hasLocal: true }, "app"],
    [{ hasLocal: true, hasApp: true, lastActive: "app" }, "app"],
    [{ hasLocal: true, hasApp: true, lastActive: "local" }, "local"],
    [{ hasLocal: true, hasApp: true }, "local"],
    [{ hasApp: true, lastActive: "local" }, "app"],
    [{ hasApp: true, hasRemote: true }, "app"],
  ]
  for (const [s, want] of cases) assert.equal(M.pickSource({ ...base, ...s }), want, JSON.stringify(s))
})

test("formatTime", () => {
  assert.equal(M.formatTime(0), "0:00")
  assert.equal(M.formatTime(65.9), "1:05")
  assert.equal(M.formatTime(3725), "1:02:05")
  assert.equal(M.formatTime(-4), "0:00")
})

test("lyricIndex follows synced lines", () => {
  const lines = [{ t: 0, text: "a" }, { t: 5, text: "b" }, { t: 9, text: "c" }]
  assert.equal(M.lyricIndex(lines, 0), 0)
  assert.equal(M.lyricIndex(lines, 6), 1)
  assert.equal(M.lyricIndex(lines, 100), 2)
  assert.equal(M.lyricIndex([{ t: -1, text: "plain" }], 3), -1)
})

test("sectionRows caps, expands and skips empty sections", () => {
  const rows = M.sectionRows([
    { key: "a", title: "A", items: [1, 2, 3].map(i => ({ id: i })), cap: 2 },
    { key: "empty", title: "E", items: [] },
    { key: "b", title: "", items: [{ id: 9 }] },
  ], {}, "Show all")
  assert.deepEqual(rows.map(r => r.kind), ["header", "item", "item", "more", "item"])
  const open = M.sectionRows([{ key: "a", title: "A", items: [{}, {}, {}], cap: 2 }], { a: true }, "x")
  assert.equal(open.filter(r => r.kind === "item").length, 3)
})

test("songsAround plays the section from the chosen song", () => {
  const rows = M.sectionRows([
    { key: "artists", title: "Artists", items: [{ type: "artist", id: "ar" }] },
    { key: "songs", title: "Songs", items: [{ type: "song", id: "s1" }, { type: "song", id: "s2" }] },
  ], {}, "")
  const around = M.songsAround(rows, 4)
  assert.deepEqual(around.songs.map(s => s.id), ["s1", "s2"])
  assert.equal(around.index, 1)
  assert.equal(M.songsAround(rows, 1).index, -1)
})

test("stepCursor skips headers", () => {
  const rows = [{ kind: "header" }, { kind: "item" }, { kind: "header" }, { kind: "item" }]
  assert.equal(M.stepCursor(rows, 1, 1), 3)
  assert.equal(M.stepCursor(rows, 3, -1), 1)
  assert.equal(M.stepCursor(rows, 3, 1), 3)
  assert.equal(M.firstSelectable(rows), 1)
})

test("queue edits", () => {
  assert.deepEqual(M.removeAt([1, 2, 3], 1), [1, 3])
  assert.deepEqual(M.moveItem([1, 2, 3], 0, 2), [2, 3, 1])
  assert.deepEqual(M.queueIds([{ id: "a" }, null, { id: "b" }]), ["a", "b"])
})

test("plain neutralises markup for tooltip sinks", () => {
  const out = M.plain('<img src="https://example.invalid/t"> & <b>x</b>')
  assert.ok(!out.includes("<") && !out.includes(">") && !out.includes("&"))
})

test("every QML Text shows plain text", () => {
  const files = ["BarWidget.qml", "Panel.qml", "Service.qml",
    ...readdirSync(join(root, "components")).map(f => join("components", f))]
  for (const f of files) {
    const qml = readFileSync(join(root, f), "utf8")
    const re = /\bText\s*\{/g
    let m
    while ((m = re.exec(qml))) {
      // The block up to its closing brace at the same depth.
      let depth = 0, i = m.index + m[0].length - 1, end = i
      for (; i < qml.length; i++) {
        if (qml[i] === "{") depth++
        else if (qml[i] === "}" && --depth === 0) { end = i; break }
      }
      const block = qml.slice(m.index, end)
      assert.ok(/textFormat:\s*Text\.PlainText/.test(block), `${f}: Text without PlainText at ${qml.slice(0, m.index).split("\n").length}`)
    }
  }
})

test("translations: every key used exists in en.json", () => {
  const en = JSON.parse(readFileSync(join(root, "i18n", "en.json"), "utf8"))
  const files = ["BarWidget.qml", "Panel.qml", ...readdirSync(join(root, "components")).map(f => join("components", f))]
  for (const f of files) {
    const qml = readFileSync(join(root, f), "utf8")
    for (const m of qml.matchAll(/\.t\("([a-zA-Z.]+)"\)/g)) assert.ok(m[1] in en, `${f}: missing ${m[1]}`)
    for (const m of qml.matchAll(/\.tn\("([a-zA-Z.]+)"/g)) assert.ok(m[1] in en, `${f}: missing ${m[1]}`)
  }
})

test("a station asks for more near the end of its queue", () => {
  assert.ok(M.needsMore(10, 7, "st"))
  assert.ok(!M.needsMore(10, 6, "st"))
  assert.ok(!M.needsMore(10, 9, ""))
  assert.ok(!M.needsMore(10, -1, "st"))
})

test("downloadsBusy: anything not done or failed", () => {
  assert.ok(M.downloadsBusy([{ state: "done" }, { state: "searching" }]))
  assert.ok(!M.downloadsBusy([{ state: "done" }, { state: "failed" }]))
  assert.ok(!M.downloadsBusy([]))
})

test("every row type has a glyph", () => {
  for (const t of ["song", "album", "artist", "playlist", "station", "chart", "genre", "download"]) assert.ok(M.GLYPHS[t], t)
})

test("v hides or shows the video, [ and ] move it back or ahead", () => {
  assert.equal(M.keyAction("v"), "video")
  assert.equal(M.keyAction("["), "videoBack")
  assert.equal(M.keyAction("]"), "videoAhead")
  assert.equal(M.keyAction("V"), "")
})

const song = (id) => ({ type: "song", id })
const ep = (id) => ({ type: "episode", id })

test("episodes never go to Octo's queue", () => {
  const q = [song("a"), ep("ep-1"), song("b"), song("c")]
  assert.deepEqual(M.queueIds(q), ["a", "b", "c"])
  assert.deepEqual(M.serverQueue(q, 2), { ids: ["a", "b", "c"], index: 1 })
  assert.deepEqual(M.serverQueue(q, 0), { ids: ["a", "b", "c"], index: 0 })
  assert.equal(M.serverQueue(q, 1), null)
  assert.equal(M.serverQueue([ep("ep-1")], 0), null)
  assert.equal(M.serverQueue(q, -1), null)
})

test("an episode plays on its own", () => {
  const rows = M.itemRows([ep("ep-1"), ep("ep-2")])
  assert.deepEqual(M.songsAround(rows, 1), { songs: [rows[1].item], index: 0 })
  assert.ok(M.isEpisode(ep("x")) && !M.isEpisode(song("x")) && !M.isEpisode(null))
})

test("an episode resumes where it was left", () => {
  assert.equal(M.resumeAt({ position: 600, played: false }, 3600), 600)
  assert.equal(M.resumeAt({ position: 600, played: true }, 3600), 0)
  assert.equal(M.resumeAt({ position: 3, played: false }, 3600), 0)
  assert.equal(M.resumeAt({ position: 3598, played: false }, 3600), 0)
  assert.equal(M.resumeAt(null, 0), 0)
  // What was saved since wins over what the list loaded.
  assert.deepEqual(M.episodeState({ position: 10, played: false }, { position: 0, played: true }), { position: 0, played: true })
  assert.deepEqual(M.episodeState({ position: "12", played: "yes" }), { position: 12, played: false })
})

test("the podcast field tells a feed, an OPML file and a search apart", () => {
  assert.equal(M.podcastInput(" https://feeds.example.invalid/x ").kind, "url")
  assert.equal(M.podcastInput("~/Downloads/subs.opml").kind, "opml")
  assert.equal(M.podcastInput("/home/me/podcasts.xml").kind, "opml")
  assert.equal(M.podcastInput("file:///etc/passwd").kind, "search")
  assert.equal(M.podcastInput("hard fork").kind, "search")
  assert.equal(M.podcastInput("  ").kind, "")
  assert.equal(M.keyAction("6"), "tab:podcasts")
})

test("a watched episode's position is kept in its audio's time", () => {
  const ep = { type: "episode", duration: 3000, videoDuration: 3300, video: true }
  assert.equal(M.toPlayTime(ep, 1000), 1100)
  assert.equal(M.toAudioTime(ep, 1100), 1000)
  // Listened to, or a length unknown: the same time.
  assert.equal(M.toPlayTime({ ...ep, video: false }, 1000), 1000)
  assert.equal(M.toAudioTime({ ...ep, duration: 0 }, 1100), 1100)
  assert.equal(M.toPlayTime(null, 5), 5)
})
