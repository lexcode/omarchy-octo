import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "../OctoModel.js" as Model

// A page pushed over the tabs: an album, artist, playlist, station, chart,
// genre or podcast (its episodes, newest first, and Subscribe). A header with the cover and Play / Shuffle (and Like, or Keep for an
// album found online), then the songs; an artist's page has its top songs
// (with the ones Octo found online) and albums, a genre's its albums and
// songs.
Item {
  id: root

  property var octo: null
  property var tr: null
  property color foreground: Commons.Color.foreground
  property var page: null           // the item opened: { type, id, title, ... }

  readonly property alias results: list

  property var head: page
  property var songs: []
  property var albums: []
  property var expanded: ({})
  property int seq: 0

  signal activated(var row, int index)
  signal menuRequested(var row, int index)

  function t(key) { return tr ? tr.t(key) : key }

  // A function, not a binding: onPageChanged can run before a binding on
  // `page` has caught up.
  function commandFor(p) {
    return p ? ({ album: "album", artist: "artist", playlist: "playlist", station: "station", chart: "chart",
                  genre: "genre", podcast: "podcast" })[p.type] || "" : ""
  }

  // `refresh` fetches a podcast's feed again rather than the hour-old copy.
  function load(refresh) {
    var command = commandFor(page)
    if (!page || !octo || !command) return
    var mine = ++seq
    head = page
    songs = []
    albums = []
    expanded = ({})
    list.loading = true
    list.errorText = ""
    var args = page.type === "podcast" ? { feed: page.feed, refresh: refresh === true } : { id: page.id }
    octo.request(command, args, function(ok, r, err) {
      if (mine !== root.seq) return
      list.loading = false
      if (!ok) { list.errorText = err; return }
      if (r.item) {
        // Keep what the list knew when the server leaves it out (a cover).
        var merged = {}
        for (var k in root.page) merged[k] = root.page[k]
        for (var k2 in r.item) if (r.item[k2] !== "" && r.item[k2] !== undefined) merged[k2] = r.item[k2]
        root.head = merged
      }
      root.songs = r.songs || []
      root.albums = r.albums || []
      list.cursorIndex = -1
    })
  }

  onPageChanged: load()
  onOctoChanged: load()

  readonly property bool isArtist: !!page && page.type === "artist"
  readonly property bool isAlbum: !!page && page.type === "album"
  readonly property bool isPodcast: !!page && page.type === "podcast"

  readonly property var rows: {
    if (isArtist) return Model.sectionRows([
      { key: "top", title: t("section.topSongs"), items: songs, cap: 5 },
      { key: "albums", title: t("section.albums"), items: albums }
    ], expanded, t("action.showAll"))
    if (page && page.type === "genre") return Model.sectionRows([
      { key: "albums", title: t("section.albums"), items: albums, cap: 4 },
      { key: "songs", title: t("section.songs"), items: songs }
    ], expanded, t("action.showAll"))
    return Model.sectionRows([{ key: "songs", title: "", items: songs }], {}, "")
  }

  readonly property string headSubtitle: {
    var h = head
    if (!h) return ""
    var parts = []
    if (h.type === "podcast") {
      if (h.author) parts.push(h.author)
      if (songs.length > 0 && tr) parts.push(tr.tn("count.episodes", songs.length).arg(Commons.I18n.formatNumber(songs.length)))
      if (h.error) parts.push(t("podcast.broken"))
      return parts.join(" · ")
    }
    if (h.type === "album") {
      if (h.artist) parts.push(h.artist)
      if (h.year > 0) parts.push(String(h.year))
    } else if (h.subtitle) {
      parts.push(h.subtitle)
    } else {
      parts.push(t("kind." + h.type))
    }
    if (songs.length > 0 && !isArtist && tr) parts.push(tr.tn("count.songs", songs.length).arg(Commons.I18n.formatNumber(songs.length)))
    var total = 0
    for (var i = 0; i < songs.length; i++) total += songs[i].duration || 0
    if (total > 0 && !isArtist) parts.push(Model.formatTime(total))
    return parts.join(" · ")
  }

  // Play / Shuffle: an artist plays all its albums' songs through the
  // helper; everything else plays the songs on the page.
  function playAll(shuffle) {
    if (isArtist) { octo.playItem(page, { shuffle: shuffle }); return }
    // A podcast plays its newest episode not played yet, on its own.
    if (isPodcast) {
      for (var i = 0; i < songs.length; i++) {
        if (!octo.episodeState(songs[i]).played) { octo.playSongs([songs[i]], 0); return }
      }
      if (songs.length > 0) octo.playSongs([songs[0]], 0)
      return
    }
    // A station keeps going after the songs on its page.
    var station = page.type === "station" && !shuffle ? page.id : ""
    if (songs.length > 0) octo.playSongs(songs, 0, { shuffle: shuffle, station: station })
  }

  Item {
    id: header
    width: parent.width
    height: Style.space(96)

    CoverArt {
      id: art
      width: Style.space(96)
      height: Style.space(96)
      octo: root.octo
      foreground: root.foreground
      coverId: root.head && root.head.cover ? String(root.head.cover) : ""
      fetchSize: 512
      round: root.isArtist
      glyph: root.page && root.page.type === "playlist" && root.page.octo ? "\u{F0DF2}"
        : Model.GLYPHS[root.page ? root.page.type : ""] || Model.GLYPHS.song
    }

    Column {
      anchors.left: art.right
      anchors.leftMargin: Style.space(14)
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(4)

      Text {
        width: parent.width
        textFormat: Text.PlainText
        text: root.head ? String(root.head.title || "") : ""
        color: root.foreground
        font.family: Style.font.family
        font.pixelSize: Style.font.heading
        font.bold: true
        elide: Text.ElideRight
        maximumLineCount: 2
        wrapMode: Text.Wrap
      }

      Text {
        width: parent.width
        textFormat: Text.PlainText
        text: root.headSubtitle
        color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.62)
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
        elide: Text.ElideRight
        visible: text !== ""
      }

      Row {
        spacing: Style.space(4)
        topPadding: Style.space(4)

        Button {
          iconText: "\u{F040A}"
          text: root.t("action.play")
          foreground: root.foreground
          fontSize: Style.font.bodySmall
          bordered: true
          onClicked: root.playAll(false)
        }
        Button {
          visible: !root.isPodcast
          iconText: "\u{F049F}"
          tooltipText: root.t("action.shuffle")
          foreground: root.foreground
          onClicked: root.playAll(true)
        }
        Button {
          visible: root.isPodcast
          readonly property bool subscribed: !!root.octo && (root.octo.podcastRevision, root.octo.isSubscribed(root.head))
          iconText: subscribed ? "\u{F0E1E}" : "\u{F0415}"
          text: root.t(subscribed ? "podcast.subscribed" : "podcast.subscribe")
          tooltipText: subscribed ? root.t("menu.unsubscribe") : ""
          foreground: root.foreground
          fontSize: Style.font.bodySmall
          onClicked: subscribed ? root.octo.unsubscribePodcast(root.head) : root.octo.subscribePodcast(root.head.feed, null)
        }
        Button {
          visible: root.isAlbum || root.isArtist
          readonly property bool outside: !!root.head && root.head.external === true
          readonly property bool starred: !!root.octo && (root.octo.starRevision, root.octo.isStarred(root.head))
          iconText: outside ? (starred ? "\u{F012C}" : "\u{F0419}") : starred ? "\u{F02D1}" : "\u{F02D5}"
          tooltipText: outside ? root.t("action.keepAlbum") : root.t("action.like")
          foreground: root.foreground
          onClicked: root.octo.toggleStar(root.head)
        }
        Button {
          iconText: "\u{F01D9}"
          tooltipText: root.t("action.more")
          foreground: root.foreground
          onClicked: root.menuRequested({ kind: "item", item: root.head, page: true }, -1)
        }
      }
    }
  }

  // A show says what it is about, in a few lines.
  Text {
    id: about
    anchors.top: header.bottom
    anchors.topMargin: visible ? Style.space(10) : 0
    width: parent.width
    height: visible ? implicitHeight : 0
    visible: root.isPodcast && !!root.head && !!root.head.description
    textFormat: Text.PlainText
    text: visible ? String(root.head.description) : ""
    color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.62)
    font.family: Style.font.family
    font.pixelSize: Style.font.caption
    wrapMode: Text.Wrap
    maximumLineCount: 3
    elide: Text.ElideRight
  }

  ResultList {
    id: list
    anchors.top: about.bottom
    anchors.topMargin: Style.space(12)
    anchors.bottom: parent.bottom
    width: parent.width
    octo: root.octo
    tr: root.tr
    foreground: root.foreground
    rows: root.rows
    numbered: root.isAlbum
    hideShow: root.isPodcast
    emptyText: root.t("state.empty")
    onActivated: function(row, i) {
      if (row.kind === "more") { root.expanded = Model.withKey(root.expanded, row.key); return }
      root.activated(row, i)
    }
    onMenuRequested: function(row, i) { root.menuRequested(row, i) }
  }
}
