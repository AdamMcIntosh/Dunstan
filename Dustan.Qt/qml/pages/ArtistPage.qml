import QtQuick
import QtQuick.Controls.Basic as T
import QtQuick.Effects
import QtQuick.Layouts
import Dustan

// Artist detail: discography grid and every song by the artist.
FocusScope {
    id: page
    readonly property var app: T.ApplicationWindow.window
    readonly property var stack: T.StackView.view
    readonly property real horizontalPadding: app
        ? Math.min(app.pagePadding, Math.max(Theme.s(16), Math.round(width * 0.06)))
        : Theme.s(width < Theme.s(700) ? 16 : 24)
    property var artistId
    property var artist: null
    property real total: 0

    function load() {
        const firstLoad = page.artist === null
        Bridge.load(tracks, "music.artist", { id: artistId }, "tracks", (result, error) => {
            if (error) { app.toast(error, "error"); if (page.stack) page.stack.pop(); return }
            artist = result.artist
            total = result.duration
            albums.setItems(result.albums)
            if (firstLoad || !list.userScrolled) Qt.callLater(list.positionViewAtBeginning)
        })
    }
    function ensureVisible(item) {
        if (!item) return
        const p = item.mapToItem(list.contentItem, 0, 0)
        const minY = list.originY - list.topMargin
        const maxY = Math.max(minY, list.originY + list.contentHeight + list.bottomMargin - list.height)
        const pad = Theme.s(24)
        if (p.y - pad < list.contentY) {
            list.userScrolled = true
            list.contentY = Math.max(minY, p.y - pad)
        } else if (p.y + item.height + pad > list.contentY + list.height) {
            list.userScrolled = true
            list.contentY = Math.min(maxY, p.y + item.height + pad - list.height)
        }
    }
    function focusAlbum(index) {
        return list.headerItem ? list.headerItem.focusAlbum(index) : false
    }
    Component.onCompleted: load()
    Connections { target: page.app; function onLibraryChanged(kind) { if (kind === "music") page.load() } }

    JsonListModel { id: tracks; roles: ["id", "title", "artist", "album", "albumArtist", "albumId", "artistId", "trackNumber", "discNumber", "year", "genre", "duration", "file", "art"] }
    JsonListModel { id: albums; roles: ["id", "name", "artist", "year", "trackCount", "art"] }

    ListView {
        id: list
        anchors.fill: parent
        // The header grows as artwork and details load; stay at the top until the user scrolls,
        // and preserve scroll offset relative to the top of the page when the grid reflows.
        property bool userScrolled: false
        property bool hasOriginBaseline: false
        property real lastOriginY: 0
        property real pendingOriginDelta: 0
        Component.onCompleted: { lastOriginY = originY; hasOriginBaseline = true }
        onMovementStarted: userScrolled = true
        onOriginYChanged: {
            if (!hasOriginBaseline) {
                lastOriginY = originY
                hasOriginBaseline = true
                return
            }
            pendingOriginDelta += originY - lastOriginY
            lastOriginY = originY
            Qt.callLater(() => {
                const delta = pendingOriginDelta
                pendingOriginDelta = 0
                if (!userScrolled) {
                    positionViewAtBeginning()
                } else if (delta !== 0) {
                    const minY = originY - topMargin
                    const maxY = Math.max(minY, originY + contentHeight + bottomMargin - height)
                    contentY = Math.max(minY, Math.min(maxY, contentY + delta))
                }
            })
        }
        onHeightChanged: if (userScrolled) returnToBounds()
        model: tracks
        clip: true
        focus: true
        keyNavigationEnabled: true
        currentIndex: -1
        cacheBuffer: Theme.s(1000)
        flickableDirection: Flickable.VerticalFlick
        boundsBehavior: Flickable.StopAtBounds
        leftMargin: page.horizontalPadding
        rightMargin: page.horizontalPadding
        bottomMargin: Theme.s(48)
        T.ScrollBar.vertical: ThinScrollBar {
            onPressedChanged: if (pressed) list.userScrolled = true
        }
        Keys.onPressed: event => {
            if (currentIndex < 0) {
                if (event.key === Qt.Key_Down || event.key === Qt.Key_Right) {
                    if (albums.count > 0 && page.focusAlbum(0)) {
                        event.accepted = true
                    } else if (count > 0) {
                        currentIndex = 0
                        positionViewAtIndex(0, ListView.Contain)
                        event.accepted = true
                    }
                }
            } else if (currentIndex === 0 && event.key === Qt.Key_Up && list.headerItem) {
                if (list.headerItem.focusFromSongsUp())
                    event.accepted = true
            }
        }

        header: Column {
            id: headerRoot
            width: Math.max(0, ListView.view.width - page.horizontalPadding * 2)
            spacing: Theme.s(16)
            readonly property alias albumColumns: albumGrid.columns

            function focusAlbum(index) {
                if (index < 0 || index >= albumRepeater.count) return false
                const item = albumRepeater.itemAt(index)
                if (!item) return false
                list.currentIndex = -1
                item.forceActiveFocus()
                return true
            }
            function focusBelowHero() {
                if (albums.count > 0 && headerRoot.focusAlbum(0)) return true
                if (tracks.count > 0) {
                    list.currentIndex = 0
                    list.forceActiveFocus()
                    list.positionViewAtIndex(0, ListView.Contain)
                    return true
                }
                return false
            }
            function focusFromSongsUp() {
                if (albums.count > 0) {
                    const cols = Math.max(1, albumGrid.columns)
                    const lastRowStart = Math.floor((albums.count - 1) / cols) * cols
                    return headerRoot.focusAlbum(lastRowStart)
                }
                list.currentIndex = -1
                if (playArtistButton.enabled) playArtistButton.forceActiveFocus()
                else backButton.forceActiveFocus()
                return true
            }

            Item { width: 1; height: Theme.s(4) }
            IconButton {
                id: backButton
                glyph: "back"
                tip: qsTr("Back")
                onActiveFocusChanged: if (activeFocus) page.ensureVisible(backButton)
                onClicked: page.stack.pop()
                Keys.onDownPressed: event => {
                    if (playArtistButton.enabled) {
                        playArtistButton.forceActiveFocus()
                        event.accepted = true
                    } else if (headerRoot.focusBelowHero()) {
                        event.accepted = true
                    }
                }
            }
            GridLayout {
                id: heroLayout
                width: parent.width
                columns: width < Theme.s(440) ? 1 : 2
                columnSpacing: width < Theme.s(640) ? Theme.s(20) : Theme.s(32)
                rowSpacing: Theme.s(16)
                Artwork {
                    readonly property real edge: heroLayout.columns === 1
                        ? Math.min(Theme.s(144), Math.max(Theme.s(88), heroLayout.width * 0.5))
                        : Math.min(Theme.s(176), Math.max(Theme.s(104), heroLayout.width * 0.26))
                    Layout.preferredWidth: edge
                    Layout.preferredHeight: edge
                    circle: true
                    source: page.artist && page.artist.art ? Platform.fileUrl(page.artist.art) : ""
                    name: page.artist ? page.artist.name : ""
                    layer.enabled: true
                    layer.effect: MultiEffect { shadowEnabled: true; shadowColor: "#000000"; shadowOpacity: 0.55; shadowBlur: 1.0; shadowVerticalOffset: 12 }
                }
                ColumnLayout {
                    id: heroInfo
                    Layout.fillWidth: true
                    spacing: Theme.s(10)
                    Text {
                        text: qsTr("ARTIST")
                        color: Theme.text2
                        font.family: Theme.family
                        font.pixelSize: Theme.overline
                        font.weight: Font.DemiBold
                        font.letterSpacing: 1.4
                    }
                    Text {
                        Layout.fillWidth: true
                        text: page.artist ? page.artist.name : ""
                        color: Theme.text
                        font.family: Theme.family
                        font.pixelSize: heroInfo.width < Theme.s(360) ? Theme.title : Theme.display
                        font.weight: Font.Bold
                        font.letterSpacing: -1
                        elide: Text.ElideRight
                    }
                    Text {
                        Layout.fillWidth: true
                        text: page.artist ? [Theme.plural(albums.count, qsTr("album")), Theme.plural(tracks.count, qsTr("song")), Theme.duration(page.total)].filter(x => x !== "").join("  ·  ") : ""
                        color: Theme.text2
                        font.family: Theme.family
                        font.pixelSize: Theme.label
                        elide: Text.ElideRight
                    }
                    Flow {
                        Layout.fillWidth: true
                        Layout.topMargin: Theme.s(8)
                        spacing: Theme.s(10)
                        PillButton {
                            id: playArtistButton
                            kind: "primary"
                            glyph: "play"
                            text: qsTr("Play")
                            enabled: tracks.count > 0
                            onActiveFocusChanged: if (activeFocus) page.ensureVisible(playArtistButton)
                            onClicked: page.app.playMusic({ source: "artist", id: page.artistId, shuffle: false })
                            Keys.onUpPressed: event => { backButton.forceActiveFocus(); event.accepted = true }
                            Keys.onDownPressed: event => { if (headerRoot.focusBelowHero()) event.accepted = true }
                        }
                        PillButton {
                            id: shuffleArtistButton
                            glyph: "shuffle"
                            text: qsTr("Shuffle")
                            enabled: tracks.count > 0
                            onActiveFocusChanged: if (activeFocus) page.ensureVisible(shuffleArtistButton)
                            onClicked: page.app.playMusic({ source: "artist", id: page.artistId, shuffle: true })
                            Keys.onUpPressed: event => { backButton.forceActiveFocus(); event.accepted = true }
                            Keys.onDownPressed: event => { if (headerRoot.focusBelowHero()) event.accepted = true }
                        }
                        PillButton {
                            id: radioArtistButton
                            glyph: "live"
                            text: qsTr("Start radio")
                            enabled: tracks.count > 0
                            onActiveFocusChanged: if (activeFocus) page.ensureVisible(radioArtistButton)
                            onClicked: page.app.playRadio({ artistId: page.artistId })
                            Keys.onUpPressed: event => { backButton.forceActiveFocus(); event.accepted = true }
                            Keys.onDownPressed: event => { if (headerRoot.focusBelowHero()) event.accepted = true }
                        }
                        PillButton {
                            id: saveStationButton
                            kind: "ghost"
                            glyph: "plus"
                            text: qsTr("Save as station")
                            enabled: tracks.count > 0 && page.artist !== null
                            onActiveFocusChanged: if (activeFocus) page.ensureVisible(saveStationButton)
                            onClicked: page.app.openCreateRadio(page.artist.name)
                            Keys.onUpPressed: event => { backButton.forceActiveFocus(); event.accepted = true }
                            Keys.onDownPressed: event => { if (headerRoot.focusBelowHero()) event.accepted = true }
                        }
                    }
                }
            }
            SectionTitle {
                width: parent.width
                visible: albums.count > 0
                text: qsTr("Albums")
                detail: albums.count
            }
            Grid {
                id: albumGrid
                width: parent.width
                visible: albums.count > 0
                readonly property int gap: Theme.s(width < Theme.s(560) ? 16 : 22)
                readonly property int minCard: Theme.s(width < Theme.s(560) ? 136 : 168)
                columns: Math.max(1, Math.floor((Math.max(0, width) + gap) / (minCard + gap)))
                columnSpacing: gap
                rowSpacing: Theme.s(26)
                readonly property real cardWidth: Math.max(0, Math.floor((width - gap * (columns - 1)) / columns))

                Repeater {
                    id: albumRepeater
                    model: albums
                    delegate: AlbumCard {
                        id: albumCard
                        required property var model
                        required property int index
                        width: albumGrid.cardWidth
                        titleLines: 2
                        activeFocusOnTab: true
                        art: model.art ? Platform.fileUrl(model.art) : ""
                        title: model.name
                        subtitle: model.year > 0 ? String(model.year) : Theme.plural(model.trackCount, qsTr("song"))
                        onActiveFocusChanged: if (activeFocus) { list.currentIndex = -1; page.ensureVisible(albumCard) }
                        onOpen: page.app.openAlbum(model.id)
                        onPlay: page.app.playMusic({ source: "album", id: model.id })
                        Keys.onLeftPressed: event => {
                            if (index > 0 && headerRoot.focusAlbum(index - 1))
                                event.accepted = true
                        }
                        Keys.onRightPressed: event => {
                            if (index + 1 < albums.count && headerRoot.focusAlbum(index + 1))
                                event.accepted = true
                        }
                        Keys.onUpPressed: event => {
                            if (index >= albumGrid.columns) {
                                headerRoot.focusAlbum(index - albumGrid.columns)
                            } else if (playArtistButton.enabled) {
                                playArtistButton.forceActiveFocus()
                            } else {
                                backButton.forceActiveFocus()
                            }
                            event.accepted = true
                        }
                        Keys.onDownPressed: event => {
                            const cols = albumGrid.columns
                            const lastRowStart = Math.floor((albums.count - 1) / cols) * cols
                            if (index + cols < albums.count) {
                                headerRoot.focusAlbum(index + cols)
                                event.accepted = true
                            } else if (index < lastRowStart) {
                                headerRoot.focusAlbum(albums.count - 1)
                                event.accepted = true
                            } else if (tracks.count > 0) {
                                list.currentIndex = 0
                                list.forceActiveFocus()
                                list.positionViewAtIndex(0, ListView.Contain)
                                event.accepted = true
                            }
                        }
                    }
                }
            }
            Item { width: 1; height: Theme.s(1); visible: albums.count > 0 && tracks.count > 0 }
            SectionTitle {
                width: parent.width
                visible: tracks.count > 0 || (page.artist !== null && albums.count === 0)
                text: qsTr("Songs")
                detail: tracks.count
            }
        }

        delegate: TrackRow {
            required property var model
            required property int index
            width: Math.max(0, ListView.view.width - page.horizontalPadding * 2)
            focus: ListView.isCurrentItem
            showArt: true
            showAlbum: true
            title: model.title
            subtitle: model.artist
            album: model.album
            duration: model.duration
            art: model.art ? Platform.fileUrl(model.art) : ""
            current: page.app.music.track !== null && page.app.music.track.id === model.id
            playing: page.app.music.playing
            onActivated: page.app.playMusic({ source: "artist", id: page.artistId, trackId: model.id, shuffle: false })
            canAddToPlaylist: true
            onAddToPlaylist: page.app.openAddToPlaylist({ trackIds: [model.id], label: model.title })
            onEdit: page.app.editTrack(tracks.get(index))
            onAlbumClicked: if (model.albumId) page.app.openAlbum(model.albumId)
        }
    }
}
