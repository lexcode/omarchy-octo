import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "../OctoModel.js" as Model

// Podcasts: the widget's own, fetched from their feeds (Octo and Navidrome
// have none). The field takes a feed address to subscribe to, the path of an
// OPML file to import, or a name to search Apple's directory for; under it
// the newest episodes across the shows, then the shows. A show opens as a
// page; an episode plays on its own. Loaded when first shown, then again when
// older than five minutes (the helper keeps each feed an hour).
Item {
  id: root

  property var octo: null
  property var tr: null
  property color foreground: Commons.Color.foreground
  property bool active: false

  readonly property alias results: list
  readonly property alias field: input
  readonly property bool inputFocused: input.activeFocus

  property var shows: []
  property var latest: []
  property var found: null          // search results, until the field is cleared
  property string searched: ""
  property var expanded: ({})
  property double loadedAt: 0
  property bool busy: false
  property int seq: 0

  signal activated(var row, int index)
  signal menuRequested(var row, int index)
  signal leftField()

  function t(key) { return tr ? tr.t(key) : key }

  // `refresh` fetches every feed again, not the hour-old copies.
  function load(force, refresh) {
    if (!octo) return
    if (!force && loadedAt > 0 && Date.now() - loadedAt < 5 * 60 * 1000) return
    var mine = ++seq
    list.loading = shows.length === 0
    octo.request("podcasts", { refresh: refresh === true }, function(ok, r, err) {
      if (mine !== root.seq) return
      list.loading = false
      list.errorText = ok ? "" : err
      if (!ok) return
      root.shows = r.shows || []
      root.latest = r.latest || []
      root.loadedAt = Date.now()
    })
  }

  function focusField() {
    input.forceActiveFocus()
    input.selectAll()
  }

  // Enter in the field: subscribe, import or search.
  function submit() {
    var what = Model.podcastInput(input.text)
    if (!octo || busy || what.kind === "") return
    busy = true
    if (what.kind === "url") {
      octo.subscribePodcast(what.value, function(ok, show) {
        root.busy = false
        if (!ok) return
        input.text = ""
        root.found = null
        root.activated({ kind: "item", item: show }, -1)
      })
    } else if (what.kind === "opml") {
      octo.request("opmlimport", { path: what.value }, function(ok, r, err) {
        root.busy = false
        if (!ok) { root.octo.say(err); return }
        input.text = ""
        root.octo.say("notice.imported|" + Commons.I18n.formatNumber(r.added || 0))
        root.load(true, false)
      })
    } else {
      list.loading = true
      octo.request("podcastsearch", { q: what.value }, function(ok, r, err) {
        root.busy = false
        list.loading = false
        if (!ok) { root.octo.say(err); return }
        root.searched = what.value
        root.found = r.items || []
        list.cursorIndex = -1
        list.moveCursor(1)
      })
    }
  }

  function exportOpml() {
    octo.request("opmlexport", {}, function(ok, r, err) {
      root.octo.say(ok ? "notice.exported|" + String(r.path || "") : err)
    })
  }

  onActiveChanged: if (active) load(false)
  onOctoChanged: if (active) load(false)

  Connections {
    target: root.octo
    function onPodcastsChanged() { root.load(true, false) }
  }

  readonly property var rows: {
    var secs = []
    if (found !== null) {
      secs.push({ key: "found", title: found.length > 0 ? t("section.foundPodcasts") : "",
                  items: found.length > 0 ? found
                    : [{ type: "action", id: "podcasts:none", title: t("podcasts.none").arg(searched), glyph: "\u{F0349}" }] })
    }
    if (shows.length > 0) {
      secs.push({ key: "actions", title: "", items: [
        { type: "action", id: "podcasts:refresh", title: t("podcasts.refresh"), subtitle: t("podcasts.refreshHint"), glyph: "\u{F0450}" },
        { type: "action", id: "podcasts:export", title: t("podcasts.export"), subtitle: t("podcasts.exportHint"), glyph: "\u{F0207}" }
      ] })
    }
    secs.push({ key: "latest", title: t("section.newEpisodes"), items: latest, cap: 5 })
    secs.push({ key: "shows", title: t("section.podcasts"), items: shows })
    return Model.sectionRows(secs, expanded, t("action.showAll"))
  }

  TextField {
    id: input
    width: parent.width
    foreground: root.foreground
    placeholderText: root.t("podcasts.placeholder")
    font.family: Style.font.family
    font.pixelSize: Style.font.body
    onTextChanged: if (text.trim() === "") root.found = null
    Keys.onPressed: function(event) {
      if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
        root.submit()
        event.accepted = true
      } else if (event.key === Qt.Key_Down || event.key === Qt.Key_Tab) {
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
    anchors.top: input.bottom
    anchors.topMargin: Style.space(10)
    anchors.bottom: parent.bottom
    width: parent.width
    octo: root.octo
    tr: root.tr
    foreground: root.foreground
    rows: root.rows
    emptyText: root.busy ? root.t("state.loading") : root.t("podcasts.empty")
    onActivated: function(row, i) {
      if (row.kind === "more") { root.expanded = Model.withKey(root.expanded, row.key); return }
      if (row.item && row.item.type === "action") {
        if (row.item.id === "podcasts:refresh") root.load(true, true)
        else if (row.item.id === "podcasts:export") root.exportOpml()
        return
      }
      root.activated(row, i)
    }
    onMenuRequested: function(row, i) { root.menuRequested(row, i) }
  }
}
