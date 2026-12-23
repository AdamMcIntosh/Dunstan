import QtQuick
import QtQuick.Controls.Basic as T
import QtQuick.Layouts
import Dustan

// Create or edit a saved multi-artist shuffled radio station.
Sheet {
    id: sheet
    signal saved(string name)

    property string editingId: ""
    property string preselectedArtist: ""
    property string autoName: ""
    property var artists: []
    property var selected: ({})
    property string filter: ""
    property string error: ""
    property bool busy: false
    property bool loading: false

    readonly property bool isEditing: editingId.length > 0
    title: isEditing ? qsTr("Edit station") : qsTr("New radio station")
    subtitle: qsTr("Pick one or more artists. Every song in your library by them plays shuffled on an endless loop.")
    preferredWidth: Theme.s(680)
    preferredHeight: Theme.s(760)

    readonly property var visibleArtists: filter.length === 0 ? artists
        : artists.filter(a => a.name.toLowerCase().indexOf(filter.toLowerCase()) >= 0)

    readonly property var summary: {
        let count = 0, tracks = 0
        for (const a of artists)
            if (selected[a.name.toLowerCase()]) { count++; tracks += (a.trackCount || 0) }
        return { count: count, tracks: tracks }
    }

    function openNew(artistName) {
        editingId = ""
        preselectedArtist = artistName || ""
        autoName = ""
        nameField.text = ""
        selected = {}
        error = ""
        search.clear()
        if (preselectedArtist.length > 0) {
            const next = {}
            next[preselectedArtist.toLowerCase()] = preselectedArtist
            selected = next
            autoName = preselectedArtist + qsTr(" Radio")
            nameField.text = autoName
        }
        open()
    }

    function openEdit(station) {
        if (!station) return
        editingId = station.id || ""
        preselectedArtist = ""
        autoName = ""
        nameField.text = station.name || ""
        const next = {}
        const list = Array.isArray(station.artists) ? station.artists : []
        for (const name of list) next[name.toLowerCase()] = name
        selected = next
        error = ""
        search.clear()
        open()
    }

    onOpened: {
        loading = true
        Bridge.call("music.artists", {}, (result, err) => {
            loading = false
            if (err) error = err
            else artists = result || []
        })
        nameField.input.forceActiveFocus()
    }

    function toggleArtist(name) {
        const key = name.toLowerCase()
        const next = Object.assign({}, selected)
        if (next[key]) {
            delete next[key]
        } else {
            next[key] = name
            if (Object.keys(next).length === 1 && (nameField.text.trim().length === 0 || nameField.text === autoName)) {
                autoName = name + qsTr(" Radio")
                nameField.text = autoName
            }
        }
        selected = next
    }

    function submit() {
        error = ""
        const picked = Object.keys(selected).map(k => selected[k])
        const params = { name: nameField.text.trim(), artists: picked }
        if (isEditing) params.id = editingId
        busy = true
        Bridge.call(isEditing ? "radio.update" : "radio.create", params, (result, err) => {
            busy = false
            if (err) { error = err; return }
            sheet.close()
            sheet.saved(result.name)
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
        spacing: Theme.s(16)

        Field {
            id: nameField
            Layout.fillWidth: true
            label: qsTr("Station name")
            placeholder: qsTr("e.g. Grateful Dead Radio or Jam Bands")
        }
        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.s(12)
            Text {
                text: qsTr("Artists")
                color: Theme.text2
                font.family: Theme.family; font.pixelSize: Theme.label; font.weight: Font.Medium
            }
            Item { Layout.fillWidth: true }
            SearchField {
                id: search
                Layout.preferredWidth: Theme.s(260)
                implicitHeight: Theme.s(34)
                placeholder: qsTr("Filter artists")
                onSearch: text => sheet.filter = text
            }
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
                id: list
                anchors { fill: parent; margins: Theme.s(6) }
                clip: true
                model: sheet.visibleArtists
                boundsBehavior: Flickable.StopAtBounds
                T.ScrollBar.vertical: ThinScrollBar {}
                delegate: Item {
                    id: rowItem
                    required property var modelData
                    readonly property bool isOn: !!sheet.selected[modelData.name.toLowerCase()]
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
                        onClicked: sheet.toggleArtist(rowItem.modelData.name)
                    }
                    RowLayout {
                        anchors { fill: parent; leftMargin: Theme.s(12); rightMargin: Theme.s(14) }
                        spacing: Theme.s(14)
                        Check { checked: rowItem.isOn }
                        Artwork {
                            Layout.preferredWidth: Theme.s(36)
                            Layout.preferredHeight: Theme.s(36)
                            circle: true
                            source: rowItem.modelData.art ? Platform.fileUrl(rowItem.modelData.art) : ""
                            name: rowItem.modelData.name
                        }
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: Theme.s(2)
                            Text {
                                Layout.fillWidth: true
                                text: rowItem.modelData.name
                                color: Theme.text
                                font.family: Theme.family; font.pixelSize: Theme.body; font.weight: Font.Medium
                                elide: Text.ElideRight
                            }
                            Text {
                                Layout.fillWidth: true
                                text: qsTr("%1  ·  %2").arg(Theme.plural(rowItem.modelData.albumCount, qsTr("album"))).arg(Theme.plural(rowItem.modelData.trackCount, qsTr("song")))
                                color: Theme.text3
                                font.family: Theme.family; font.pixelSize: Theme.caption
                                elide: Text.ElideRight
                            }
                        }
                    }
                }
            }
            Spinner { anchors.centerIn: parent; visible: sheet.loading }
            Text {
                anchors.centerIn: parent
                visible: !sheet.loading && sheet.artists.length === 0 && !sheet.error
                width: parent.width - Theme.s(60)
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.Wrap
                text: qsTr("No artists yet. Scan your music folder in Settings first.")
                color: Theme.text2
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
            text: sheet.summary.count > 0
                  ? qsTr("%1  ·  %2").arg(Theme.plural(sheet.summary.count, qsTr("artist"))).arg(Theme.plural(sheet.summary.tracks, qsTr("song")))
                  : qsTr("Pick at least one artist")
            color: Theme.text2
            font.family: Theme.family; font.pixelSize: Theme.label
            elide: Text.ElideRight
        },
        PillButton { text: qsTr("Cancel"); kind: "ghost"; onClicked: sheet.close() },
        PillButton {
            text: sheet.busy ? qsTr("Saving…") : (sheet.isEditing ? qsTr("Save changes") : qsTr("Create station"))
            kind: "primary"
            glyph: "live"
            enabled: !sheet.busy && nameField.text.trim().length > 0 && sheet.summary.count > 0
            onClicked: sheet.submit()
        }
    ]
}
