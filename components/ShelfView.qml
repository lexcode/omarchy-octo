import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "../OctoModel.js" as Model

// Home and Explore: shelves the helper puts together from the server (mixes
// made for you, recently played and added, most played; Discover Weekly,
// moods, albums to explore, genres). Loaded when first shown, then again
// when older than five minutes.
Item {
  id: root

  property var octo: null
  property var tr: null
  property color foreground: Commons.Color.foreground
  property string command: "home"
  property bool active: false
  property var leading: []          // action rows above the shelves
  property var caps: ({})           // rows a shelf shows before "Show all"

  readonly property alias results: list

  property var sections: []
  property var expanded: ({})
  property double loadedAt: 0
  property bool failed: false

  signal activated(var row, int index)
  signal menuRequested(var row, int index)

  function t(key) { return tr ? tr.t(key) : key }

  function load(force) {
    if (!octo || list.loading) return
    if (!force && loadedAt > 0 && Date.now() - loadedAt < 5 * 60 * 1000) return
    list.loading = sections.length === 0
    octo.request(command, {}, function(ok, r, err) {
      list.loading = false
      list.errorText = ok ? "" : err
      if (!ok) return
      root.sections = r.sections || []
      root.loadedAt = Date.now()
    })
  }

  onActiveChanged: if (active) load(false)
  onOctoChanged: if (active) load(false)

  readonly property var rows: {
    var secs = []
    if (leading.length > 0) secs.push({ key: "actions", title: "", items: leading })
    for (var i = 0; i < sections.length; i++) {
      var s = sections[i]
      secs.push({ key: s.key, title: t("section." + s.key), items: s.items, cap: caps[s.key] || 5 })
    }
    return Model.sectionRows(secs, expanded, t("action.showAll"))
  }

  ResultList {
    id: list
    anchors.fill: parent
    octo: root.octo
    tr: root.tr
    foreground: root.foreground
    rows: root.rows
    emptyText: root.t("state.empty")
    onActivated: function(row, i) {
      if (row.kind === "more") { root.expanded = Model.withKey(root.expanded, row.key); return }
      root.activated(row, i)
    }
    onMenuRequested: function(row, i) { root.menuRequested(row, i) }
  }
}
