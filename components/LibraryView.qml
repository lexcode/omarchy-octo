import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "../OctoModel.js" as Model

// Your library: playlists, liked songs, albums, artists, recently played,
// and the downloads Octo does for you (what you kept). A filter narrows the
// list as you type. h / l (or the chips) switch lists.
Item {
  id: root

  property var octo: null
  property var tr: null
  property color foreground: Commons.Color.foreground
  property bool active: false

  readonly property alias results: list
  readonly property alias field: filter
  readonly property bool inputFocused: filter.activeFocus

  readonly property var kinds: ["playlists", "liked", "albums", "artists", "recent", "downloads"]
  property string kind: "playlists"
  property var loaded: ({})         // kind -> { items, more, at }
  property string loadingKind: ""

  signal activated(var row, int index)
  signal menuRequested(var row, int index)
  signal leftField()

  function t(key) { return tr ? tr.t(key) : key }

  function load(k, force) {
    if (!octo || loadingKind === k) return
    var have = loaded[k]
    // Downloads move fast; the other lists are kept a few minutes.
    if (have && !force && Date.now() - have.at < (k === "downloads" ? 5000 : 3 * 60 * 1000)) return
    loadingKind = k
    octo.request("library", { kind: k }, function(ok, r, err) {
      if (root.loadingKind === k) root.loadingKind = ""
      if (!ok) { list.errorText = err; return }
      list.errorText = ""
      root.store(k, { items: r.items || [], more: r.more === true, at: Date.now() })
    })
  }

  function loadMore() {
    var have = loaded.albums
    if (!have || !have.more || loadingKind === "albums") return
    loadingKind = "albums"
    octo.request("library", { kind: "albums", offset: have.items.length }, function(ok, r, err) {
      root.loadingKind = ""
      if (!ok) { root.octo.say(err); return }
      root.store("albums", { items: have.items.concat(r.items || []), more: r.more === true, at: have.at })
    })
  }

  function store(k, value) {
    var copy = {}
    for (var key in loaded) copy[key] = loaded[key]
    copy[k] = value
    loaded = copy
  }

  function setKind(k) {
    if (kinds.indexOf(k) < 0) return
    kind = k
    list.cursorIndex = -1
    load(k, false)
  }

  // h / l
  function horizontal(dx) {
    var i = kinds.indexOf(kind) + (dx > 0 ? 1 : -1)
    setKind(kinds[(i + kinds.length) % kinds.length])
  }

  onActiveChanged: if (active) load(kind, false)

  // Liked songs and downloads reload when a song is liked, unliked or kept
  // anywhere.
  Connections {
    target: root.octo
    function onStarToggled() {
      if (root.loaded.liked) root.load("liked", true)
      if (root.loaded.downloads) root.load("downloads", true)
    }
  }

  // Downloads under way are looked at again every few seconds while shown.
  Timer {
    interval: 4000
    repeat: true
    running: root.active && root.kind === "downloads" && !!root.loaded.downloads
      && Model.downloadsBusy(root.loaded.downloads.items)
    onTriggered: root.load("downloads", true)
  }

  readonly property var rows: {
    var have = loaded[kind]
    if (!have) return []
    var shown = Model.filterItems(have.items, filter.text)
    var lead = []
    if (kind === "liked" && have.items.length > 0 && filter.text === "") {
      lead = [{ type: "action", id: "liked:play", title: t("action.playAll"), glyph: "\u{F040A}" },
              { type: "action", id: "liked:shuffle", title: t("action.shuffle"), glyph: "\u{F049F}" }]
    }
    var rows = Model.sectionRows([
      { key: "actions", title: "", items: lead },
      { key: kind, title: "", items: shown }
    ], {}, "")
    if (kind === "albums" && have.more && filter.text === "") rows.push({ kind: "more", key: "albums", title: t("action.loadMore") })
    return rows
  }

  Row {
    id: chips
    width: parent.width
    spacing: Style.space(4)

    Repeater {
      model: root.kinds
      Button {
        required property string modelData
        text: root.t("library." + modelData)
        selected: root.kind === modelData
        foreground: root.foreground
        fontSize: Style.font.bodySmall
        onClicked: root.setKind(modelData)
      }
    }
  }

  TextField {
    id: filter
    anchors.top: chips.bottom
    anchors.topMargin: Style.space(8)
    width: parent.width
    foreground: root.foreground
    placeholderText: root.t("library.filter")
    font.family: Style.font.family
    font.pixelSize: Style.font.bodySmall
    Keys.onPressed: function(event) {
      if (event.key === Qt.Key_Down || event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Tab) {
        if (list.cursorIndex < 0) list.moveCursor(1)
        root.leftField()
        event.accepted = true
      } else if (event.key === Qt.Key_Escape) {
        root.leftField()
        event.accepted = true
      }
    }
  }

  ResultList {
    id: list
    anchors.top: filter.bottom
    anchors.topMargin: Style.space(8)
    anchors.bottom: parent.bottom
    width: parent.width
    octo: root.octo
    tr: root.tr
    foreground: root.foreground
    rows: root.rows
    loading: root.loadingKind === root.kind && !root.loaded[root.kind]
    emptyText: filter.text !== "" ? root.t("library.noMatch") : root.t("library.empty." + root.kind)
    onActivated: function(row, i) {
      if (row.kind === "more") { root.loadMore(); return }
      if (row.item && row.item.type === "action") {
        var liked = root.loaded.liked ? root.loaded.liked.items : []
        if (row.item.id === "liked:play") root.octo.playSongs(liked, 0)
        else if (row.item.id === "liked:shuffle") root.octo.playSongs(liked, 0, { shuffle: true })
        return
      }
      root.activated(row, i)
    }
    onMenuRequested: function(row, i) { root.menuRequested(row, i) }
  }
}
