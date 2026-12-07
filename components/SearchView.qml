import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "../OctoModel.js" as Model

// Search the library as you type: artists, albums and songs, like the web
// app's search. A section that is long shows a few rows and "Show all".
Item {
  id: root

  property var octo: null
  property var tr: null
  property color foreground: Commons.Color.foreground

  readonly property alias field: input
  readonly property alias results: list
  readonly property bool inputFocused: input.activeFocus

  property var found: null
  property string searched: ""
  property var expanded: ({})
  property int seq: 0

  signal activated(var row, int index)
  signal menuRequested(var row, int index)
  signal leftField()

  function t(key) { return tr ? tr.t(key) : key }

  function run() {
    var q = input.text.trim()
    if (q === searched) return
    searched = q
    expanded = ({})
    if (!q) { found = null; return }
    var mine = ++seq
    list.loading = true
    octo.request("search", { q: q }, function(ok, r, err) {
      if (mine !== root.seq) return
      list.loading = false
      list.errorText = ok ? "" : err
      root.found = ok ? r : null
      list.cursorIndex = -1
    })
  }

  function expand(key) { expanded = Model.withKey(expanded, key) }

  readonly property var rows: {
    var f = found
    if (!f) return []
    return Model.sectionRows([
      { key: "artists", title: t("section.artists"), items: f.artists, cap: 3 },
      { key: "albums", title: t("section.albums"), items: f.albums, cap: 4 },
      { key: "songs", title: t("section.songs"), items: f.songs }
    ], expanded, t("action.showAll"))
  }

  Timer { id: debounce; interval: 280; onTriggered: root.run() }

  TextField {
    id: input
    width: parent.width
    foreground: root.foreground
    placeholderText: root.t("search.placeholder")
    font.family: Style.font.family
    font.pixelSize: Style.font.body
    onTextChanged: debounce.restart()
    Keys.onPressed: function(event) {
      if (event.key === Qt.Key_Down || event.key === Qt.Key_Tab) {
        root.run()
        list.moveCursor(1)
        root.leftField()
        event.accepted = true
      } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
        root.run()
        if (list.cursorIndex < 0) list.moveCursor(1)
        root.leftField()
        event.accepted = true
      } else if (event.key === Qt.Key_Escape) {
        // Leaves the field with the search kept; the next Esc closes.
        root.leftField()
        event.accepted = true
      }
    }
  }

  ResultList {
    id: list
    anchors.top: input.bottom
    anchors.topMargin: Style.space(10)
    anchors.bottom: parent.bottom
    width: parent.width
    octo: root.octo
    tr: root.tr
    foreground: root.foreground
    rows: root.rows
    emptyText: root.searched === "" ? root.t("search.hint") : root.t("search.none").arg(root.searched)
    onActivated: function(row, i) {
      if (row.kind === "more") { root.expand(row.key); return }
      root.activated(row, i)
    }
    onMenuRequested: function(row, i) { root.menuRequested(row, i) }
  }
}
