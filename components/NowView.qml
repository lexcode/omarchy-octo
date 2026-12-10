import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "../OctoModel.js" as Model

// The Now tab: the song playing (here, in Octo Player, or last on
// another device), its controls, and under them the queue or the lyrics.
// A podcast episode shows its show where a song has its artist (it opens the
// show) and its date where the album would be; it has no like or lyrics, and
// its video only once it is watched.
Item {
  id: root

  property var octo: null
  property var tr: null
  property QtObject bar: null
  property color foreground: Commons.Color.foreground
  property bool active: false
  property string pane: "queue"     // queue | lyrics

  readonly property alias results: queueList
  readonly property var track: octo ? octo.current : null
  readonly property bool isEpisode: Model.isEpisode(track)
  readonly property string source: octo ? octo.source : ""
  readonly property color muted: Qt.rgba(foreground.r, foreground.g, foreground.b, 0.62)

  signal activated(var row, int index)
  signal menuRequested(var row, int index)
  signal openRequested(var item)

  function t(key) { return tr ? tr.t(key) : key }

  // How much taller the panel should be while a video shows.
  readonly property real videoRoom: video.wantedHeight

  // The queue or lyrics always keep about three rows, video or not.
  readonly property real listMinHeight: Style.space(216)

  function cyclePane() { pane = pane === "queue" ? "lyrics" : "queue" }

  function toggleVideo() { if (octo && octo.videosEnabled) octo.videoHidden = !octo.videoHidden }
  function nudgeVideo(direction) { video.nudge(direction * video.clip.nudgeStep) }

  // ---- queue ------------------------------------------------------------------

  readonly property var rows: octo ? Model.itemRows(octo.queue) : []
  onActiveChanged: {
    if (active) Qt.callLater(showCurrent)
    loadLyrics()
  }
  function showCurrent() {
    if (!octo || octo.index < 0) return
    queueList.cursorIndex = octo.index
    queueList.view.positionViewAtIndex(octo.index, ListView.Beginning)
  }
  Connections {
    target: root.octo
    function onIndexChanged() { if (root.active && root.octo.index >= 0) root.showCurrent() }
  }

  // ---- lyrics -----------------------------------------------------------------

  property var lyrics: null          // { synced, lines } for lyricsFor
  property string lyricsFor: ""
  property bool lyricsLoading: false

  function loadLyrics() {
    var id = track && track.id && !isEpisode ? track.id : ""
    if (pane !== "lyrics" || !active || id === lyricsFor) return
    lyricsFor = id
    lyrics = null
    if (!id) return
    lyricsLoading = true
    octo.request("lyrics", { id: id }, function(ok, r) {
      if (root.lyricsFor !== id) return
      root.lyricsLoading = false
      root.lyrics = ok ? r : { synced: false, lines: [] }
    })
  }
  onTrackChanged: loadLyrics()
  onPaneChanged: loadLyrics()

  readonly property int lyricLine: lyrics && lyrics.synced && octo ? Model.lyricIndex(lyrics.lines, octo.position) : -1
  onLyricLineChanged: if (lyricLine >= 0) lyricsView.positionViewAtIndex(lyricLine, ListView.Center)

  // ---- empty -------------------------------------------------------------------

  Column {
    anchors.centerIn: parent
    width: parent.width - Style.space(40)
    spacing: Style.space(10)
    visible: !root.track

    Text {
      anchors.horizontalCenter: parent.horizontalCenter
      textFormat: Text.PlainText
      text: "\u{F0387}"
      color: root.muted
      font.family: Style.font.family
      font.pixelSize: Style.font.displayLarge * 1.6
    }
    Text {
      width: parent.width
      horizontalAlignment: Text.AlignHCenter
      textFormat: Text.PlainText
      text: root.t("now.nothing")
      color: root.foreground
      font.family: Style.font.family
      font.pixelSize: Style.font.title
      font.bold: true
    }
    Text {
      width: parent.width
      horizontalAlignment: Text.AlignHCenter
      wrapMode: Text.WordWrap
      textFormat: Text.PlainText
      text: root.t("now.hint")
      color: root.muted
      font.family: Style.font.family
      font.pixelSize: Style.font.bodySmall
    }
    Row {
      anchors.horizontalCenter: parent.horizontalCenter
      spacing: Style.space(6)
      Button {
        iconText: "\u{F049F}"
        text: root.t("action.shuffleLibrary")
        foreground: root.foreground
        bordered: true
        onClicked: root.octo.shuffleLibrary()
      }
    }
  }

  // ---- playing -----------------------------------------------------------------

  Column {
    id: top
    width: parent.width
    spacing: Style.space(10)
    visible: !!root.track

    // Where it plays, when that is not here.
    Rectangle {
      id: sourceBanner
      width: parent.width
      height: visible ? sourceRow.implicitHeight + Style.space(10) : 0
      visible: root.source === "app" || root.source === "remote"
      radius: Style.spacing.labelGap
      color: Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.14)

      Row {
        id: sourceRow
        anchors.verticalCenter: parent.verticalCenter
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.leftMargin: Style.space(10)
        anchors.rightMargin: Style.space(4)
        spacing: Style.space(8)

        Text {
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: root.source === "app" ? (root.octo.appIsOcto ? "\u{F0379}" : "\u{F059F}") : "\u{F011C}"
          color: Commons.Color.accent
          font.family: Style.font.family
          font.pixelSize: Style.font.icon
        }
        Text {
          anchors.verticalCenter: parent.verticalCenter
          width: parent.width - Style.space(30) - hereButton.width - (openButton.visible ? openButton.width + parent.spacing : 0) - parent.spacing
          textFormat: Text.PlainText
          text: root.source === "app"
            ? root.t("source.app").arg(root.octo.sourceName || "Octo")
            : root.t("source.remote").arg(root.octo.sourceName || "Octo")
          color: root.foreground
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
        }
        Button {
          id: hereButton
          anchors.verticalCenter: parent.verticalCenter
          iconText: "\u{F040A}"
          text: root.t("action.playHere")
          tooltipText: root.t("action.playHereHint")
          foreground: root.foreground
          fontSize: Style.font.caption
          onClicked: root.octo.continueHere()
        }
        Button {
          id: openButton
          anchors.verticalCenter: parent.verticalCenter
          iconText: "\u{F03CC}"
          tooltipText: root.t("action.openApp")
          foreground: root.foreground
          visible: root.source === "app" && !!root.octo.appPlayer && root.octo.appPlayer.canRaise
          onClicked: root.octo.openApp()
        }
      }
    }

    VideoView {
      id: video
      width: parent.width
      octo: root.octo
      tr: root.tr
      active: root.active
      foreground: root.foreground
      // Whatever the tab has left once the controls and the queue's minimum are
      // laid out: a short panel crops the video to a strip, never the queue.
      maxVideoHeight: root.height - (sourceBanner.visible ? sourceBanner.height + top.spacing : 0)
                      - top.spacing - controls.height - Style.space(6) - root.listMinHeight
    }
  }

  // The rest of the player, in its own column so the video's room can be
  // worked out from its height without a binding loop.
  Column {
    id: controls
    anchors.top: top.bottom
    anchors.topMargin: top.visible ? top.spacing : 0
    width: parent.width
    spacing: Style.space(10)
    visible: !!root.track

    Row {
      width: parent.width
      spacing: Style.space(14)

      CoverArt {
        id: art
        width: Style.space(112)
        height: Style.space(112)
        octo: root.octo
        foreground: root.foreground
        url: root.octo ? root.octo.coverUrl : ""
      }

      Column {
        width: parent.width - art.width - parent.spacing
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(4)

        Text {
          width: parent.width
          textFormat: Text.PlainText
          text: root.track ? String(root.track.title || "") : ""
          color: root.foreground
          font.family: Style.font.family
          font.pixelSize: Style.font.heading
          font.bold: true
          wrapMode: Text.Wrap
          maximumLineCount: 2
          elide: Text.ElideRight
        }
        LinkText {
          width: parent.width
          text: root.track ? String(root.track.artist || "") : ""
          linked: !!root.track && (root.isEpisode ? !!root.track.feed : !!root.track.artistId)
          color: root.foreground
          fontSize: Style.font.body
          onClicked: {
            if (root.isEpisode) root.openRequested({ type: "podcast", id: root.track.showId, feed: root.track.feed,
                                                    title: root.track.show, cover: root.track.cover })
            else root.openRequested({ type: "artist", id: root.track.artistId, title: root.track.artist })
          }
        }
        LinkText {
          width: parent.width
          text: !root.track ? "" : root.isEpisode
            ? (root.track.date > 0 ? new Date(root.track.date * 1000).toLocaleDateString(Qt.locale(Commons.I18n.formatLocale), Locale.ShortFormat) : "")
            : String(root.track.album || "")
          linked: !!root.track && !!root.track.albumId
          color: root.muted
          fontSize: Style.font.caption
          onClicked: root.openRequested({ type: "album", id: root.track.albumId, title: root.track.album, cover: root.track.cover })
        }
      }
    }

    // Progress
    Column {
      width: parent.width
      spacing: Style.space(2)
      visible: root.octo && root.octo.duration > 0

      PanelSlider {
        width: parent.width
        bar: root.bar
        minimum: 0
        maximum: root.octo ? Math.max(1, root.octo.duration) : 1
        value: root.octo ? root.octo.position : 0
        step: 1
        enabled: !!root.octo && root.octo.canSeek
        onReleased: function(v) { root.octo.seek(v) }
      }
      Item {
        width: parent.width
        height: elapsed.implicitHeight
        LayoutMirroring.enabled: false
        Text {
          id: elapsed
          textFormat: Text.PlainText
          text: Model.formatTime(root.octo ? root.octo.position : 0)
          color: root.muted
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
        }
        Text {
          anchors.right: parent.right
          textFormat: Text.PlainText
          text: Model.formatTime(root.octo ? root.octo.duration : 0)
          color: root.muted
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
        }
      }
    }

    // Transport. Media controls keep previous, play, next in every language.
    Item {
      width: parent.width
      height: transport.implicitHeight
      LayoutMirroring.enabled: false
      LayoutMirroring.childrenInherit: true

      Button {
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        iconText: !!root.octo && (root.octo.starRevision, root.octo.isStarred(root.track)) ? "\u{F02D1}" : "\u{F02D5}"
        active: !!root.octo && root.octo.isStarred(root.track)
        tooltipText: root.t("action.like") + " (L)"
        foreground: root.foreground
        visible: !!root.track && !!root.track.id && !root.isEpisode
        onClicked: root.octo.toggleStar(root.track)
      }

      Row {
        id: transport
        anchors.centerIn: parent
        spacing: Style.space(4)

        Button {
          iconText: "\u{F049D}"
          tooltipText: root.t("action.shuffleQueue") + " (s)"
          foreground: root.foreground
          visible: root.source === "local"
          onClicked: root.octo.shuffleQueue()
        }
        Button {
          iconText: "\u{F04AE}"
          tooltipText: root.t("action.previous")
          foreground: root.foreground
          enabled: !!root.octo && root.octo.canControl
          onClicked: root.octo.previous()
        }
        Button {
          iconText: root.octo && root.octo.playing ? "\u{F03E4}" : "\u{F040A}"
          iconSize: Style.font.iconLarge
          horizontalPadding: Style.spacing.panelGap
          bordered: true
          tooltipText: (root.octo && root.octo.playing ? root.t("action.pause") : root.t("action.play")) + " (Space)"
          foreground: root.foreground
          onClicked: root.octo.togglePause()
        }
        Button {
          iconText: "\u{F04AD}"
          tooltipText: root.t("action.next")
          foreground: root.foreground
          enabled: !!root.octo && root.octo.canControl
          onClicked: root.octo.next()
        }
        Button {
          iconText: root.octo && root.octo.repeatMode === "one" ? "\u{F0458}" : "\u{F0456}"
          active: !!root.octo && root.octo.repeatMode !== "off"
          tooltipText: root.t("repeat." + (root.octo ? root.octo.repeatMode : "off")) + " (r)"
          foreground: root.foreground
          visible: root.source === "local"
          onClicked: root.octo.cycleRepeat()
        }
      }

      Row {
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(2)

        // The video, hidden for now or shown again. Not a setting: turning
        // videos off for good is in the widget's settings.
        Button {
          iconText: root.octo && root.octo.videoHidden ? "\u{F0568}" : "\u{F0567}"
          active: !!root.octo && !root.octo.videoHidden
          tooltipText: root.t(root.octo && root.octo.videoHidden ? "video.show" : "video.hide") + " (v)"
          foreground: root.foreground
          visible: !!root.octo && root.octo.videosEnabled && (!root.isEpisode || root.track.video === true)
          onClicked: root.toggleVideo()
        }
        // An episode: watched (its YouTube video, picture and sound) or
        // listened to (the feed's audio).
        Button {
          iconText: "\u{F05C3}"
          active: root.isEpisode && root.track.video === true
          tooltipText: root.t(root.isEpisode && root.track.video === true ? "menu.listen" : "menu.watch")
          foreground: root.foreground
          visible: root.isEpisode && !!root.octo && root.octo.videosEnabled
          enabled: !!root.octo && root.octo.episodeVideoBusy === ""
          onClicked: root.track.video === true ? root.octo.listenToEpisode(root.track) : root.octo.watchEpisode(root.track, false)
        }
        Button {
          iconText: "\u{F01D9}"
          tooltipText: root.t("action.more") + " (m)"
          foreground: root.foreground
          visible: !!root.track && !!root.track.id
          onClicked: root.menuRequested({ kind: "item", item: root.track, now: true }, -1)
        }
      }
    }

    // Volume
    Row {
      width: parent.width
      spacing: Style.space(8)
      visible: root.source === "local" || (root.source === "app" && root.octo.appPlayer && root.octo.appPlayer.volumeSupported)

      Text {
        anchors.verticalCenter: parent.verticalCenter
        textFormat: Text.PlainText
        text: "\u{F057E}"
        color: root.muted
        font.family: Style.font.family
        font.pixelSize: Style.font.icon
      }
      PanelSlider {
        width: parent.width - Style.space(26)
        anchors.verticalCenter: parent.verticalCenter
        bar: root.bar
        minimum: 0
        maximum: 100
        step: 5
        integer: true
        value: root.octo ? Math.min(100, root.octo.shownVolume) : 100
        onMoved: function(v) { root.octo.setVolume(v) }
      }
    }

    // Queue | Lyrics
    Row {
      spacing: Style.space(4)
      Button {
        text: root.t("now.queue")
        selected: root.pane === "queue"
        foreground: root.foreground
        fontSize: Style.font.bodySmall
        onClicked: root.pane = "queue"
      }
      Button {
        text: root.t("now.lyrics")
        selected: root.pane === "lyrics"
        foreground: root.foreground
        fontSize: Style.font.bodySmall
        tooltipText: "y"
        onClicked: root.pane = "lyrics"
      }
    }
  }

  ResultList {
    id: queueList
    anchors.top: controls.bottom
    anchors.topMargin: Style.space(6)
    anchors.bottom: parent.bottom
    width: parent.width
    visible: !!root.track && root.pane === "queue"
    octo: root.octo
    tr: root.tr
    foreground: root.foreground
    rows: root.rows
    emptyText: root.t("now.queueEmpty")
    onActivated: function(row, i) { root.octo.jumpTo(i) }
    onMenuRequested: function(row, i) { root.menuRequested({ kind: "item", item: row.item, queueIndex: i }, i) }
  }

  ListView {
    id: lyricsView
    anchors.top: controls.bottom
    anchors.topMargin: Style.space(6)
    anchors.bottom: parent.bottom
    width: parent.width
    visible: !!root.track && root.pane === "lyrics"
    clip: true
    spacing: Style.space(6)
    boundsBehavior: Flickable.StopAtBounds
    model: root.lyrics ? root.lyrics.lines : []
    delegate: Text {
      required property var modelData
      required property int index
      width: lyricsView.width
      wrapMode: Text.WordWrap
      textFormat: Text.PlainText
      text: String(modelData.text || "") || "♪"
      color: index === root.lyricLine ? root.foreground : root.lyrics && root.lyrics.synced ? root.muted : root.foreground
      font.family: Style.font.family
      font.pixelSize: index === root.lyricLine ? Style.font.title : Style.font.body
      font.bold: index === root.lyricLine
      MouseArea {
        anchors.fill: parent
        enabled: !!root.lyrics && root.lyrics.synced && modelData.t >= 0 && root.octo.canSeek
        cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
        onClicked: root.octo.seek(modelData.t)
      }
    }

    Text {
      anchors.centerIn: parent
      width: parent.width - Style.space(40)
      horizontalAlignment: Text.AlignHCenter
      wrapMode: Text.WordWrap
      visible: lyricsView.count === 0
      textFormat: Text.PlainText
      text: root.lyricsLoading ? root.t("state.loading") : root.isEpisode ? root.t("now.noLyricsEpisode")
        : !root.track || !root.track.id ? root.t("now.lyricsUnknown") : root.t("now.noLyrics")
      color: root.muted
      font.family: Style.font.family
      font.pixelSize: Style.font.bodySmall
    }
  }

  WheelScroll { flickable: lyricsView }

  // A line of text that opens something when clicked (artist, album).
  component LinkText: Text {
    id: link
    property bool linked: false
    property real fontSize: Style.font.body
    signal clicked()
    textFormat: Text.PlainText
    font.family: Style.font.family
    font.pixelSize: fontSize
    font.underline: linked && linkMouse.containsMouse
    elide: Text.ElideRight
    visible: text !== ""
    MouseArea {
      id: linkMouse
      anchors.fill: parent
      enabled: link.linked
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: link.clicked()
    }
  }
}
