import QtQuick
import QtQuick.Controls.Basic as T
import QtQuick.Layouts
import Dustan

// Create a playlist, rename a playlist, or add song(s)/album to an existing or new playlist.
Sheet {
    id: sheet
    signal done(string message)

    property string mode: "create" // "create" | "rename" | "add"
    property string targetId: ""
    property var payload: null     // { trackIds?, albumId?, label? }
    property var playlists: []
    property bool loading: false
    property bool busy: false
    property string error: ""

    title: mode === "rename" ? qsTr("Rename playlist")
         : mode === "add" ? qsTr("Add to playlist")
         : qsTr("New playlist")
    subtitle: mode === "add" && payload && payload.label ? qsTr("Choose a playlist for “%1”, or create a new one.").arg(payload.label)
            : mode === "rename" ? qsTr("Enter a new name for this playlist.")
            : qsTr("Give your playlist a name. You can add songs and albums anytime.")
    preferredWidth: Theme.s(540)
    preferredHeight: mode === "add" ? Theme.s(620) : Theme.s(290)

    function openCreate(seed) {
        mode = "create"
        targetId = ""
        payload = seed || null
        nameField.text = ""
        error = ""
        busy = false
        open()
    }

    function openRename(playlist) {
        if (!playlist) return
        mode = "rename"
        targetId = playlist.id || ""
        payload = null
        nameField.text = playlist.name || ""
        error = ""
        busy = false
        open()
    }

    function openAddTracks(item) {
        mode = "add"
        targetId = ""
        payload = item || null
        nameField.text = ""
        error = ""
        busy = false
        open()
    }

    onOpened: {
        if (mode === "add") {
            loading = true
            Bridge.call("playlist.list", {}, (result, err) => {
                loading = false
                if (err) error = err
                else playlists = result || []
            })
        }
        nameField.input.forceActiveFocus()
    }

    function addToExisting(pl) {
        if (!payload || busy) return
        error = ""
        busy = true
        const params = { id: pl.id }
        if (payload.trackIds) params.trackIds = payload.trackIds
        if (payload.albumId !== undefined) params.albumId = payload.albumId
        Bridge.call("playlist.addTracks", params, (result, err) => {
            busy = false
            if (err) { error = err; return }
            sheet.close()
            if (result.added > 0)
                sheet.done(qsTr("Added %1 to “%2”").arg(Theme.plural(result.added, qsTr("song"))).arg(pl.name))
            else
                sheet.done(qsTr("Already in “%1”").arg(pl.name))
        })
    }

    function submitName() {
        const clean = nameField.text.trim()
        if (clean.length === 0 || busy) return
        error = ""
        busy = true
        if (mode === "rename") {
            Bridge.call("playlist.rename", { id: targetId, name: clean }, (result, err) => {
                busy = false
                if (err) { error = err; return }
                sheet.close()
                sheet.done(qsTr("Renamed playlist to “%1”").arg(result.name))
            })
        } else {
            const params = { name: clean }
            if (payload && payload.trackIds) params.trackIds = payload.trackIds
            if (payload && payload.albumId !== undefined) params.albumId = payload.albumId
            Bridge.call("playlist.create", params, (result, err) => {
                busy = false
                if (err) { error = err; return }
                sheet.close()
                if (mode === "add")
                    sheet.done(qsTr("Created “%1” (%2)").arg(result.name).arg(Theme.plural(result.trackCount, qsTr("song"))))
                else
                    sheet.done(qsTr("Created playlist “%1”").arg(result.name))
            })
        }
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: Theme.s(14)

        Field {
            id: nameField
            Layout.fillWidth: true
            label: sheet.mode === "add" ? qsTr("Create new playlist") : qsTr("Playlist name")
            placeholder: qsTr("e.g. Road Trip or Late Night Dead")
            onAccepted: sheet.submitName()
        }

        Text {
            visible: sheet.mode === "add"
            text: qsTr("Existing playlists")
            color: Theme.text2
            font.family: Theme.family
            font.pixelSize: Theme.label
            font.weight: Font.Medium
        }

        Rectangle {
            visible: sheet.mode === "add"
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
                model: sheet.playlists
                boundsBehavior: Flickable.StopAtBounds
                T.ScrollBar.vertical: ThinScrollBar {}
                delegate: Item {
                    id: row
                    required property var modelData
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
                        onClicked: sheet.addToExisting(row.modelData)
                    }
                    RowLayout {
                        anchors { fill: parent; leftMargin: Theme.s(12); rightMargin: Theme.s(14) }
                        spacing: Theme.s(14)
                        Artwork {
                            Layout.preferredWidth: Theme.s(36)
                            Layout.preferredHeight: Theme.s(36)
                            source: row.modelData.art ? Platform.fileUrl(row.modelData.art) : ""
                            name: row.modelData.name
                            radius: Theme.s(5)
                        }
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: Theme.s(2)
                            Text {
                                Layout.fillWidth: true
                                text: row.modelData.name
                                color: Theme.text
                                font.family: Theme.family; font.pixelSize: Theme.body; font.weight: Font.Medium
                                elide: Text.ElideRight
                            }
                            Text {
                                Layout.fillWidth: true
                                text: Theme.plural(row.modelData.trackCount || 0, qsTr("song"))
                                color: Theme.text3
                                font.family: Theme.family; font.pixelSize: Theme.caption
                            }
                        }
                        Icon { name: "plus"; size: Theme.s(16); color: Theme.text2 }
                    }
                }
            }
            Spinner { anchors.centerIn: parent; visible: sheet.loading }
            Text {
                anchors.centerIn: parent
                visible: !sheet.loading && sheet.playlists.length === 0
                text: qsTr("No playlists yet — enter a name above to create one.")
                color: Theme.text3
                font.family: Theme.family; font.pixelSize: Theme.label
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
        Item { Layout.fillWidth: true },
        PillButton { text: qsTr("Cancel"); kind: "ghost"; onClicked: sheet.close() },
        PillButton {
            text: sheet.busy ? qsTr("Saving…")
                : sheet.mode === "rename" ? qsTr("Save name")
                : sheet.mode === "add" ? qsTr("Create & add")
                : qsTr("Create playlist")
            kind: "primary"
            glyph: sheet.mode === "rename" ? "check" : "plus"
            enabled: !sheet.busy && nameField.text.trim().length > 0
            onClicked: sheet.submitName()
        }
    ]
}
