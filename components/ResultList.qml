import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "../OctoModel.js" as Model

// A list of rows (OctoModel.sectionRows / itemRows): section headers, items,
// and "more" rows. The keyboard cursor skips headers. The owner reacts to
// `activated(row)` and `menuRequested(row)`.
Item {
  id: root

  property var octo: null
  property var tr: null
  property var rows: []
  property int cursorIndex: -1
  property bool loading: false
  property string emptyText: ""
  property string errorText: ""
  property color foreground: Commons.Color.foreground
  property bool numbered: false       // album pages: track numbers, no covers
  property bool markCurrent: true     // highlight the song playing
  property bool hideShow: false       // a show's page: its episodes need not name it

  signal activated(var row, int index)
  signal menuRequested(var row, int index)

  readonly property alias view: list

  onRowsChanged: {
    if (cursorIndex >= rows.length || (cursorIndex >= 0 && !Model.isSelectable(rows[cursorIndex]))) cursorIndex = -1
  }

  function rowAt(i) { return i >= 0 && i < rows.length ? rows[i] : null }

  function moveCursor(delta) {
    if (rows.length === 0) return
    cursorIndex = cursorIndex < 0 ? (delta > 0 ? Model.firstSelectable(rows) : Model.lastSelectable(rows))
      : Model.stepCursor(rows, cursorIndex, delta)
    ensureVisible(cursorIndex)
  }

  function toTop() { cursorIndex = Model.firstSelectable(rows); list.positionViewAtBeginning() }
  function toBottom() { cursorIndex = Model.lastSelectable(rows); ensureVisible(cursorIndex) }
  function ensureVisible(i) { if (i >= 0) list.positionViewAtIndex(i, ListView.Contain) }
  function activateCursor() {
    var row = rowAt(cursorIndex)
    if (row) activated(row, cursorIndex)
  }
  function cursorItem() {
    var row = rowAt(cursorIndex)
    return row && row.kind === "item" ? row.item : null
  }

  ListView {
    id: list
    anchors.fill: parent
    clip: true
    model: root.rows
    boundsBehavior: Flickable.StopAtBounds
    reuseItems: true
    cacheBuffer: Style.space(300)
    spacing: Style.space(1)

    delegate: Loader {
      id: rowLoader
      required property var modelData
      required property int index
      width: list.width
      sourceComponent: modelData.kind === "header" ? headerRow : modelData.kind === "more" ? moreRow : itemRow

      Component {
        id: headerRow
        Item {
          width: list.width
          height: Style.space(rowLoader.index === 0 ? 22 : 34)
          Text {
            anchors.left: parent.left
            anchors.leftMargin: Style.space(6)
            anchors.bottom: parent.bottom
            anchors.bottomMargin: Style.space(4)
            textFormat: Text.PlainText
            text: String(rowLoader.modelData.title || "")
            color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.62)
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            font.bold: true
            font.capitalization: Font.AllUppercase
            font.letterSpacing: 0.6
          }
        }
      }

      Component {
        id: moreRow
        Item {
          width: list.width
          height: Style.space(30)
          Rectangle {
            anchors.fill: parent
            radius: Style.spacing.labelGap
            color: root.cursorIndex === rowLoader.index ? Style.selectedFillFor(root.foreground, Commons.Color.accent)
              : moreMouse.containsMouse ? Style.hoverFillFor(root.foreground, Commons.Color.accent) : "transparent"
          }
          Text {
            anchors.verticalCenter: parent.verticalCenter
            anchors.left: parent.left
            anchors.leftMargin: Style.space(10)
            textFormat: Text.PlainText
            text: String(rowLoader.modelData.title || "")
            color: Commons.Color.accent
            font.family: Style.font.family
            font.pixelSize: Style.font.bodySmall
          }
          MouseArea {
            id: moreMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: { root.cursorIndex = rowLoader.index; root.activated(rowLoader.modelData, rowLoader.index) }
          }
        }
      }

      Component {
        id: itemRow
        ItemRow {
          width: list.width
          octo: root.octo
          tr: root.tr
          foreground: root.foreground
          item: rowLoader.modelData.item
          cursor: root.cursorIndex === rowLoader.index
          number: root.numbered && item && item.track > 0 ? item.track : -1
          hideAlbum: root.numbered || root.hideShow
          current: root.markCurrent && !!root.octo && !!item && (item.type === "song" || item.type === "episode") && !!root.octo.current
            && root.octo.current.id === item.id
          onClicked: { root.cursorIndex = rowLoader.index; root.activated(rowLoader.modelData, rowLoader.index) }
          onRightClicked: { root.cursorIndex = rowLoader.index; root.menuRequested(rowLoader.modelData, rowLoader.index) }
        }
      }
    }
  }

  WheelScroll { flickable: list }

  Text {
    anchors.centerIn: parent
    width: parent.width - Style.space(40)
    horizontalAlignment: Text.AlignHCenter
    wrapMode: Text.WordWrap
    visible: root.rows.length === 0
    textFormat: Text.PlainText
    text: root.loading ? (root.tr ? root.tr.t("state.loading") : "") : root.errorText !== "" ? root.errorText : root.emptyText
    color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.62)
    font.family: Style.font.family
    font.pixelSize: Style.font.bodySmall
  }
}
