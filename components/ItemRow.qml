import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "../OctoModel.js" as Model

// One row of any list: a song, album, artist, playlist, station, chart,
// genre, download, podcast, podcast episode or an action. An episode shows
// its date (and show) and how far it was listened to: a check once played,
// the time left while under way. Title and subtitle come from the server:
// plain text only. Songs and albums Octo found online carry a globe.
Item {
  id: root

  property var octo: null
  property var tr: null
  property var item: null
  property bool cursor: false
  property bool current: false      // the song playing
  property bool showCover: true
  property int number: -1            // track number instead of a cover
  property bool hideAlbum: false     // on the album's own page
  property color foreground: Commons.Color.foreground

  signal clicked()
  signal rightClicked()
  signal menuClicked()

  readonly property string type: item ? String(item.type || "") : ""
  readonly property color muted: Qt.rgba(foreground.r, foreground.g, foreground.b, 0.62)
  readonly property bool hovered: mouse.containsMouse

  function t(key) { return tr ? tr.t(key) : key }
  function n(value) { return Commons.I18n.formatNumber(value) }

  readonly property string glyph: item && item.glyph ? String(item.glyph)
    : type === "playlist" && item.octo ? "\u{F0DF2}" : (Model.GLYPHS[type] || Model.GLYPHS.song)

  // An episode's place: { position, played }, saved since or as listed.
  readonly property var episode: type === "episode" && octo ? (octo.episodeRevision, octo.episodeState(item)) : null
  readonly property bool episodeStarted: !!episode && !episode.played && episode.position >= 5

  function day(seconds) {
    return seconds > 0 ? new Date(seconds * 1000).toLocaleDateString(Qt.locale(Commons.I18n.formatLocale), Locale.ShortFormat) : ""
  }

  readonly property string subtitle: {
    var it = item
    if (!it) return ""
    if (type === "episode") return [day(it.date), hideAlbum ? "" : it.show].filter(function(x) { return !!x }).join(" · ")
    if (type === "podcast") {
      if (it.error) return t("podcast.broken")
      var count = it.count > 0 && tr ? tr.tn("count.episodes", it.count).arg(n(it.count)) : ""
      return [it.author, count].filter(function(x) { return !!x }).join(" · ")
    }
    if (it.subtitle && type !== "song") return String(it.subtitle)
    if (type === "song") return (hideAlbum ? [it.artist] : [it.artist, it.album]).filter(function(x) { return !!x }).join(" · ")
    if (type === "album") return [it.artist, it.year > 0 ? String(it.year) : ""].filter(function(x) { return !!x }).join(" · ")
    if (type === "artist") return it.count > 0 ? (tr ? tr.tn("count.albums", it.count).arg(n(it.count)) : "") : t("kind.artist")
    if (type === "playlist" || type === "genre")
      return it.count > 0 && tr ? tr.tn("count.songs", it.count).arg(n(it.count)) : t("kind." + type)
    if (type === "station" || type === "chart") return it.subtitle ? String(it.subtitle) : t("kind." + type)
    if (type === "download") {
      var state = t("download." + (it.state || "queued"))
      if (state === "download." + it.state) state = it.state
      if (it.state === "downloading" && it.progress >= 0) state += " " + Math.round(it.progress * 100) + "%"
      return [state, it.artist, it.note].filter(function(x) { return !!x }).join(" · ")
    }
    return ""
  }

  readonly property string detail: {
    if (!item) return ""
    if (episodeStarted)
      return item.duration > episode.position ? t("episode.left").arg(Model.formatTime(item.duration - episode.position))
        : Model.formatTime(episode.position)
    return (type === "song" || type === "episode") && item.duration > 0 ? Model.formatTime(item.duration) : ""
  }

  implicitHeight: Style.space(44)
  width: parent ? parent.width : 0

  Rectangle {
    anchors.fill: parent
    radius: Style.spacing.labelGap
    color: root.cursor ? Style.selectedFillFor(root.foreground, Commons.Color.accent)
      : root.hovered ? Style.hoverFillFor(root.foreground, Commons.Color.accent) : "transparent"
  }

  Row {
    anchors.fill: parent
    anchors.leftMargin: Style.space(6)
    anchors.rightMargin: Style.space(6)
    spacing: Style.space(10)

    Item {
      width: Style.space(34)
      height: Style.space(34)
      anchors.verticalCenter: parent.verticalCenter

      CoverArt {
        anchors.fill: parent
        visible: root.showCover && root.number < 0
        octo: root.octo
        coverId: root.item && root.item.cover ? String(root.item.cover) : ""
        glyph: root.glyph
        round: root.type === "artist"
        foreground: root.foreground
      }

      Text {
        anchors.centerIn: parent
        visible: !root.showCover || root.number >= 0
        textFormat: Text.PlainText
        text: root.current ? "\u{F040A}" : root.number >= 0 ? root.n(root.number) : root.glyph
        color: root.current ? Commons.Color.accent : root.muted
        font.family: Style.font.family
        font.pixelSize: root.number >= 0 && !root.current ? Style.font.bodySmall : Style.font.icon
      }
    }

    Column {
      anchors.verticalCenter: parent.verticalCenter
      width: parent.width - Style.space(34) - Style.space(10) * 2 - detailText.width - (heart.visible ? heart.width + Style.space(10) : 0)
      spacing: Style.space(1)

      Text {
        width: parent.width
        textFormat: Text.PlainText
        text: root.item ? String(root.item.title || "") : ""
        color: root.current ? Commons.Color.accent : root.foreground
        font.family: Style.font.family
        font.pixelSize: Style.font.body
        font.bold: root.current
        elide: Text.ElideRight
      }
      Text {
        width: parent.width
        visible: text !== ""
        textFormat: Text.PlainText
        text: root.subtitle
        color: root.muted
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
        elide: Text.ElideRight
      }
    }

    Text {
      id: heart
      anchors.verticalCenter: parent.verticalCenter
      // A heart on a library song you like; a globe on one Octo found
      // online, a check once you keep it.
      readonly property bool outside: !!root.item && root.item.external === true
      readonly property bool starred: !!root.octo && (root.octo.starRevision, root.octo.isStarred(root.item))
      // A check on an episode played.
      readonly property bool played: !!root.episode && root.episode.played
      visible: (root.type === "song" && starred) || ((root.type === "song" || root.type === "album") && outside) || played
      textFormat: Text.PlainText
      text: played ? "\u{F05E0}" : outside ? (starred ? "\u{F012C}" : "\u{F059F}") : "\u{F02D1}"
      color: played ? root.muted : Commons.Color.accent
      font.family: Style.font.family
      font.pixelSize: Style.font.bodySmall
    }

    Text {
      id: detailText
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: root.detail
      color: root.episodeStarted ? Commons.Color.accent : root.muted
      font.family: Style.font.family
      font.pixelSize: Style.font.caption
    }
  }

  MouseArea {
    id: mouse
    anchors.fill: parent
    hoverEnabled: true
    cursorShape: Qt.PointingHandCursor
    acceptedButtons: Qt.LeftButton | Qt.RightButton
    onClicked: function(m) {
      if (m.button === Qt.RightButton) root.rightClicked()
      else root.clicked()
    }
  }
}
