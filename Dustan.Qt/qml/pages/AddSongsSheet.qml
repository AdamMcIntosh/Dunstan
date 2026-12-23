import QtQuick
import QtQuick.Controls.Basic as T
import QtQuick.Layouts
import Dustan

// Search and pick songs from the entire library to add to a playlist.
Sheet {
    id: sheet
    signal done(string message)

    property var playlist: null
    property string filter: ""
    property var selected: ({})
    property bool busy: false
    property string error: ""

    readonly property int selectedCount: Object.keys(selected).length

    title: playlist ? qsTr("Add songs to “%1”").arg(playlist.name) : qsTr("Add songs")
    subtitle: qsTr("Search by song, artist, album or folder path and click songs to select them.")
    preferredWidth: Theme.s(760)
    preferredHeight: Theme.s(780)

    JsonListModel { id: songs; roles: ["id", "title", "artist", "album", "albumArtist", "albumId", "artistId", "trackNumber", "discNumber", "year", "genre", "duration", "file", "art"] }

    function openForPlaylist(pl) {
        if (!pl) return
        playlist = pl
        selected = {}
        error = ""
        busy = false
        filter = ""
        search.clear()
        open()
    }

    function reload() {
        if (Bridge.ready) Bridge.load(songs, "music.tracks", { search: filter })
    }

    onOpened: {
        reload()
        search.input.forceActiveFocus()
    }
    onFilterChanged: if (opened) reload()

    function toggleTrack(id) {
        const key = String(id)
        const next = Object.assign({}, selected)
        if (next[key]) delete next[key]
        else next[key] = id
        selected = next
    }

    function submit() {
        if (!playlist || selectedCount === 0 || busy) return
        error = ""
        busy = true
        const ids = Object.keys(selected).map(k => selected[k])
        Bridge.call("playlist.addTracks", { id: playlist.id, trackIds: ids }, (result, err) => {
            busy = false
            if (err) { error = err; return }
            sheet.close()
            if (result.added > 0)
                sheet.done(qsTr("Added %1 to “%2”").arg(Theme.plural(result.added, qsTr("song"))).arg(playlist.name))
            else
                sheet.done(qsTr("Those songs are already in “%1”").arg(playlist.name))
        })
    }

    component Check: Rectangle {
        property bool checked: false
        width: Theme.s(20); height: width
        radius: Theme.s(5)
        color: checked ? Theme.accent : "transparent"
        border.width: checked ? 0 : Theme.s(2)
        border.color: Theme.lineStrong
        Behavior on color { ColorAnimation { duration: Theme.fast } }
        Icon {
            anchors.centerIn: parent
            visible: parent.checked
            name: "check"; size: Theme.s(15); weight: 2.6
            color: Theme.accentText
        }
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: Theme.s(14)

        SearchField {
            id: search
            Layout.fillWidth: true
            placeholder: qsTr("Search songs, artists or albums")
            onSearch: text => sheet.filter = text
        }

        Rectangle {
            Layout.fillWidth: true
            Layout.fillHeight: true
            radius: Theme.radiusM
            color: Theme.surface2
            border.width: 1
            border.color: Theme.line
            clip: true

            ListView {
                anchors { fill: parent; margins: Theme.s(6) }
                clip: true
                model: songs
                cacheBuffer: Theme.s(900)
                boundsBehavior: Flickable.StopAtBounds
                T.ScrollBar.vertical: ThinScrollBar {}
                delegate: Item {
                    id: row
                    required property var model
                    readonly property bool isOn: !!sheet.selected[String(model.id)]
                    width: ListView.view.width
                    height: Theme.s(54)

                    Rectangle {
                        anchors.fill: parent
                        radius: Theme.radiusS
                        color: rowArea.containsMouse ? Theme.hover : "transparent"
                    }
                    MouseArea {
                        id: rowArea
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: sheet.toggleTrack(row.model.id)
                    }
                    RowLayout {
                        anchors { fill: parent; leftMargin: Theme.s(12); rightMargin: Theme.s(14) }
                        spacing: Theme.s(14)
                        Check { checked: row.isOn }
                        Artwork {
                            Layout.preferredWidth: Theme.s(36)
                            Layout.preferredHeight: Theme.s(36)
                            source: row.model.art ? Platform.fileUrl(row.model.art) : ""
                            name: row.model.album
                            radius: Theme.s(4)
                        }
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: Theme.s(2)
                            Text {
                                Layout.fillWidth: true
                                text: row.model.title
                                color: Theme.text
                                font.family: Theme.family; font.pixelSize: Theme.body; font.weight: Font.Medium
                                elide: Text.ElideRight
                            }
                            Text {
                                Layout.fillWidth: true
                                text: row.model.artist + "  ·  " + row.model.album
                                color: Theme.text3
                                font.family: Theme.family; font.pixelSize: Theme.caption
                                elide: Text.ElideRight
                            }
                        }
                        Text {
                            text: Theme.clock(row.model.duration)
                            color: Theme.text3
                            font.family: Theme.family; font.pixelSize: Theme.caption
                            font.features: { "tnum": 1 }
                        }
                    }
                }
            }
            Spinner { anchors.centerIn: parent; visible: songs.loading && songs.count === 0 }
            Text {
                anchors.centerIn: parent
                visible: !songs.loading && songs.count === 0
                text: sheet.filter ? qsTr("No songs match “%1”").arg(sheet.filter) : qsTr("No songs yet.")
                color: Theme.text3
                font.family: Theme.family; font.pixelSize: Theme.body
            }
        }

        Text {
            Layout.fillWidth: true
            visible: sheet.error.length > 0
            text: sheet.error
            color: Theme.live
            font.family: Theme.family; font.pixelSize: Theme.label
            wrapMode: Text.Wrap
        }
    }

    footer: [
        Text {
            Layout.fillWidth: true
            text: sheet.selectedCount > 0 ? qsTr("%1 selected").arg(Theme.plural(sheet.selectedCount, qsTr("song"))) : qsTr("Select songs to add")
            color: Theme.text2
            font.family: Theme.family; font.pixelSize: Theme.label
        },
        PillButton { text: qsTr("Cancel"); kind: "ghost"; onClicked: sheet.close() },
        PillButton {
            text: sheet.busy ? qsTr("Adding…") : qsTr("Add songs")
            kind: "primary"
            glyph: "plus"
            enabled: !sheet.busy && sheet.selectedCount > 0
            onClicked: sheet.submit()
        }
    ]
}
