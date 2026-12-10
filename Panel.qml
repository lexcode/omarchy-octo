import QtQuick
import Quickshell
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "components"
import "OctoModel.js" as Model

// The Octo panel. BarWidget.qml loads it on first open and injects the bar,
// the anchor, the widget (the bar's identity for this popout) and the
// service.
//
// Tabs: Now (the song, wherever it plays, then the queue or lyrics), Search
// (your library first, then what Octo finds online), Library (playlists,
// liked songs, albums, artists, recently played, downloads), Home (Made for
// you, stations, popular right now, recently played, added and most played)
// Explore (charts, Octo's lists, albums to explore, genres) and Podcasts
// (new episodes and shows, fetched from their feeds by the helper). Albums,
// artists, playlists, stations, charts, genres and podcasts open as pages on
// a stack over the tabs.
//
// Keys: 1-6 tabs · / search (on Podcasts: its field) · j / k / ↑ / ↓ move · g / G first / last ·
// Enter play or open · Space play/pause · h / l seek 10 s on Now, switch
// list in Library · n play next · a add to queue · L like (keep a song found
// online) · R radio from the
// song · A go to artist · o go to album · m / . the row's menu · s shuffle ·
// r repeat · x remove from the queue · J / K move it down / up · y queue or
// lyrics · v hide or show the video · [ / ] move the video back / ahead ·
// c continue here · Esc close the menu, leave the page, close.
Panel {
  id: root
  moduleName: Model.PLUGIN_ID
  ipcTarget: Model.PLUGIN_ID
  manageIpc: false

  property var anchorItem: null
  property var octo: null
  property var hostWidget: null
  readonly property var barIdentity: hostWidget || root
  readonly property color fg: bar ? bar.foreground : Commons.Color.foreground

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  readonly property var tabs: [
    { key: "now", icon: "\u{F0387}" },
    { key: "search", icon: "\u{F0349}" },
    { key: "library", icon: "\u{F0333}" },
    { key: "home", icon: "\u{F02DC}" },
    { key: "explore", icon: "\u{F018B}" },
    { key: "podcasts", icon: "\u{F0994}" }
  ]

  property string tab: "now"
  property var stack: []
  readonly property var page: stack.length > 0 ? stack[stack.length - 1] : null
  readonly property bool needsSetup: !!octo && octo.statusKnown && !octo.configured
  property bool returnPressed: false

  function setTab(key) {
    itemMenu.close()
    tab = key
    stack = []
    if (key === "search") Qt.callLater(focusSearch)
    else Qt.callLater(function() { keyCatcher.forceActiveFocus() })
  }

  function focusSearch() {
    searchView.field.forceActiveFocus()
    searchView.field.selectAll()
  }

  function push(item) {
    if (!item || !item.type) return
    itemMenu.close()
    stack = stack.concat([item])
    keyCatcher.forceActiveFocus()
  }

  function back() {
    if (stack.length === 0) return false
    itemMenu.close()
    stack = stack.slice(0, -1)
    keyCatcher.forceActiveFocus()
    return true
  }

  function handleEscape() {
    if (itemMenu.open) itemMenu.close()
    else if (!back()) close()
  }

  // The view the keyboard drives: the menu, else the page, else the tab.
  function activeView() {
    if (itemMenu.open) return itemMenu
    if (needsSetup) return null
    if (page) return pageView
    return { now: nowView, search: searchView, library: libraryView, home: homeView, explore: exploreView,
             podcasts: podcastsView }[tab] || null
  }

  function activeList() {
    var v = activeView()
    return v ? v.results : null
  }

  function cursorRowItem() {
    var list = activeList()
    var row = list ? list.rowAt(list.cursorIndex) : null
    return row && row.kind === "item" ? row.item : null
  }

  // What n, a, L, A, o, R and m act on: the row under the cursor, else the
  // song playing.
  function targetItem() {
    var it = itemMenu.open ? null : cursorRowItem()
    if (it && it.type !== "action" && it.type !== "download") return it
    return octo && octo.current && octo.current.id ? octo.current : null
  }

  // Enter or a click on a row. A song plays with the songs around it (the
  // album or playlist from there on); anything else opens as a page.
  function activateRow(view, row, index) {
    if (!row || !row.item || !octo) return
    var it = row.item
    if (it.type === "song" || it.type === "episode") {
      var around = Model.songsAround(view.results.rows, index)
      octo.playSongs(around.songs.length > 0 ? around.songs : [it], Math.max(0, around.index))
      return
    }
    if (it.type === "action") {
      if (it.id === "shuffleLibrary") octo.shuffleLibrary()
      return
    }
    if (it.type === "download") {
      // A finished download plays as the library song it became.
      if (it.songId) octo.playSongs([{ type: "song", id: it.songId, title: it.title, artist: it.artist,
                                        album: it.album, cover: it.cover }], 0)
      return
    }
    push(it)
  }

  function openMenu(request) {
    if (!request || !request.item || !octo) return
    if (request.item.type === "action" || request.item.type === "download") return
    // On a show's own page, its episodes need no "Go to show".
    request.onShow = !!page && page.type === "podcast" && page.feed === request.item.feed
    itemMenu.show(request)
  }

  function runMenuAction(action, req) {
    var it = req.item
    if (action === "play") octo.playItem(it)
    else if (action === "shuffle") octo.playItem(it, { shuffle: true })
    else if (action === "playNext") octo.enqueue(it, "next")
    else if (action === "addToQueue") octo.enqueue(it, "end")
    else if (action === "radio") octo.startRadio(it)
    else if (action === "like" || action === "unlike" || action === "keep" || action === "keepAlbum") octo.toggleStar(it)
    else if (action === "goAlbum") push({ type: "album", id: it.albumId, title: it.album, cover: it.cover })
    else if (action === "goArtist") push({ type: "artist", id: it.artistId, title: it.artist })
    else if (action === "open") push(it)
    else if (action === "remove") octo.removeFromQueue(req.queueIndex)
    else if (action === "markPlayed" || action === "markUnplayed") octo.markEpisode(it, action === "markPlayed")
    else if (action === "goShow") push(showOf(it))
    else if (action === "watch" || action === "anotherVideo") octo.watchEpisode(it, action === "anotherVideo")
    else if (action === "listen") octo.listenToEpisode(it)
    else if (action === "subscribe") octo.subscribePodcast(it.feed, null)
    else if (action === "unsubscribe") octo.unsubscribePodcast(it)
    else if (action === "refresh") {
      if (page && page.type === "podcast" && page.feed === it.feed) pageView.load(true)
      else octo.refreshPodcast(it, null)
    }
    keyCatcher.forceActiveFocus()
  }

  // The page of the show an episode is from.
  function showOf(episode) {
    return { type: "podcast", id: episode.showId, feed: episode.feed, title: episode.show, cover: episode.cover }
  }

  function moveCursor(dy) {
    var list = activeList()
    if (list) list.moveCursor(dy)
  }

  function activateCursor() {
    var v = activeView()
    var list = activeList()
    if (!v || !list) return
    if (list.cursorIndex < 0) { list.moveCursor(1); return }
    list.activateCursor()
  }

  function horizontal(dx) {
    if (itemMenu.open) return
    if (!page && tab === "now") { if (octo) octo.seekRelative(dx * 10) }
    else if (!page && tab === "library") libraryView.horizontal(dx)
  }

  function nowQueueCursor() {
    return !page && tab === "now" && !itemMenu.open && nowView.pane === "queue" ? nowView.results.cursorIndex : -1
  }

  function runKey(action) {
    if (!octo || action === "") return
    if (action.indexOf("tab:") === 0) { setTab(action.slice(4)); return }
    if (action === "search") {
      if (tab === "podcasts" && !page) podcastsView.focusField()
      else setTab("search")
      return
    }
    var list = activeList()
    if (action === "top") { if (list) list.toTop(); return }
    if (action === "bottom") { if (list) list.toBottom(); return }
    if (action === "left" || action === "right") { horizontal(action === "right" ? 1 : -1); return }
    if (action === "pane") { if (tab === "now" && !page) nowView.cyclePane(); return }
    if (action === "video") { if (tab === "now" && !page) nowView.toggleVideo(); return }
    if (action === "videoBack" || action === "videoAhead") {
      if (tab === "now" && !page) nowView.nudgeVideo(action === "videoAhead" ? 1 : -1)
      return
    }
    if (action === "continueHere") { octo.continueHere(); return }
    if (action === "repeat") { octo.cycleRepeat(); return }
    if (action === "shuffle") {
      if (page) pageView.playAll(true)
      else octo.shuffleQueue()
      return
    }
    if (action === "moveDown" || action === "moveUp") {
      var qi = nowQueueCursor()
      if (qi < 0) return
      var to = qi + (action === "moveDown" ? 1 : -1)
      octo.moveInQueue(qi, to)
      nowView.results.cursorIndex = Model.clamp(to, 0, octo.queue.length - 1)
      return
    }
    if (action === "remove") {
      var ri = nowQueueCursor()
      if (ri >= 0) octo.removeFromQueue(ri)
      return
    }
    var it = targetItem()
    if (!it) return
    if (action === "playNext") octo.enqueue(it, "next")
    else if (action === "addToQueue") octo.enqueue(it, "end")
    else if (action === "like") octo.toggleStar(it)
    else if (action === "radio") octo.startRadio(it)
    else if (action === "artist" && it.artistId) push({ type: "artist", id: it.artistId, title: it.artist })
    else if (action === "artist" && it.type === "artist") push(it)
    else if (action === "artist" && Model.isEpisode(it) && it.feed) push(showOf(it))
    else if (action === "album" && it.albumId) push({ type: "album", id: it.albumId, title: it.album, cover: it.cover })
    else if (action === "menu") {
      var qc = nowQueueCursor()
      openMenu({ item: it, queueIndex: qc >= 0 && cursorRowItem() === it ? qc : -1 })
    }
  }

  // Writes setting changes to the widget's entry in shell.json, as Omarchy's
  // own panels do. Applied here and on the widget first, so the panel redraws
  // on the click and the widget does not write a stale copy back; the bar
  // hands the saved entry to the service. Without a writable entry (the widget
  // is not in the layout) it holds for the session.
  function persistSettings(values) {
    var entry = { id: root.moduleName }
    for (var existing in root.settings) if (existing !== "id") entry[existing] = root.settings[existing]
    for (var key in values) entry[key] = values[key]
    root.settings = entry
    if (root.hostWidget && "settings" in root.hostWidget) root.hostWidget.settings = entry
    else if (root.octo) root.octo.applySettings(entry)
    if (root.bar && root.bar.shell && typeof root.bar.shell.updateEntryInline === "function")
      root.bar.shell.updateEntryInline(root.moduleName, entry)
  }

  function errorText(code) {
    // A notice may carry one value: "notice.key|value".
    if (String(code).indexOf("notice.") === 0) {
      var parts = String(code).split("|")
      return parts.length > 1 ? strings.t(parts[0]).arg(parts.slice(1).join("|")) : strings.t(code)
    }
    var key = "error." + String(code || "").replace(/ /g, "_")
    var s = strings.t(key)
    return s === key ? strings.t("error.generic").arg(String(code || "")) : s
  }

  onOpenedChanged: {
    if (!opened) { itemMenu.close(); return }
    if (tab === "search" && !page) Qt.callLater(focusSearch)
  }

  KeyboardPanel {
    id: panel
    anchorItem: root.anchorItem
    owner: root.barIdentity
    bar: root.bar
    open: root.opened
    focusTarget: root.needsSetup ? setupView.firstField
      : root.tab === "search" && !root.page && !itemMenu.open ? searchView.field : keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(490))
    // Taller while a video shows on Now; capped to the screen, and the video
    // crops to fit when the screen is shorter than that.
    contentHeight: panel.fittedContentHeight(Style.space(620)
                     + (root.tab === "now" && !root.page ? nowView.videoRoom : 0))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      blocked: searchView.inputFocused || libraryView.inputFocused || setupView.inputFocused || podcastsView.inputFocused

      onCloseRequested: root.handleEscape()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onMoveRequested: function(dx, dy) {
        if (dy !== 0) root.moveCursor(dy)
        else if (dx !== 0) root.horizontal(dx)
      }
      onReturnRequested: {
        root.returnPressed = true
        root.activateCursor()
      }
      onActivateRequested: {
        // Enter also emits activate; only Space means play/pause.
        if (root.returnPressed) { root.returnPressed = false; return }
        if (root.octo) root.octo.togglePause()
      }
      onDeleteRequested: root.runKey("remove")
      onTextKey: function(text, modifiers) {
        if (modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier)) return
        root.runKey(Model.keyAction(text))
      }

      // ---- header: back, tabs ----
      Item {
        id: header
        width: parent.width
        height: tabRow.implicitHeight
        visible: !root.needsSetup
        readonly property bool compact: probe.labelsWidth > width
        // A touch smaller than body text, so six tab names fit beside the
        // back button and the gear; narrower than that, they turn to icons.
        readonly property real tabFontSize: Style.font.bodySmall
        readonly property real tabPadding: Math.round(Style.spacing.controlPaddingX * 0.75)

        Row {
          id: probe
          visible: false
          readonly property real labelsWidth: implicitWidth + Style.space(44) + Style.space(40)
          spacing: Style.space(4)
          Repeater {
            model: root.tabs
            Button {
              required property var modelData
              text: strings.t("tab." + modelData.key)
              fontSize: header.tabFontSize
              horizontalPadding: header.tabPadding
            }
          }
        }

        Row {
          id: tabRow
          spacing: Style.space(4)

          Button {
            visible: !!root.page
            iconText: Commons.I18n.rightToLeft ? "\u{F0054}" : "\u{F004D}"
            tooltipText: strings.t("action.back") + " (Esc)"
            foreground: root.fg
            onClicked: root.back()
          }

          Repeater {
            model: root.tabs
            Button {
              required property var modelData
              required property int index
              text: header.compact ? "" : strings.t("tab." + modelData.key)
              iconText: header.compact ? modelData.icon : ""
              tooltipText: strings.t("tab." + modelData.key) + " (" + (index + 1) + ")"
              selected: root.tab === modelData.key && !root.page
              foreground: root.fg
              fontSize: header.tabFontSize
              horizontalPadding: header.tabPadding
              onClicked: root.setTab(modelData.key)
            }
          }
        }

        Button {
          anchors.right: parent.right
          anchors.verticalCenter: tabRow.verticalCenter
          iconText: "\u{F0493}"
          tooltipText: strings.t("tab.settings")
          selected: root.tab === "settings" && !root.page
          foreground: root.fg
          onClicked: root.setTab("settings")
        }
      }

      // ---- notices and errors ----
      Rectangle {
        id: banner
        anchors.top: header.bottom
        anchors.topMargin: visible ? Style.space(8) : 0
        width: parent.width
        height: visible ? bannerText.implicitHeight + Style.space(12) : 0
        visible: !root.needsSetup && !!root.octo && (root.octo.notice !== "" || root.octo.lastError === "auth failed")
        radius: Style.spacing.labelGap
        color: root.octo && root.octo.lastError === "auth failed" && root.octo.notice === ""
          ? Qt.rgba(Commons.Color.urgent.r, Commons.Color.urgent.g, Commons.Color.urgent.b, 0.15)
          : Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.14)

        Text {
          id: bannerText
          anchors.verticalCenter: parent.verticalCenter
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.leftMargin: Style.space(10)
          anchors.rightMargin: Style.space(10)
          wrapMode: Text.WordWrap
          textFormat: Text.PlainText
          text: !root.octo ? "" : root.octo.notice !== "" ? root.errorText(root.octo.notice) : root.errorText(root.octo.lastError)
          color: root.fg
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
        }
      }

      // ---- content ----
      Item {
        id: content
        anchors.top: banner.bottom
        anchors.topMargin: Style.space(12)
        anchors.bottom: parent.bottom
        width: parent.width

        SetupView {
          id: setupView
          anchors.fill: parent
          visible: root.needsSetup
          octo: root.octo
          tr: strings
          foreground: root.fg
          onLeftField: keyCatcher.forceActiveFocus()
        }

        Item {
          anchors.fill: parent
          visible: !root.needsSetup

          NowView {
            id: nowView
            anchors.fill: parent
            visible: root.tab === "now" && !root.page
            active: root.opened && visible
            octo: root.octo
            tr: strings
            bar: root.bar
            foreground: root.fg
            onMenuRequested: function(req) { root.openMenu(req) }
            onOpenRequested: function(item) { root.push(item) }
          }

          SearchView {
            id: searchView
            anchors.fill: parent
            visible: root.tab === "search" && !root.page
            octo: root.octo
            tr: strings
            foreground: root.fg
            onActivated: function(row, i) { root.activateRow(searchView, row, i) }
            onMenuRequested: function(row, i) { root.openMenu({ item: row.item }) }
            onLeftField: keyCatcher.forceActiveFocus()
          }

          SettingsView {
            id: settingsView
            anchors.fill: parent
            visible: root.tab === "settings" && !root.page
            octo: root.octo
            tr: strings
            foreground: root.fg
            onChangeRequested: function(values) { root.persistSettings(values) }
          }

          LibraryView {
            id: libraryView
            anchors.fill: parent
            visible: root.tab === "library" && !root.page
            active: root.opened && visible
            octo: root.octo
            tr: strings
            foreground: root.fg
            onActivated: function(row, i) { root.activateRow(libraryView, row, i) }
            onMenuRequested: function(row, i) { root.openMenu({ item: row.item }) }
            onLeftField: keyCatcher.forceActiveFocus()
          }

          ShelfView {
            id: homeView
            anchors.fill: parent
            visible: root.tab === "home" && !root.page
            active: root.opened && visible
            command: "home"
            octo: root.octo
            tr: strings
            foreground: root.fg
            caps: ({ made: 4, stations: 5, popular: 5, recent: 5, newest: 5, frequent: 5 })
            leading: [{ type: "action", id: "shuffleLibrary", title: strings.t("action.shuffleLibrary"),
                        subtitle: strings.t("action.shuffleLibraryHint"), glyph: "\u{F049F}" }]
            onActivated: function(row, i) { root.activateRow(homeView, row, i) }
            onMenuRequested: function(row, i) { root.openMenu({ item: row.item }) }
          }

          ShelfView {
            id: exploreView
            anchors.fill: parent
            visible: root.tab === "explore" && !root.page
            active: root.opened && visible
            command: "explore"
            octo: root.octo
            tr: strings
            foreground: root.fg
            caps: ({ charts: 6, lists: 6, random: 5, genres: 12 })
            onActivated: function(row, i) { root.activateRow(exploreView, row, i) }
            onMenuRequested: function(row, i) { root.openMenu({ item: row.item }) }
          }

          PodcastsView {
            id: podcastsView
            anchors.fill: parent
            visible: root.tab === "podcasts" && !root.page
            active: root.opened && visible
            octo: root.octo
            tr: strings
            foreground: root.fg
            onActivated: function(row, i) { root.activateRow(podcastsView, row, i) }
            onMenuRequested: function(row, i) { root.openMenu({ item: row.item }) }
            onLeftField: keyCatcher.forceActiveFocus()
          }

          PageView {
            id: pageView
            anchors.fill: parent
            visible: !!root.page
            page: root.page
            octo: root.octo
            tr: strings
            foreground: root.fg
            onActivated: function(row, i) { root.activateRow(pageView, row, i) }
            onMenuRequested: function(row, i) { root.openMenu({ item: row.item, page: row.page === true }) }
          }

          ItemMenu {
            id: itemMenu
            anchors.fill: parent
            octo: root.octo
            tr: strings
            foreground: root.fg
            onClosed: keyCatcher.forceActiveFocus()
            onChosen: function(action, req) { root.runMenuAction(action, req) }
          }
        }
      }
    }
  }
}
