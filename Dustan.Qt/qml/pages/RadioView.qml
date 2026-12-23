import QtQuick
import QtQuick.Controls.Basic as T
import QtQuick.Layouts
import Dustan

// Saved multi-artist and single-artist endless shuffled radio stations.
FocusScope {
    id: view
    readonly property var app: T.ApplicationWindow.window
    property string search
    property bool active: true
    property bool loaded: false
    signal newStation()
    signal editStation(var station)

    function reload() { if (Bridge.ready) { Bridge.load(stations, "radio.stations", { search: search }); loaded = true } }
    onSearchChanged: if (active || loaded) reload()
    onActiveChanged: if (active && !loaded) reload()
    Component.onCompleted: if (active) reload()
    Connections { target: Bridge; function onReadyChanged() { if (view.active) view.reload() } }
    Connections {
        target: view.app
        function onLibraryChanged(kind) {
            if ((kind === "radio" || kind === "music") && view.loaded) view.reload()
        }
    }

    function formatSubtitle(artists, trackCount) {
        const list = Array.isArray(artists) ? artists : []
        let who = ""
        if (list.length <= 2) who = list.join(", ")
        else who = list[0] + ", " + list[1] + qsTr(" +%1").arg(list.length - 2)
        const songs = Theme.plural(trackCount || 0, qsTr("song"))
        return who.length > 0 ? who + "  ·  " + songs : songs
    }

    function deleteStation(id, name) {
        Bridge.call("radio.remove", { id: id }, (r, err) => {
            if (err) view.app.toast(err, "error")
            else view.app.toast(qsTr("Removed station “%1”").arg(name), "info")
        })
    }

    JsonListModel { id: stations; roles: ["id", "name", "artists", "trackCount", "duration", "art", "arts"] }

    readonly property int gap: Theme.s(24)
    readonly property int minCell: Theme.s(188)

    GridView {
        id: grid
        anchors { fill: parent; rightMargin: -view.gap }
        clip: true
        model: stations
        focus: true
        keyNavigationEnabled: true
        cacheBuffer: Theme.s(900)
        boundsBehavior: Flickable.StopAtBounds
        readonly property int columns: Math.max(2, Math.floor(width / (view.minCell + view.gap)))
        cellWidth: Math.floor(width / columns)
        cellHeight: cellWidth - view.gap + Theme.s(64) + view.gap
        bottomMargin: Theme.s(24)
        currentIndex: -1
        T.ScrollBar.vertical: ThinScrollBar {}
        Keys.onPressed: event => {
            if (currentIndex < 0 && count > 0 && [Qt.Key_Down, Qt.Key_Right].includes(event.key)) {
                currentIndex = 0
                event.accepted = true
            }
        }

        delegate: FocusScope {
            id: cell
            required property var model
            required property int index
            width: grid.cellWidth
            height: grid.cellHeight

            readonly property var artsList: Array.isArray(model.arts) ? model.arts : []
            readonly property bool isMosaic: artsList.length >= 2
            readonly property bool isPlayingStation: view.app.music.active && view.app.music.station === model.name
            readonly property bool lifted: area.containsMouse || playButton.hovered || editButton.hovered || deleteButton.hovered || activeFocus

            Keys.onReturnPressed: view.app.playRadio({ id: cell.model.id })
            Keys.onEnterPressed: view.app.playRadio({ id: cell.model.id })
            Keys.onSpacePressed: view.app.playRadio({ id: cell.model.id })

            Item {
                id: cardBody
                width: parent.width - view.gap
                height: parent.height - view.gap

                Item {
                    id: cover
                    width: parent.width
                    height: width

                    Rectangle {
                        id: coverFrame
                        anchors.fill: parent
                        radius: Theme.radiusM
                        color: Theme.surface2
                        clip: true
                        scale: cell.lifted ? 1.02 : 1
                        Behavior on scale { NumberAnimation { duration: Theme.normal; easing.type: Easing.OutCubic } }

                        // Single artwork (0 or 1 cover)
                        Artwork {
                            anchors.fill: parent
                            visible: !cell.isMosaic
                            source: cell.model.art ? Platform.fileUrl(cell.model.art) : ""
                            name: cell.model.name
                            radius: Theme.radiusM
                        }

                        // 2×2 mosaic when station has 2+ distinct artist covers
                        Grid {
                            anchors.fill: parent
                            visible: cell.isMosaic
                            columns: 2
                            rows: 2
                            Repeater {
                                model: cell.isMosaic ? 4 : 0
                                Artwork {
                                    required property int index
                                    width: coverFrame.width / 2
                                    height: coverFrame.height / 2
                                    radius: 0
                                    readonly property string path: cell.artsList.length > 0 ? cell.artsList[index % cell.artsList.length] : ""
                                    source: path ? Platform.fileUrl(path) : ""
                                    name: cell.model.name + index
                                }
                            }
                        }

                        // Subtle dark wash for top control readability on hover
                        Rectangle {
                            anchors { left: parent.left; right: parent.right; top: parent.top }
                            height: Theme.s(56)
                            opacity: cell.lifted ? 0.55 : 0.25
                            Behavior on opacity { NumberAnimation { duration: Theme.fast } }
                            gradient: Gradient {
                                GradientStop { position: 0.0; color: "#000000" }
                                GradientStop { position: 1.0; color: "transparent" }
                            }
                        }

                        // Top-left radio badge
                        Rectangle {
                            anchors { left: parent.left; top: parent.top; margins: Theme.s(10) }
                            width: badgeRow.implicitWidth + Theme.s(14)
                            height: Theme.s(26)
                            radius: height / 2
                            color: cell.isPlayingStation ? Theme.accent : Qt.rgba(0.05, 0.05, 0.07, 0.72)
                            Row {
                                id: badgeRow
                                anchors.centerIn: parent
                                spacing: Theme.s(5)
                                Icon {
                                    anchors.verticalCenter: parent.verticalCenter
                                    name: "live"
                                    size: Theme.s(13)
                                    color: cell.isPlayingStation ? Theme.accentText : Theme.accent
                                }
                                Text {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: cell.isPlayingStation ? qsTr("ON AIR") : qsTr("RADIO")
                                    color: cell.isPlayingStation ? Theme.accentText : Theme.text
                                    font.family: Theme.family
                                    font.pixelSize: Theme.s(10)
                                    font.weight: Font.Bold
                                    font.letterSpacing: 0.8
                                }
                            }
                        }
                    }

                    Rectangle {
                        anchors.fill: coverFrame
                        scale: coverFrame.scale
                        radius: Theme.radiusM
                        color: "transparent"
                        border.width: cell.activeFocus ? Theme.s(3) : cell.isPlayingStation ? Theme.s(2) : 1
                        border.color: cell.activeFocus ? Theme.focus : cell.isPlayingStation ? Theme.accent : Theme.line
                    }

                    MouseArea {
                        id: area
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: view.app.playRadio({ id: cell.model.id })
                    }

                    // Top-right edit / delete buttons
                    Row {
                        anchors { right: parent.right; top: parent.top; margins: Theme.s(8) }
                        spacing: Theme.s(4)
                        opacity: cell.lifted ? 1 : 0
                        Behavior on opacity { NumberAnimation { duration: Theme.fast } }
                        Rectangle {
                            width: editButton.width; height: editButton.height; radius: height / 2
                            color: Qt.rgba(0.05, 0.05, 0.07, 0.72)
                            IconButton {
                                id: editButton
                                glyph: "edit"
                                diameter: Theme.s(30); iconSize: Theme.s(14)
                                tip: qsTr("Edit station")
                                focusPolicy: Qt.NoFocus
                                onClicked: view.editStation(stations.get(cell.index))
                            }
                        }
                        Rectangle {
                            width: deleteButton.width; height: deleteButton.height; radius: height / 2
                            color: Qt.rgba(0.05, 0.05, 0.07, 0.72)
                            IconButton {
                                id: deleteButton
                                glyph: "trash"
                                diameter: Theme.s(30); iconSize: Theme.s(14)
                                tip: qsTr("Delete station")
                                focusPolicy: Qt.NoFocus
                                onClicked: view.deleteStation(cell.model.id, cell.model.name)
                            }
                        }
                    }

                    // Bottom-right play button
                    IconButton {
                        id: playButton
                        anchors { right: parent.right; bottom: parent.bottom; margins: Theme.s(10) }
                        opacity: cell.lifted ? 1 : 0
                        scale: cell.lifted ? 1 : 0.85
                        filled: true
                        glyph: "play"
                        diameter: Theme.s(44)
                        iconSize: Theme.s(20)
                        tip: qsTr("Play station")
                        focusPolicy: Qt.NoFocus
                        onClicked: view.app.playRadio({ id: cell.model.id })
                        Behavior on opacity { NumberAnimation { duration: Theme.normal } }
                        Behavior on scale { NumberAnimation { duration: Theme.normal; easing.type: Easing.OutBack } }
                    }
                }

                Column {
                    anchors { top: cover.bottom; topMargin: Theme.s(12); left: parent.left; right: parent.right }
                    spacing: Theme.s(3)
                    Text {
                        width: parent.width
                        text: cell.model.name
                        color: Theme.text
                        font.family: Theme.family
                        font.pixelSize: Theme.body
                        font.weight: Font.Medium
                        elide: Text.ElideRight
                    }
                    Text {
                        width: parent.width
                        text: view.formatSubtitle(cell.model.artists, cell.model.trackCount)
                        color: Theme.text3
                        font.family: Theme.family
                        font.pixelSize: Theme.caption
                        elide: Text.ElideRight
                    }
                }
            }
        }
    }

    Spinner { anchors.centerIn: parent; visible: stations.loading && stations.count === 0 }
    EmptyState {
        anchors.centerIn: parent
        visible: !stations.loading && view.loaded && stations.count === 0
        icon: view.search ? "search" : "live"
        title: view.search ? qsTr("No radio stations match “%1”").arg(view.search) : qsTr("No radio stations yet")
        message: view.search ? qsTr("Try a station name or artist name.") : qsTr("Pick one or more artists from your library to create an endless shuffled radio station.")
        actionText: view.search ? "" : qsTr("New station")
        onAction: view.newStation()
    }
}
