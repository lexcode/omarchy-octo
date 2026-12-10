import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "../OctoModel.js" as Model

// The menu of a row (m, ., or right click): what can be done with a song,
// album, artist, playlist, station, chart, podcast or episode. An episode has
// no like, radio or keep: those are Octo's, and episodes never go to Octo. It covers the list it was opened over;
// Esc closes it.
Rectangle {
  id: root

  property var octo: null
  property var tr: null
  property color foreground: Commons.Color.foreground
  property var request: null        // { item, queueIndex?, now?, page?, onShow? }
  property bool open: false

  readonly property alias results: list
  readonly property var item: request ? request.item : null

  signal chosen(string action, var request)
  signal closed()

  function t(key) { return tr ? tr.t(key) : key }

  function show(req) {
    request = req
    open = true
    list.cursorIndex = Model.firstSelectable(list.rows)
  }

  function close() {
    if (!open) return
    open = false
    closed()
  }

  function activate(i) {
    var row = list.rowAt(i)
    if (!row || !row.item) return
    var req = request
    close()
    chosen(row.item.id, req)
  }

  function action(id, glyph) {
    return { type: "action", id: id, title: t("menu." + id), glyph: glyph }
  }

  readonly property var actions: {
    var it = item
    if (!it || !octo) return []
    var a = []
    var type = it.type
    if (type === "download") return a
    if (type === "podcast") {
      octo.podcastRevision
      if (!(request && request.page)) a.push(action("open", "\u{F0142}"))
      a.push(octo.isSubscribed(it) ? action("unsubscribe", "\u{F0156}") : action("subscribe", "\u{F0415}"))
      a.push(action("refresh", "\u{F0450}"))
      return a
    }
    if (type === "episode") {
      octo.episodeRevision
      a.push(action("play", "\u{F040A}"))
      a.push(action("playNext", "\u{F0412}"))
      a.push(action("addToQueue", "\u{F0411}"))
      // Watched: its YouTube video plays instead of the feed's audio.
      if (octo.videosEnabled && !octo.episodeVideoBusy) {
        if (octo.isWatched(it)) { a.push(action("listen", "\u{F02CB}")); a.push(action("anotherVideo", "\u{F0450}")) }
        else a.push(action("watch", "\u{F05C3}"))
      }
      a.push(octo.episodeState(it).played ? action("markUnplayed", "\u{F05E1}") : action("markPlayed", "\u{F05E0}"))
      if (it.feed && !(request && request.onShow)) a.push(action("goShow", "\u{F0994}"))
      if (request && request.queueIndex >= 0 && octo.source === "local" && request.queueIndex !== octo.index)
        a.push(action("remove", "\u{F0156}"))
      return a
    }
    var collection = type !== "song"
    a.push(action("play", "\u{F040A}"))
    if (collection) a.push(action("shuffle", "\u{F049F}"))
    a.push(action("playNext", "\u{F0412}"))
    a.push(action("addToQueue", "\u{F0411}"))
    if (type === "song") a.push(action("radio", "\u{F0439}"))
    if (type === "song" || type === "album" || type === "artist") {
      octo.starRevision
      // Keeping something Octo found online downloads it into the library.
      if (octo.isStarred(it)) a.push(action("unlike", "\u{F02D5}"))
      else if (it.external === true) a.push(action(type === "album" ? "keepAlbum" : "keep", "\u{F0419}"))
      else a.push(action("like", "\u{F02D1}"))
    }
    if (type === "song" && it.albumId) a.push(action("goAlbum", "\u{F0025}"))
    if ((type === "song" || type === "album") && it.artistId) a.push(action("goArtist", "\u{F0803}"))
    if (collection && !(request && request.page)) a.push(action("open", "\u{F0142}"))
    if (request && request.queueIndex >= 0 && octo.source === "local" && request.queueIndex !== octo.index)
      a.push(action("remove", "\u{F0156}"))
    return a
  }

  visible: open
  color: Commons.Color.popups.background
  radius: Style.spacing.labelGap

  // Swallow clicks so the list under the menu does not get them.
  MouseArea { anchors.fill: parent; onClicked: {} }

  Row {
    id: head
    width: parent.width
    spacing: Style.space(10)

    CoverArt {
      width: Style.space(44)
      height: Style.space(44)
      octo: root.octo
      foreground: root.foreground
      coverId: root.item && root.item.cover ? String(root.item.cover) : ""
      round: !!root.item && root.item.type === "artist"
    }
    Column {
      width: parent.width - Style.space(44) - parent.spacing - closeButton.width - parent.spacing
      anchors.verticalCenter: parent.verticalCenter
      Text {
        width: parent.width
        textFormat: Text.PlainText
        text: root.item ? String(root.item.title || "") : ""
        color: root.foreground
        font.family: Style.font.family
        font.pixelSize: Style.font.title
        font.bold: true
        elide: Text.ElideRight
      }
      Text {
        width: parent.width
        textFormat: Text.PlainText
        text: root.item ? (root.item.artist ? String(root.item.artist) : root.t("kind." + root.item.type)) : ""
        color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.62)
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
        elide: Text.ElideRight
      }
    }
    Button {
      id: closeButton
      anchors.verticalCenter: parent.verticalCenter
      iconText: "\u{F0156}"
      tooltipText: root.t("action.close") + " (Esc)"
      foreground: root.foreground
      onClicked: root.close()
    }
  }

  ResultList {
    id: list
    anchors.top: head.bottom
    anchors.topMargin: Style.space(10)
    anchors.bottom: parent.bottom
    width: parent.width
    octo: root.octo
    tr: root.tr
    foreground: root.foreground
    markCurrent: false
    rows: Model.itemRows(root.actions)
    onActivated: function(row, i) { root.activate(i) }
  }
}
