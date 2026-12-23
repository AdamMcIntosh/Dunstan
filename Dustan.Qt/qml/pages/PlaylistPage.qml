import QtQuick
import QtQuick.Controls.Basic as T
import QtQuick.Effects
import QtQuick.Layouts
import Dustan

// Playlist detail: hero artwork mosaic, playback/management actions, and reorderable track list.
FocusScope {
    id: page
    readonly property var app: T.ApplicationWindow.window
    readonly property var stack: T.StackView.view
    property string playlistId
    property var playlist: null
    property real total: 0
    readonly property var artsList: playlist && Array.isArray(playlist.arts) ? playlist.arts : []
    readonly property bool isMosaic: artsList.length >= 2

    function load() {
        Bridge.load(tracks, "playlist.get", { id: playlistId }, "tracks", (result, error) => {
            if (error) { app.toast(error, "error"); if (page.stack) page.stack.pop(); return }
            playlist = result.playlist
            total = result.duration
        })
    }
    function removePlaylist() {
        Bridge.call("playlist.remove", { id: playlistId }, (r, err) => {
            if (err) { app.toast(err, "error"); return }
            app.toast(qsTr("Deleted playlist “%1”").arg(playlist ? playlist.name : ""), "info")
            if (page.stack) page.stack.pop()
        })
    }
    function moveTrack(trackId, delta) {
        Bridge.call("playlist.moveTrack", { id: playlistId, trackId: trackId, delta: delta }, (r, err) => {
            if (err) app.toast(err, "error")
        })
    }
    function removeTrack(trackId) {
        Bridge.call("playlist.removeTrack", { id: playlistId, trackId: trackId }, (r, err) => {
            if (err) app.toast(err, "error")
        })
    }

    Component.onCompleted: load()
    Connections {
        target: page.app
        function onLibraryChanged(kind) {
            if (kind === "playlist" || kind === "music") page.load()
        }
    }

    JsonListModel { id: tracks; roles: ["id", "title", "artist", "album", "albumArtist", "albumId", "artistId", "trackNumber", "discNumber", "year", "genre", "duration", "file", "art"] }

    ListView {
        id: list
        anchors.fill: parent
        property bool userScrolled: false
        onMovementStarted: userScrolled = true
        onOriginYChanged: if (!userScrolled) Qt.callLater(positionViewAtBeginning)
        model: tracks
        focus: true
        keyNavigationEnabled: true
        currentIndex: -1
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        bottomMargin: Theme.s(32)
        leftMargin: (app ? app.pagePadding : 0)
        rightMargin: (app ? app.pagePadding : 0)
        T.ScrollBar.vertical: ThinScrollBar {}

        header: Item {
            width: ListView.view.width - (app ? app.pagePadding : 0) * 2
            height: hero.y + hero.implicitHeight + Theme.s(28)
            IconButton {
                id: back
                y: Theme.s(20)
                glyph: "back"
                tip: qsTr("Back")
                onClicked: page.stack.pop()
            }
            RowLayout {
                id: hero
                anchors { left: parent.left; right: parent.right; top: back.bottom; topMargin: Theme.s(16) }
                spacing: Theme.s(36)

                Rectangle {
                    readonly property real edge: Math.min(Theme.s(220), page.width * 0.22)
                    Layout.preferredWidth: edge
                    Layout.preferredHeight: edge
                    radius: Theme.radiusM
                    color: Theme.surface2
                    clip: true
                    layer.enabled: true
                    layer.effect: MultiEffect { shadowEnabled: true; shadowColor: "#000000"; shadowOpacity: 0.6; shadowBlur: 1.0; shadowVerticalOffset: 14 }

                    Artwork {
                        anchors.fill: parent
                        visible: !page.isMosaic
                        source: page.playlist && page.playlist.art ? Platform.fileUrl(page.playlist.art) : ""
                        name: page.playlist ? page.playlist.name : ""
                        radius: Theme.radiusM
                    }
                    Grid {
                        anchors.fill: parent
                        visible: page.isMosaic
                        columns: 2
                        rows: 2
                        Repeater {
                            model: page.isMosaic ? 4 : 0
                            Artwork {
                                required property int index
                                width: parent.width / 2
                                height: parent.height / 2
                                radius: 0
                                readonly property string path: page.artsList.length > 0 ? page.artsList[index % page.artsList.length] : ""
                                source: path ? Platform.fileUrl(path) : ""
                                name: (page.playlist ? page.playlist.name : "") + index
                            }
                        }
                    }
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignBottom
                    spacing: Theme.s(10)
                    Text {
                        text: qsTr("PLAYLIST")
                        color: Theme.text2
                        font.family: Theme.family
                        font.pixelSize: Theme.overline
                        font.weight: Font.DemiBold
                        font.letterSpacing: 1.4
                    }
                    Text {
                        Layout.fillWidth: true
                        text: page.playlist ? page.playlist.name : ""
                        color: Theme.text
                        font.family: Theme.family
                        font.pixelSize: Theme.display
                        font.weight: Font.Bold
                        font.letterSpacing: -1
                        wrapMode: Text.Wrap
                        maximumLineCount: 2
                        elide: Text.ElideRight
                    }
                    Text {
                        Layout.fillWidth: true
                        text: [Theme.plural(tracks.count, qsTr("song")), Theme.duration(page.total)].filter(x => x !== "").join("  ·  ")
                        color: Theme.text2
                        font.family: Theme.family
                        font.pixelSize: Theme.label
                        elide: Text.ElideRight
                    }
                    Flow {
                        Layout.fillWidth: true
                        Layout.topMargin: Theme.s(10)
                        spacing: Theme.s(10)
                        PillButton {
                            kind: "primary"
                            glyph: "play"
                            text: qsTr("Play")
                            enabled: tracks.count > 0
                            onClicked: page.app.playPlaylist({ id: page.playlistId, shuffle: false })
                        }
                        PillButton {
                            glyph: "shuffle"
                            text: qsTr("Shuffle")
                            enabled: tracks.count > 0
                            onClicked: page.app.playPlaylist({ id: page.playlistId, shuffle: true })
                        }
                        PillButton {
                            kind: "ghost"
                            glyph: "plus"
                            text: qsTr("Add songs")
                            enabled: page.playlist !== null
                            onClicked: page.app.openAddSongsToPlaylist(page.playlist)
                        }
                        IconButton {
                            glyph: "edit"
                            tip: qsTr("Rename playlist")
                            diameter: Theme.s(40)
                            enabled: page.playlist !== null
                            onClicked: page.app.openRenamePlaylist(page.playlist)
                        }
                        IconButton {
                            glyph: "trash"
                            tip: qsTr("Delete playlist")
                            diameter: Theme.s(40)
                            enabled: page.playlist !== null
                            onClicked: page.removePlaylist()
                        }
                    }
                }
            }
        }

        delegate: TrackRow {
            required property var model
            required property int index
            width: ListView.view.width - (app ? app.pagePadding : 0) * 2
            focus: ListView.isCurrentItem
            number: index + 1
            showArt: true
            showAlbum: true
            title: model.title
            subtitle: model.artist
            album: model.album
            duration: model.duration
            art: model.art ? Platform.fileUrl(model.art) : ""
            current: page.app.music.track !== null && page.app.music.track.id === model.id
            playing: page.app.music.playing
            canMoveUp: index > 0
            canMoveDown: index + 1 < tracks.count
            removable: true
            onActivated: page.app.playPlaylist({ id: page.playlistId, trackId: model.id, shuffle: false })
            onMoveUp: page.moveTrack(model.id, -1)
            onMoveDown: page.moveTrack(model.id, 1)
            onRemoveRequested: page.removeTrack(model.id)
            onEdit: page.app.editTrack(tracks.get(index))
            onAlbumClicked: if (model.albumId) page.app.openAlbum(model.albumId)
        }
    }

    EmptyState {
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.top: parent.top
        anchors.topMargin: Theme.s(360)
        visible: !tracks.loading && page.playlist !== null && tracks.count === 0
        icon: "queue"
        title: qsTr("This playlist is empty")
        message: qsTr("Add songs from here, or click + on any song or album in your library.")
        actionText: qsTr("Add songs")
        onAction: page.app.openAddSongsToPlaylist(page.playlist)
    }
}
