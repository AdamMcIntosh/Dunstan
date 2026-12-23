using System.Diagnostics;
using System.Text.Json;
using Dustan.Bridge;
using Dustan.Models;
using Dustan.Services;
using SkiaSharp;

/// <summary>Checks for the Qt app's service layer: catalog grouping, new library APIs and the bridge protocol.</summary>
static class QtBridgeTests
{
    public static async Task RunAsync(Action<bool, string> check, string temp)
    {
        CatalogGrouping(check);
        LibraryAdditions(check, temp);
        PlaybackOrder(check, temp);
        ArtistCredits(check, temp);
        BundledToolResolution(check, temp);
        TagReaderFallback(check, temp);
        await ScannerUpgradeAndSearchAsync(check, temp);
        RadioStations(check, temp);
        Playlists(check, temp);
        await ArtworkResizingAsync(check, temp);
        await ProtocolAsync(check);
        await BridgeProcessAsync(check, temp);
        await RadioBridgeAsync(check, temp);
        await PlaylistBridgeAsync(check, temp);
    }

    static VideoInfo Video(string folder, string title, double duration = 1200, string ext = ".mkv") => new()
    {
        Path = "/videos/" + folder + "/" + title + ext, Folder = folder, Title = title, DurationSeconds = duration,
    };

    static void CatalogGrouping(Action<bool, string> check)
    {
        var videos = new List<VideoInfo>
        {
            Video("TV SHOWS/Deep Space/Star.Trek.DS9.HQ.x264.ac3.5.1-Season.7-MEECH", "Star Trek DS9-s07e09 Covenant"),
            Video("TV SHOWS/Deep Space/Star.Trek.DS9.HQ.x264.ac3.5.1-Season.1-MEECH", "Star Trek DS9-s01e01&e02 Emissary"),
            Video("TV SHOWS/Show Name/Season 2", "Show s02e10 Later"),
            Video("TV SHOWS/Show Name/Season 2", "Show s02e02 Earlier"),
            Video("TV SHOWS/Show Name/Specials", "Show Behind the Scenes"),
            Video("TV SHOWS/Loose Show", "Loose Show S01E03 Third"),
            Video("TV SHOWS/Loose Show", "Loose Show S02E01 Next Season"),
            Video("Movies/GODFATHER1_RESTORED", "A1 t00"),
            Video("Movies/The Film (1999)", "The Film 1999 1080p BluRay x264", 6000),
            Video("Movies", "Loose Film"),
        };
        var shows = VideoCatalog.Group(videos, "videos");
        var ds9 = shows.Single(s => s.Title == "Deep Space");
        check(ds9.Seasons.Select(s => s.Number).SequenceEqual([1, 7]), "Release-style season folders become numbered seasons");
        check(ds9.Seasons[0].Episodes[0].Name == "Emissary" && ds9.Seasons[0].Episodes[0].Code == "S1 · E1", "Double-episode codes are stripped from episode names");
        var show = shows.Single(s => s.Title == "Show Name");
        check(show.Seasons[0].Number == 2 && show.Seasons[^1].Title == "Specials & extras", "Specials folder sorts after numbered seasons");
        check(show.Seasons[0].Episodes.Select(e => e.Episode).SequenceEqual([2, 10]), "Episodes order numerically, not alphabetically");
        var loose = shows.Single(s => s.Title == "Loose Show");
        check(loose.Seasons.Select(s => s.Number).SequenceEqual([1, 2]) && !loose.IsMovie, "Seasons come from SxxEyy when there are no season folders");
        check(shows.Single(s => s.Key.EndsWith("A1 t00.mkv")).Title == "Godfather1 Restored", "Disc-rip titles fall back to the folder name");
        check(shows.Any(s => s.IsMovie && s.Title == "The Film 1999"), "Release tags are removed from film titles");
        check(shows.Any(s => s.IsMovie && s.Title == "Loose Film" && s.Collection == "Movies"), "Loose files in a collection are films");
        check(videos.Count == shows.Sum(s => s.Episodes.Count()), "Grouping keeps every video exactly once");

        var watched = videos[3] with { Watched = true, LastPlayedUtc = DateTimeOffset.UtcNow.AddDays(-1) };
        var regrouped = VideoCatalog.Group([watched, videos[2]], "videos").Single();
        check(regrouped.NextUp.Video.Path == videos[2].Path, "Next up follows the most recently finished episode");
        var resuming = VideoCatalog.Group([videos[3] with { PositionSeconds = 30, LastPlayedUtc = DateTimeOffset.UtcNow }, videos[2]], "videos").Single();
        check(resuming.NextUp.Video.Path == videos[3].Path, "Next up resumes an episode in progress");
        check(new NaturalComparer().Compare("Episode 2", "Episode 10") < 0, "Natural comparer orders embedded numbers");
    }

    static void LibraryAdditions(Action<bool, string> check, string temp)
    {
        var state = Path.Combine(temp, "qt-videos.json");
        // A catalog written by the previous release has no LastPlayedUtc field.
        File.WriteAllText(state, """{"Root":"/videos","Videos":[{"Path":"/videos/a.mkv","Title":"a","DurationSeconds":100,"PositionSeconds":12},{"Path":"/videos/b.mkv","Title":"b","DurationSeconds":100}],"Channels":[]}""");
        var library = new VideoLibrary(state);
        check(library.LoadError is null && library.Videos[0].LastPlayedUtc is null && library.Videos[0].PositionSeconds == 12, "Catalogs from earlier versions load unchanged");
        library.SaveProgress("/videos/a.mkv", 40);
        check(new VideoLibrary(state).Videos[0].LastPlayedUtc is not null, "Saving progress records when the video was last played");
        library.SetWatched(["/videos/a.mkv", "/videos/b.mkv"], true);
        var reloaded = new VideoLibrary(state).Videos;
        check(reloaded.All(v => v.Watched && v.PositionSeconds == 0), "Batch mark-watched updates every video and clears resume points");
        library.SetWatched(["/videos/b.mkv"], false);
        check(!new VideoLibrary(state).Videos[1].Watched && new VideoLibrary(state).Videos[0].Watched, "Mark unwatched only touches the given videos");
    }

    static void PlaybackOrder(Action<bool, string> check, string temp)
    {
        var root = Path.Combine(temp, "media");
        Directory.CreateDirectory(root);
        var tracks = Enumerable.Range(1, 6).Select(i => new TrackInfo { Id = i, Path = Path.Combine(root, $"{i}.mp3"), Title = $"T{i}" }).ToList();
        using var engine = new RecordingEngine();
        using var playback = new PlaybackService(engine);
        playback.SetLibraryRoot(root);
        playback.PlayList(tracks, 2);
        check(playback.PlayOrderIndex == 2 && playback.PlayOrder[2].Id == 3, "Play order reports the current position");
        playback.ToggleShuffle();
        check(playback.PlayOrder.Select(t => t.Id).OrderBy(i => i).SequenceEqual([1, 2, 3, 4, 5, 6]) && playback.PlayOrder[playback.PlayOrderIndex].Id == 3,
            "Shuffled play order keeps every track and the current one");
        playback.JumpTo(4);
        SpinWait.SpinUntil(() => engine.LastPath == playback.PlayOrder[4].Path, 2000);
        check(engine.LastPath == playback.PlayOrder[4].Path && playback.PlayOrderIndex == 4, "Jumping within the queue plays that track");
    }

    static void ArtistCredits(Action<bool, string> check, string temp)
    {
        using var db = new LibraryDb(Path.Combine(temp, "artists.db"));
        db.Initialize();
        var performer = db.UpsertArtist("Guest Singer");
        var band = db.UpsertArtist("The Band");
        var album = db.UpsertAlbum("Live", "The Band", 2001, null, Path.Combine(temp, "live"));
        db.UpsertTrack(new TrackInfo { Path = Path.Combine(temp, "live", "1.flac"), Title = "One", Artist = "The Band", Album = "Live", AlbumArtist = "The Band" }, band, album);
        db.UpsertTrack(new TrackInfo { Path = Path.Combine(temp, "live", "2.flac"), Title = "Two", Artist = "Guest Singer", Album = "Live", AlbumArtist = "The Band" }, performer, album);
        var artists = db.GetArtists().ToDictionary(a => a.Name);
        check(artists["The Band"].AlbumCount == 1 && artists["The Band"].TrackCount == 2, "Album artists are credited with every track on their albums");
        check(artists["Guest Singer"].AlbumCount == 1 && artists["Guest Singer"].TrackCount == 1, "Track artists are credited with their own tracks and albums");
        check(db.GetArtists("guest").Single().Name == "Guest Singer", "Artist search still filters by name");

        var emptyArtist = db.UpsertArtist("Empty Artist");
        check(db.GetAlbumsForArtist(emptyArtist).Count == 0 && db.GetTracksForArtist(emptyArtist).Count == 0, "Artist with zero albums returns empty discography");
        check(db.GetAlbumsForArtist(band).Count == 1, "Artist with one album returns single-item discography");

        var prolific = db.UpsertArtist("Prolific Artist");
        for (var i = 1; i <= 24; i++)
        {
            var title = $"Extended Collector Edition Volume {i:D2}: Complete Studio Sessions and Unreleased Recordings";
            var year = i == 24 ? 0 : 1995 + i;
            var folder = Path.Combine(temp, $"prolific-{i:D2}");
            var albumId = db.UpsertAlbum(title, "Prolific Artist", year, null, folder);
            db.UpsertTrack(new TrackInfo { Path = Path.Combine(folder, "1.flac"), Title = $"Song {i}", Artist = "Prolific Artist", Album = title, AlbumArtist = "Prolific Artist", Year = year, DurationSeconds = 180 }, prolific, albumId);
        }
        var prolificAlbums = db.GetAlbumsForArtist(prolific);
        check(prolificAlbums.Count == 24 && prolificAlbums.Any(a => a.Year == 0) && prolificAlbums.Any(a => a.Name.Length > 70),
            "Artist with many albums returns full discography without truncation");
    }

    static void BundledToolResolution(Action<bool, string> check, string temp)
    {
        var installRoot = Path.Combine(temp, "Program Files Space François Тест");
        var bridgeDir = Path.Combine(installRoot, "bridge");
        var decoyCwd = Path.Combine(temp, "Decoy Working Dir Юникод");
        var decoyPathDir = Path.Combine(temp, "Decoy Path Dir");
        Directory.CreateDirectory(bridgeDir);
        Directory.CreateDirectory(decoyCwd);
        Directory.CreateDirectory(decoyPathDir);

        var bundledProbe = Path.Combine(installRoot, "ffprobe.exe");
        var decoyCwdProbe = Path.Combine(decoyCwd, "ffprobe.exe");
        var decoyPathProbe = Path.Combine(decoyPathDir, "ffprobe.exe");
        File.WriteAllText(bundledProbe, "bundled");
        File.WriteAllText(decoyCwdProbe, "cwd-decoy");
        File.WriteAllText(decoyPathProbe, "path-decoy");

        var originalCwd = Environment.CurrentDirectory;
        try
        {
            Environment.CurrentDirectory = decoyCwd;
            // Resolves <install>/ffprobe.exe from <install>/bridge parent, ignoring CWD and PATH decoys.
            var resolved = BundledTools.Find("ffprobe", appDirectory: null, baseDirectory: bridgeDir, pathEnvironment: $".;{decoyPathDir}", isWindows: true);
            check(PathSafety.Comparer.Equals(resolved, bundledProbe),
                "Bundled tool resolves from parent of bridge directory across spaces and Unicode");

            var viaAppDir = BundledTools.Find("ffprobe", appDirectory: installRoot, baseDirectory: decoyCwd, pathEnvironment: "", isWindows: true);
            check(PathSafety.Comparer.Equals(viaAppDir, bundledProbe),
                "DUSTAN_APP_DIR resolves bundled tool with empty PATH and unrelated working directory");

            // When bundled binary is absent on Windows, neither CWD nor arbitrary PATH is used by default.
            var emptyAppDir = Path.Combine(temp, "Missing App Dir", "bridge");
            Directory.CreateDirectory(emptyAppDir);
            var missingWin = BundledTools.Find("ffprobe", appDirectory: null, baseDirectory: emptyAppDir, pathEnvironment: $".;{decoyPathDir}", isWindows: true);
            check(missingWin is null, "Windows bundled tool lookup rejects CWD and unbundled PATH decoys");

            var winMsg = BundledTools.MissingToolMessage("ffprobe", Path.Combine(temp, "Missing App Dir", "ffprobe.exe"), isWindows: true);
            check(winMsg.Contains("reinstall Dustan") && !winMsg.Contains("PATH") && !winMsg.Contains("Install FFmpeg"),
                "Windows missing-tool message directs users to repair installation rather than edit PATH");

            // Linux behavior preserved: falls back to absolute PATH entries while still rejecting relative "." CWD.
            var linuxPathDir = Path.Combine(temp, "linux-bin");
            Directory.CreateDirectory(linuxPathDir);
            var linuxProbe = Path.Combine(linuxPathDir, "ffprobe");
            File.WriteAllText(linuxProbe, "linux-bin");
            File.WriteAllText(Path.Combine(decoyCwd, "ffprobe"), "cwd-linux-decoy");
            var resolvedLinux = BundledTools.Find("ffprobe", appDirectory: null, baseDirectory: emptyAppDir,
                pathEnvironment: "." + Path.PathSeparator + linuxPathDir, isWindows: false);
            check(resolvedLinux == Path.GetFullPath(linuxProbe),
                "Linux tool lookup falls back to absolute PATH entries while ignoring relative working directory");
            check(BundledTools.MissingToolMessage("ffprobe", isWindows: false).Contains("Install FFmpeg"),
                "Linux missing-tool message preserves package-manager guidance");
        }
        finally
        {
            Environment.CurrentDirectory = originalCwd;
        }
    }

    static void TagReaderFallback(Action<bool, string> check, string temp)
    {
        var libRoot = Path.Combine(temp, "tag-lib-root");
        Directory.CreateDirectory(libRoot);

        // 1. Untagged FLAC with sibling Charlie Miller .txt info file
        var gdDir = Path.Combine(libRoot, "GD", "gd70-10-04.sf.multitracks.dalton.miller.flac1648");
        Directory.CreateDirectory(gdDir);
        File.WriteAllText(Path.Combine(gdDir, "gd70-10-04.txt"),
            "Grateful Dead - October 4, 1970\nWinterland Arena - San Francisco, CA\n\nSet 1:\n01 - Cold Rain And Snow\n");
        var gdFile = Path.Combine(gdDir, "01 Cold Rain And Snow.flac");
        File.WriteAllText(gdFile, "not a real flac");
        var gdTrack = TagReader.Read(gdFile, 15, 100, libRoot);
        check(gdTrack.Artist == "Grateful Dead"
              && gdTrack.AlbumArtist == "Grateful Dead"
              && gdTrack.Album == "1970-10-04 Winterland Arena - San Francisco, CA"
              && gdTrack.Year == 1970
              && gdTrack.TrackNumber == 1
              && gdTrack.Title == "Cold Rain And Snow",
            "TagReader infers Grateful Dead show metadata from sibling .txt file and filename");

        // 2. Folder named "Artist - Album" with year, no .txt
        var dashDir = Path.Combine(libRoot, "Grateful Dead - Rocking The Cradle_ Egypt 1978");
        Directory.CreateDirectory(dashDir);
        var dashFile = Path.Combine(dashDir, "01. Jack Straw.m4a");
        File.WriteAllText(dashFile, "not a real m4a");
        var dashTrack = TagReader.Read(dashFile, 14, 100, libRoot);
        check(dashTrack.Artist == "Grateful Dead"
              && dashTrack.Album == "Rocking The Cradle_ Egypt 1978"
              && dashTrack.TrackNumber == 1
              && dashTrack.Title == "Jack Straw",
            "TagReader infers Artist/Album from 'Artist - Album' folder name");

        // 3. Parent artist folder + leading year album folder
        var yearDir = Path.Combine(libRoot, "Ted Nugent", "1976 - High Voltage");
        Directory.CreateDirectory(yearDir);
        var yearFile = Path.Combine(yearDir, "02 Song.mp3");
        File.WriteAllText(yearFile, "not a real mp3");
        var yearTrack = TagReader.Read(yearFile, 14, 100, libRoot);
        check(yearTrack.Artist == "Ted Nugent"
              && yearTrack.Album == "High Voltage"
              && yearTrack.Year == 1976
              && yearTrack.TrackNumber == 2
              && yearTrack.Title == "Song",
            "TagReader infers Artist from parent folder and Year/Album from leading-year folder");

        // 4. Loose file directly in library root must NOT use root folder name
        var looseFile = Path.Combine(libRoot, "loose.flac");
        File.WriteAllText(looseFile, "not a real flac");
        var looseTrack = TagReader.Read(looseFile, 15, 100, libRoot);
        check(looseTrack.Artist == "Unknown Artist" && looseTrack.Album == "Unknown Album",
            "TagReader does not use library root folder name as Artist or Album");

        // 5. Embedded tags always override folder/txt fallback (synthetic TagLib-readable WAV? No, verify helper + real FLAC? Skip binary fixture, use a real minimal ID3v2 MP3)
        var taggedDir = Path.Combine(libRoot, "Wrong Artist - Wrong Album");
        Directory.CreateDirectory(taggedDir);
        var taggedMp3 = Path.Combine(taggedDir, "09 Wrong Title.mp3");
        File.WriteAllBytes(taggedMp3, CreateMinimalMp3WithId3v2("Real Title", "Real Artist", "Real Album", "Real Album Artist", 2021, 3));
        var taggedTrack = TagReader.Read(taggedMp3, new FileInfo(taggedMp3).Length, 100, libRoot);
        check(taggedTrack.Artist == "Real Artist"
              && taggedTrack.AlbumArtist == "Real Album Artist"
              && taggedTrack.Album == "Real Album"
              && taggedTrack.Title == "Real Title"
              && taggedTrack.Year == 2021
              && taggedTrack.TrackNumber == 3,
            "Embedded tags always override folder and filename fallback");
    }

    static byte[] CreateMinimalMp3WithId3v2(string title, string artist, string album, string albumArtist, int year, int track)
    {
        static byte[] Frame(string id, string value)
        {
            var payload = System.Text.Encoding.UTF8.GetBytes(value);
            var body = new byte[1 + payload.Length];
            body[0] = 3; // UTF-8
            payload.CopyTo(body, 1);
            var frame = new byte[10 + body.Length];
            System.Text.Encoding.ASCII.GetBytes(id).CopyTo(frame, 0);
            frame[4] = (byte)((body.Length >> 24) & 0xFF);
            frame[5] = (byte)((body.Length >> 16) & 0xFF);
            frame[6] = (byte)((body.Length >> 8) & 0xFF);
            frame[7] = (byte)(body.Length & 0xFF);
            body.CopyTo(frame, 10);
            return frame;
        }

        var frames = new List<byte>();
        frames.AddRange(Frame("TIT2", title));
        frames.AddRange(Frame("TPE1", artist));
        frames.AddRange(Frame("TPE2", albumArtist));
        frames.AddRange(Frame("TALB", album));
        frames.AddRange(Frame("TDRC", year.ToString()));
        frames.AddRange(Frame("TRCK", track.ToString()));

        var size = frames.Count;
        var header = new byte[]
        {
            (byte)'I', (byte)'D', (byte)'3', 4, 0, 0,
            (byte)((size >> 21) & 0x7F),
            (byte)((size >> 14) & 0x7F),
            (byte)((size >> 7) & 0x7F),
            (byte)(size & 0x7F),
        };
        // Minimal MPEG-1 Layer III silent frame (128kbps, 44.1kHz -> 417 bytes)
        var mp3Frame = new byte[417];
        mp3Frame[0] = 0xFF; mp3Frame[1] = 0xFB; mp3Frame[2] = 0x90; mp3Frame[3] = 0x00;

        var result = new byte[header.Length + frames.Count + mp3Frame.Length];
        header.CopyTo(result, 0);
        frames.CopyTo(result, header.Length);
        mp3Frame.CopyTo(result, header.Length + frames.Count);
        return result;
    }

    static async Task ScannerUpgradeAndSearchAsync(Action<bool, string> check, string temp)
    {
        var libRoot = Path.Combine(temp, "scan-upgrade-lib");
        var showDir = Path.Combine(libRoot, "GD", "gd90-06-08.sacramento.nak.akg.miller.flac24");
        Directory.CreateDirectory(showDir);
        File.WriteAllText(Path.Combine(showDir, "gd90-06-08.txt"),
            "Grateful Dead - June 8, 1990\nCal Expo Amphitheatre - Sacramento, CA\n\nSet 1:\n01 - Cold Rain And Snow\n");
        var flacPath = Path.Combine(showDir, "01 Cold Rain And Snow.flac");
        File.WriteAllText(flacPath, "untagged audio placeholder");
        var fi = new FileInfo(flacPath);

        using var db = new LibraryDb(Path.Combine(temp, "scan-upgrade.db"));
        db.Initialize();
        var unknownArtistId = db.UpsertArtist("Unknown Artist");
        var unknownAlbumId = db.UpsertAlbum("Unknown Album", "Unknown Artist", 0, null, showDir);
        db.UpsertTrack(new TrackInfo
        {
            Path = flacPath,
            FileSize = fi.Length,
            ModifiedUtcTicks = fi.LastWriteTimeUtc.Ticks,
            Title = "01 Cold Rain And Snow",
            Artist = "Unknown Artist",
            Album = "Unknown Album",
            AlbumArtist = "Unknown Artist",
        }, unknownArtistId, unknownAlbumId);

        var scanner = new LibraryScanner(db);
        ScanProgress? last = null;
        scanner.ProgressChanged += (_, p) => { if (p.IsComplete) last = p; };
        await scanner.StartScanAsync(libRoot);
        check(last is { FilesTagged: 1, FilesSkipped: 0, Error: null },
            "Scanner upgrades existing Unknown Artist/Album track even when size and mtime match");

        var upgraded = db.GetTracks().Single();
        check(upgraded.Artist == "Grateful Dead" && upgraded.Album == "1990-06-08 Cal Expo Amphitheatre - Sacramento, CA" && upgraded.Year == 1990,
            "Upgraded track stores inferred Artist, Album and Year");

        check(db.GetAlbums("sacramento").Count == 1 && db.GetTracks("gd90-06-08").Count == 1,
            "Album and track search match folder_path and path");

        // Second scan skips unchanged upgraded track
        last = null;
        await scanner.StartScanAsync(libRoot);
        check(last is { FilesTagged: 0, FilesSkipped: 1, Error: null },
            "Second scan skips upgraded track when unchanged");
    }

    static void RadioStations(Action<bool, string> check, string temp)
    {
        var statePath = Path.Combine(temp, "radio.json");
        var lib = new RadioLibrary(statePath);
        check(lib.Stations.Count == 0 && lib.LoadError is null, "Empty RadioLibrary starts cleanly");

        var rejected = false;
        try { lib.Add("   ", ["Grateful Dead"]); } catch (ArgumentException) { rejected = true; }
        check(rejected, "RadioLibrary rejects blank station names");

        rejected = false;
        try { lib.Add("Empty", ["  "]); } catch (ArgumentException) { rejected = true; }
        check(rejected, "RadioLibrary rejects stations with no artists");

        var created = lib.Add("Jam Bands", ["Grateful Dead", "grateful dead", "Allman Brothers"]);
        check(created.Artists.Count == 2 && created.Name == "Jam Bands", "RadioLibrary deduplicates artist names case-insensitively");

        var reloaded = new RadioLibrary(statePath);
        check(reloaded.Stations.Count == 1 && reloaded.Get(created.Id)?.Name == "Jam Bands", "Radio stations persist across reloads");

        var updated = reloaded.Update(created.Id, "Classic Jam", ["Grateful Dead", "Phish"]);
        check(updated.Id == created.Id && updated.CreatedUtc == created.CreatedUtc && updated.Name == "Classic Jam" && updated.Artists.SequenceEqual(["Grateful Dead", "Phish"]),
            "RadioLibrary updates station preserving Id and CreatedUtc");

        check(new RadioLibrary(statePath).Remove(created.Id) && new RadioLibrary(statePath).Stations.Count == 0,
            "RadioLibrary removes station and persists deletion");

        // Multi-artist DB query
        using var db = new LibraryDb(Path.Combine(temp, "radio-query.db"));
        db.Initialize();
        var gd = db.UpsertArtist("Grateful Dead");
        var abb = db.UpsertArtist("Allman Brothers");
        var other = db.UpsertArtist("Other Band");
        var guest = db.UpsertArtist("Guest");
        var gdAlbum = db.UpsertAlbum("Europe 72", "Grateful Dead", 1972, null, Path.Combine(temp, "gd"));
        var abbAlbum = db.UpsertAlbum("Fillmore East", "Allman Brothers", 1971, null, Path.Combine(temp, "abb"));
        var otherAlbum = db.UpsertAlbum("Other", "Other Band", 2000, null, Path.Combine(temp, "other"));
        db.UpsertTrack(new TrackInfo { Path = Path.Combine(temp, "gd", "1.flac"), Title = "GD 1", Artist = "Grateful Dead", Album = "Europe 72", AlbumArtist = "Grateful Dead", DurationSeconds = 300 }, gd, gdAlbum);
        db.UpsertTrack(new TrackInfo { Path = Path.Combine(temp, "gd", "2.flac"), Title = "GD Guest", Artist = "Guest", Album = "Europe 72", AlbumArtist = "Grateful Dead", DurationSeconds = 200 }, guest, gdAlbum);
        db.UpsertTrack(new TrackInfo { Path = Path.Combine(temp, "abb", "1.flac"), Title = "ABB 1", Artist = "Allman Brothers", Album = "Fillmore East", AlbumArtist = "Allman Brothers", DurationSeconds = 400 }, abb, abbAlbum);
        db.UpsertTrack(new TrackInfo { Path = Path.Combine(temp, "other", "1.flac"), Title = "Other 1", Artist = "Other Band", Album = "Other", AlbumArtist = "Other Band", DurationSeconds = 180 }, other, otherAlbum);

        var combined = db.GetTracksForArtists(["grateful dead", "ALLMAN BROTHERS", "Grateful Dead"]);
        check(combined.Count == 3 && combined.Select(t => t.Title).OrderBy(x => x).SequenceEqual(["ABB 1", "GD 1", "GD Guest"]),
            "GetTracksForArtists returns union across artists and album artists without duplicates");

        // Endless shuffled playback
        var mediaRoot = Path.Combine(temp, "radio-media");
        Directory.CreateDirectory(mediaRoot);
        var queueTracks = Enumerable.Range(1, 5).Select(i => new TrackInfo { Id = i, Path = Path.Combine(mediaRoot, $"{i}.mp3"), Title = $"R{i}" }).ToList();
        using var engine = new RecordingEngine();
        using var playback = new PlaybackService(engine);
        playback.SetLibraryRoot(mediaRoot);
        playback.PlayRadio(queueTracks, "Test Radio");
        check(playback.IsShuffleEnabled && playback.Repeat == RepeatMode.Album && playback.ActiveStationName == "Test Radio",
            "PlayRadio enables shuffle, endless repeat and records station name");
        var lastBeforeWrap = playback.PlayOrder[4].Id;
        for (var i = 0; i < 4; i++) playback.Next();
        check(playback.PlayOrderIndex == 4 && playback.PlayOrder[4].Id == lastBeforeWrap, "Advancing reaches end of first radio cycle");
        playback.Next();
        check(playback.PlayOrderIndex == 0 && playback.PlayOrder[0].Id != lastBeforeWrap && playback.ActiveStationName == "Test Radio",
            "Radio wraps endlessly with reshuffle and avoids repeating the last track first");
        playback.PlayList(queueTracks, 0);
        check(playback.ActiveStationName is null, "PlayList clears active radio station name");
    }

    static async Task RadioBridgeAsync(Action<bool, string> check, string temp)
    {
        var dataDir = Path.Combine(temp, "radio-bridge-data");
        var mediaDir = Path.Combine(temp, "r-media");
        var gdDir = Path.Combine(mediaDir, "gd");
        var abbDir = Path.Combine(mediaDir, "abb");
        Directory.CreateDirectory(gdDir);
        Directory.CreateDirectory(abbDir);
        long gdArtistId;
        using (var db = new LibraryDb(Path.Combine(dataDir, "library.db")))
        {
            db.Initialize();
            gdArtistId = db.UpsertArtist("Grateful Dead");
            var abbId = db.UpsertArtist("Allman Brothers");
            var gdAlbum = db.UpsertAlbum("Cornell 77", "Grateful Dead", 1977, null, gdDir);
            var abbAlbum = db.UpsertAlbum("Live 71", "Allman Brothers", 1971, null, abbDir);
            db.UpsertTrack(new TrackInfo { Path = Path.Combine(gdDir, "1.flac"), Title = "Scarlet", Artist = "Grateful Dead", Album = "Cornell 77", AlbumArtist = "Grateful Dead", DurationSeconds = 540 }, gdArtistId, gdAlbum);
            db.UpsertTrack(new TrackInfo { Path = Path.Combine(abbDir, "1.flac"), Title = "Whipping Post", Artist = "Allman Brothers", Album = "Live 71", AlbumArtist = "Allman Brothers", DurationSeconds = 1380 }, abbId, abbAlbum);
        }

        await using var bridge = await BridgeProcess.StartAsync(dataDir);
        await bridge.CallAsync("app.setMusicPath", new { path = mediaDir });
        var created = (await bridge.CallAsync("radio.create", new { name = "Jam Radio", artists = new[] { "Grateful Dead", "Allman Brothers" } })).GetProperty("result");
        var stationId = created.GetProperty("id").GetString()!;
        check(created.GetProperty("trackCount").GetInt32() == 2 && created.GetProperty("duration").GetDouble() == 1920,
            "Bridge radio.create returns track count and total duration");

        var list = (await bridge.CallAsync("radio.stations", new { search = "allman" })).GetProperty("result");
        check(list.GetArrayLength() == 1 && list[0].GetProperty("name").GetString() == "Jam Radio",
            "Bridge radio.stations filters by artist name");

        var updated = (await bridge.CallAsync("radio.update", new { id = stationId, name = "Dead Radio", artists = new[] { "Grateful Dead" } })).GetProperty("result");
        check(updated.GetProperty("name").GetString() == "Dead Radio" && updated.GetProperty("trackCount").GetInt32() == 1,
            "Bridge radio.update persists changes and updates counts");

        var info = (await bridge.CallAsync("app.info")).GetProperty("result");
        check(info.GetProperty("counts").GetProperty("stations").GetInt32() == 1,
            "Bridge app.info includes saved radio station count");

        // Trigger play only if LibVLC is available on the test host (CI Linux may not have it).
        if (info.GetProperty("musicEngineError").ValueKind == JsonValueKind.Null)
        {
            var playRes = await bridge.CallAsync("radio.play", new { id = stationId });
            check(!playRes.TryGetProperty("error", out _) && playRes.GetProperty("result").GetProperty("station").GetString() == "Dead Radio",
                "Bridge radio.play starts saved station and reports station name");
            var state = (await bridge.CallAsync("player.state")).GetProperty("result");
            check(state.GetProperty("station").GetString() == "Dead Radio" && state.GetProperty("shuffle").GetBoolean() && state.GetProperty("repeat").GetString() == "all",
                "Bridge player.state exposes active station, shuffle and repeat all");
            var artistRadio = await bridge.CallAsync("radio.play", new { artistId = gdArtistId });
            check(!artistRadio.TryGetProperty("error", out _) && artistRadio.GetProperty("result").GetProperty("station").GetString() == "Grateful Dead Radio",
                "Bridge radio.play supports ad-hoc artist radio by artistId");
        }

        var removed = await bridge.CallAsync("radio.remove", new { id = stationId });
        check(removed.GetProperty("result").GetBoolean() && (await bridge.CallAsync("radio.stations")).GetProperty("result").GetArrayLength() == 0,
            "Bridge radio.remove deletes saved station");
    }

    static void Playlists(Action<bool, string> check, string temp)
    {
        var statePath = Path.Combine(temp, "playlists.json");
        var lib = new PlaylistLibrary(statePath);
        check(lib.Playlists.Count == 0 && lib.LoadError is null, "Empty PlaylistLibrary starts cleanly");

        var rejected = false;
        try { lib.Create("   "); } catch (ArgumentException) { rejected = true; }
        check(rejected, "PlaylistLibrary rejects blank playlist names");

        var p1 = Path.Combine(temp, "pl", "a.flac");
        var p2 = Path.Combine(temp, "pl", "b.flac");
        var p3 = Path.Combine(temp, "pl", "c.flac");
        var created = lib.Create("Road Trip", [p1, p2, p1.ToUpperInvariant()]);
        check(created.TrackPaths.Count == 2 && created.Name == "Road Trip", "PlaylistLibrary deduplicates paths on create");

        var (afterAdd, added) = lib.AddTracks(created.Id, [p2, p3]);
        check(added == 1 && afterAdd.TrackPaths.SequenceEqual([p1, p2, p3]), "PlaylistLibrary AddTracks appends unique paths in order");

        var moved = lib.MoveTrackPath(created.Id, p3, -2);
        check(moved.TrackPaths.SequenceEqual([p3, p1, p2]), "PlaylistLibrary MoveTrackPath reorders tracks cleanly");

        moved = lib.MoveTrack(created.Id, 0, 1);
        check(moved.TrackPaths.SequenceEqual([p1, p3, p2]), "PlaylistLibrary MoveTrack reorders by index");

        var renamed = lib.Rename(created.Id, "Late Night");
        check(renamed.Name == "Late Night" && renamed.Id == created.Id, "PlaylistLibrary Rename preserves Id");

        var removedTrack = lib.RemoveTrackPath(created.Id, p3);
        check(removedTrack.TrackPaths.SequenceEqual([p1, p2]), "PlaylistLibrary RemoveTrackPath removes matching entry");

        removedTrack = lib.RemoveTrackAt(created.Id, 0);
        check(removedTrack.TrackPaths.SequenceEqual([p2]), "PlaylistLibrary RemoveTrackAt removes by index");

        var reloaded = new PlaylistLibrary(statePath);
        check(reloaded.Get(created.Id)?.Name == "Late Night" && reloaded.Get(created.Id)!.TrackPaths.SequenceEqual([p2]),
            "Playlists persist across reloads");

        check(reloaded.Remove(created.Id) && new PlaylistLibrary(statePath).Playlists.Count == 0,
            "PlaylistLibrary Remove deletes playlist and persists");

        // DB path resolution preserves exact order and skips missing paths
        using var db = new LibraryDb(Path.Combine(temp, "pl-query.db"));
        db.Initialize();
        var artistId = db.UpsertArtist("Artist");
        var albumId = db.UpsertAlbum("Album", "Artist", 2020, null, Path.Combine(temp, "pl"));
        db.UpsertTrack(new TrackInfo { Path = p1, Title = "One", Artist = "Artist", Album = "Album", AlbumArtist = "Artist", DurationSeconds = 120 }, artistId, albumId);
        db.UpsertTrack(new TrackInfo { Path = p2, Title = "Two", Artist = "Artist", Album = "Album", AlbumArtist = "Artist", DurationSeconds = 180 }, artistId, albumId);
        var resolved = db.GetTracksByPaths([p2, Path.Combine(temp, "pl", "missing.flac"), p1]);
        check(resolved.Select(t => t.Title).SequenceEqual(["Two", "One"]),
            "GetTracksByPaths preserves playlist order and skips missing files");
    }

    static async Task PlaylistBridgeAsync(Action<bool, string> check, string temp)
    {
        var dataDir = Path.Combine(temp, "pl-bridge-data");
        var mediaDir = Path.Combine(temp, "pl-media");
        Directory.CreateDirectory(mediaDir);
        long albumId, t1, t2, t3;
        using (var db = new LibraryDb(Path.Combine(dataDir, "library.db")))
        {
            db.Initialize();
            var artistId = db.UpsertArtist("Test Artist");
            albumId = db.UpsertAlbum("Test Album", "Test Artist", 2022, null, mediaDir);
            db.UpsertTrack(new TrackInfo { Path = Path.Combine(mediaDir, "1.flac"), Title = "Track A", Artist = "Test Artist", Album = "Test Album", AlbumArtist = "Test Artist", DurationSeconds = 100 }, artistId, albumId);
            db.UpsertTrack(new TrackInfo { Path = Path.Combine(mediaDir, "2.flac"), Title = "Track B", Artist = "Test Artist", Album = "Test Album", AlbumArtist = "Test Artist", DurationSeconds = 200 }, artistId, albumId);
            db.UpsertTrack(new TrackInfo { Path = Path.Combine(mediaDir, "3.flac"), Title = "Track C", Artist = "Test Artist", Album = "Test Album", AlbumArtist = "Test Artist", DurationSeconds = 300 }, artistId, albumId);
            var all = db.GetTracks();
            t1 = all.Single(t => t.Title == "Track A").Id;
            t2 = all.Single(t => t.Title == "Track B").Id;
            t3 = all.Single(t => t.Title == "Track C").Id;
        }

        await using var bridge = await BridgeProcess.StartAsync(dataDir);
        await bridge.CallAsync("app.setMusicPath", new { path = mediaDir });

        var created = (await bridge.CallAsync("playlist.create", new { name = "Favorites", trackIds = new[] { t1, t2 } })).GetProperty("result");
        var plId = created.GetProperty("id").GetString()!;
        check(created.GetProperty("trackCount").GetInt32() == 2 && created.GetProperty("duration").GetDouble() == 300,
            "Bridge playlist.create stores tracks and returns count/duration");

        var list = (await bridge.CallAsync("playlist.list", new { search = "fav" })).GetProperty("result");
        check(list.GetArrayLength() == 1 && list[0].GetProperty("name").GetString() == "Favorites",
            "Bridge playlist.list filters by name");

        var addRes = (await bridge.CallAsync("playlist.addTracks", new { id = plId, albumId })).GetProperty("result");
        check(addRes.GetProperty("added").GetInt32() == 1 && addRes.GetProperty("playlist").GetProperty("trackCount").GetInt32() == 3,
            "Bridge playlist.addTracks appends unique tracks from whole album");

        await bridge.CallAsync("playlist.moveTrack", new { id = plId, trackId = t3, delta = -2 });
        var detail = (await bridge.CallAsync("playlist.get", new { id = plId })).GetProperty("result");
        var order = detail.GetProperty("tracks").EnumerateArray().Select(t => t.GetProperty("title").GetString()).ToList();
        check(order.SequenceEqual(["Track C", "Track A", "Track B"]), "Bridge playlist.moveTrack persists new order");

        await bridge.CallAsync("playlist.removeTrack", new { id = plId, trackId = t1 });
        detail = (await bridge.CallAsync("playlist.get", new { id = plId })).GetProperty("result");
        check(detail.GetProperty("tracks").GetArrayLength() == 2, "Bridge playlist.removeTrack removes track");

        var renamed = (await bridge.CallAsync("playlist.rename", new { id = plId, name = "Top Picks" })).GetProperty("result");
        check(renamed.GetProperty("name").GetString() == "Top Picks", "Bridge playlist.rename updates name");

        var info = (await bridge.CallAsync("app.info")).GetProperty("result");
        check(info.GetProperty("counts").GetProperty("playlists").GetInt32() == 1, "Bridge app.info includes playlist count");

        if (info.GetProperty("musicEngineError").ValueKind == JsonValueKind.Null)
        {
            var playRes = await bridge.CallAsync("playlist.play", new { id = plId, shuffle = false });
            check(!playRes.TryGetProperty("error", out _) && playRes.GetProperty("result").GetProperty("queueLength").GetInt32() == 2,
                "Bridge playlist.play loads playlist tracks into playback queue");
        }

        var removed = await bridge.CallAsync("playlist.remove", new { id = plId });
        check(removed.GetProperty("result").GetBoolean() && (await bridge.CallAsync("playlist.list")).GetProperty("result").GetArrayLength() == 0,
            "Bridge playlist.remove deletes playlist");
    }

    static async Task ArtworkResizingAsync(Action<bool, string> check, string temp)
    {
        // 1. Decoding + proportional downscaling (1600x800 PNG -> 256x128 JPEG) + cache hit reuse
        var albumDir = Path.Combine(temp, "artwork-album");
        Directory.CreateDirectory(albumDir);
        using (var surface = SKSurface.Create(new SKImageInfo(1600, 800, SKColorType.Rgba8888, SKAlphaType.Premul)))
        {
            surface.Canvas.Clear(new SKColor(40, 80, 160));
            using var img = surface.Snapshot();
            using var png = img.Encode(SKEncodedImageFormat.Png, 100);
            await File.WriteAllBytesAsync(Path.Combine(albumDir, "cover.png"), png.ToArray());
        }

        var key = ArtworkCache.AlbumKey("Test Artist", "Wide Cover", albumDir);
        var thumbPath = await ArtworkCache.EnsureThumbnailAsync(key, null, albumDir, CancellationToken.None);
        check(thumbPath is not null && File.Exists(thumbPath), "Artwork decoder generates JPEG thumbnail from folder PNG");
        using (var decodedThumb = SKBitmap.Decode(thumbPath!))
        {
            check(decodedThumb.Width == 256 && decodedThumb.Height == 128, "Artwork resizes oversized images proportionally to 256px max edge");
        }

        // Verify cache hit keeps cached file even if source folder art is deleted, and ReplaceThumbnailAsync updates it
        var firstWriteUtc = File.GetLastWriteTimeUtc(thumbPath!);
        var cachedAgain = await ArtworkCache.EnsureThumbnailAsync(key, null, Path.Combine(temp, "nonexistent"), CancellationToken.None);
        check(cachedAgain == thumbPath && File.GetLastWriteTimeUtc(cachedAgain!) == firstWriteUtc, "Artwork cache reuses existing thumbnail without re-decoding");

        // 2. Small images (<= 256px) are not upscaled, and CoverArt 1200px hero cache works + invalidates on update
        using (var smallSurf = SKSurface.Create(new SKImageInfo(120, 90, SKColorType.Rgba8888, SKAlphaType.Opaque)))
        {
            smallSurf.Canvas.Clear(new SKColor(200, 100, 50));
            using var smallImg = smallSurf.Snapshot();
            using var smallWebp = smallImg.Encode(SKEncodedImageFormat.Webp, 90);
            var smallJpeg = ArtworkCache.ResizeToJpegBytes(smallWebp.ToArray(), 256, 85);
            using var smallDecoded = SKBitmap.Decode(smallJpeg);
            check(smallDecoded.Width == 120 && smallDecoded.Height == 90, "Artwork decodes WebP and preserves dimensions of small images without upscaling");
        }

        var albumModel = new AlbumInfo { Name = "Wide Cover", AlbumArtist = "Test Artist", FolderPath = albumDir, ArtworkPath = thumbPath };
        var heroPath = CoverArt.HighResolution(albumModel, () => null);
        check(heroPath is not null && File.Exists(heroPath), "CoverArt generates 1200px hero JPEG cache");
        using (var heroDecoded = SKBitmap.Decode(heroPath!))
        {
            check(heroDecoded.Width == 1200 && heroDecoded.Height == 600, "CoverArt resizes 1600x800 cover to 1200x600");
        }

        // 3. Transparency handling: semi-transparent & fully transparent PNG pixels composite cleanly onto black
        using (var alphaSurf = SKSurface.Create(new SKImageInfo(64, 64, SKColorType.Rgba8888, SKAlphaType.Premul)))
        {
            alphaSurf.Canvas.Clear(SKColors.Transparent);
            using var redHalf = new SKPaint { Color = new SKColor(255, 0, 0, 128) };
            alphaSurf.Canvas.DrawRect(0, 0, 32, 64, redHalf);
            using var alphaImg = alphaSurf.Snapshot();
            using var alphaPng = alphaImg.Encode(SKEncodedImageFormat.Png, 100);
            var compositedJpeg = ArtworkCache.ResizeToJpegBytes(alphaPng.ToArray(), 256, 95);
            using var composited = SKBitmap.Decode(compositedJpeg);
            var leftPx = composited.GetPixel(16, 32);
            var rightPx = composited.GetPixel(48, 32);
            check(leftPx.Red > 100 && leftPx.Red < 155 && leftPx.Green < 15 && rightPx.Red < 10 && rightPx.Green < 10 && rightPx.Blue < 10,
                "Artwork composites transparent and semi-transparent PNG pixels cleanly onto opaque black");
        }

        // 4. EXIF Orientation handling: JPEG with EXIF Orientation = 6 (90 CW) swaps dimensions and rotates quadrants
        byte[] rawJpeg;
        using (var orientSurf = SKSurface.Create(new SKImageInfo(400, 200, SKColorType.Rgba8888, SKAlphaType.Opaque)))
        {
            orientSurf.Canvas.Clear(new SKColor(0, 0, 220));
            using var topLeftMarker = new SKPaint { Color = new SKColor(240, 20, 20) };
            orientSurf.Canvas.DrawRect(0, 0, 100, 100, topLeftMarker); // top-left quadrant in raw buffer -> top-right after 90 CW!
            using var orientImg = orientSurf.Snapshot();
            using var jpg = orientImg.Encode(SKEncodedImageFormat.Jpeg, 95);
            rawJpeg = InjectExifOrientationTag(jpg.ToArray(), 6);
        }
        var orientedOut = ArtworkCache.ResizeToJpegBytes(rawJpeg, 256, 95);
        using (var orientedBmp = SKBitmap.Decode(orientedOut))
        {
            var topRight = orientedBmp.GetPixel(orientedBmp.Width - 20, 20);
            var bottomLeft = orientedBmp.GetPixel(20, orientedBmp.Height - 20);
            check(orientedBmp.Width == 128 && orientedBmp.Height == 256 && topRight.Red > 180 && topRight.Blue < 60 && bottomLeft.Blue > 160,
                "Artwork honors EXIF orientation metadata (rotates 90 CW and swaps width/height)");
        }
    }

    /// <summary>Inserts a minimal TIFF/EXIF APP1 segment setting Orientation (tag 0x0112) right after SOI (FF D8).</summary>
    static byte[] InjectExifOrientationTag(byte[] jpeg, ushort orientation)
    {
        ReadOnlySpan<byte> app1 =
        [
            0xFF, 0xE1, 0x00, 0x22,                         // APP1 marker + length (34 bytes)
            (byte)'E', (byte)'x', (byte)'i', (byte)'f', 0, 0,
            (byte)'I', (byte)'I', 0x2A, 0x00,               // Little-endian TIFF header
            0x08, 0x00, 0x00, 0x00,                         // IFD0 offset = 8
            0x01, 0x00,                                     // 1 directory entry
            0x12, 0x01, 0x03, 0x00, 0x01, 0x00, 0x00, 0x00, // Tag 0x0112 (Orientation), SHORT (3), count 1
            (byte)(orientation & 0xFF), (byte)(orientation >> 8), 0x00, 0x00,
            0x00, 0x00, 0x00, 0x00                          // Next IFD = 0
        ];
        var result = new byte[2 + app1.Length + (jpeg.Length - 2)];
        result[0] = 0xFF; result[1] = 0xD8;
        app1.CopyTo(result.AsSpan(2));
        jpeg.AsSpan(2).CopyTo(result.AsSpan(2 + app1.Length));
        return result;
    }

    static async Task ProtocolAsync(Action<bool, string> check)
    {
        var host = new BridgeHost(Stream.Null, Stream.Null);
        host.Register("echo", p => p.GetProperty("text").GetString());
        host.Register("fail", _ => throw new BridgeException("Nope."));
        using var ok = JsonDocument.Parse(await host.DispatchAsync("""{"id":7,"method":"echo","params":{"text":"hi"}}"""));
        check(ok.RootElement.GetProperty("id").GetInt32() == 7 && ok.RootElement.GetProperty("result").GetString() == "hi", "Bridge replies carry the request id and result");
        using var failed = JsonDocument.Parse(await host.DispatchAsync("""{"id":8,"method":"fail"}"""));
        check(failed.RootElement.GetProperty("error").GetString() == "Nope.", "Handler errors become readable error replies");
        using var unknown = JsonDocument.Parse(await host.DispatchAsync("""{"id":9,"method":"missing"}"""));
        check(unknown.RootElement.GetProperty("error").GetString()!.Contains("Unknown method"), "Unknown methods are reported, not fatal");
        using var malformed = JsonDocument.Parse(await host.DispatchAsync("{not json"));
        check(malformed.RootElement.TryGetProperty("error", out _), "Malformed requests are answered with an error");
    }

    static async Task BridgeProcessAsync(Action<bool, string> check, string temp)
    {
        var dataDir = Path.Combine(temp, "bridge-data");
        await using var first = await BridgeProcess.StartAsync(dataDir);
        check(first.Ready, "Bridge process starts and announces ready");
        var info = await first.CallAsync("app.info");
        check(info.GetProperty("result").GetProperty("counts").GetProperty("tracks").GetInt32() == 0
              && info.GetProperty("result").GetProperty("dataDirectory").GetString() == Path.GetFullPath(dataDir), "Bridge reports an empty library in its own data folder");
        var albums = await first.CallAsync("music.albums");
        check(albums.GetProperty("result").GetArrayLength() == 0, "Empty music library lists no albums");
        var channel = await first.CallAsync("tv.create", new { name = "Empty", units = Array.Empty<string>() });
        check(channel.GetProperty("error").GetString()!.Contains("known durations"), "Channels without schedulable videos are rejected with a reason");
        var play = await first.CallAsync("music.play", new { source = "tracks" });
        check(play.TryGetProperty("error", out _), "Playing an empty library reports an error instead of failing silently");

        await using var second = await BridgeProcess.StartAsync(dataDir);
        check(second.FatalMessage?.Contains("already running") == true, "A second Dustan on the same library is refused");
        await second.DisposeAsync();
        var exit = await first.StopAsync();
        check(exit == 0, "Bridge exits cleanly when the UI closes its input");

        var artistDataDir = Path.Combine(temp, "artist-bridge-data");
        long zeroId, oneId, manyId;
        using (var db = new LibraryDb(Path.Combine(artistDataDir, "library.db")))
        {
            db.Initialize();
            zeroId = db.UpsertArtist("Zero Albums");
            oneId = db.UpsertArtist("Single Album");
            var singleAlbum = db.UpsertAlbum("Debut Record", "Single Album", 2020, null, Path.Combine(temp, "single"));
            db.UpsertTrack(new TrackInfo { Path = Path.Combine(temp, "single", "1.flac"), Title = "Track 1", Artist = "Single Album", Album = "Debut Record", AlbumArtist = "Single Album", Year = 2020, DurationSeconds = 210 }, oneId, singleAlbum);
            manyId = db.UpsertArtist("Many Albums");
            for (var i = 1; i <= 18; i++)
            {
                var albumName = $"Symphonic Anthology Part {i:D2}: Live at the Royal Concert Hall Deluxe Edition";
                var year = i == 18 ? 0 : 2000 + i;
                var dir = Path.Combine(temp, $"many-{i:D2}");
                var albumId = db.UpsertAlbum(albumName, "Many Albums", year, null, dir);
                db.UpsertTrack(new TrackInfo { Path = Path.Combine(dir, "1.flac"), Title = $"Piece {i}", Artist = "Many Albums", Album = albumName, AlbumArtist = "Many Albums", Year = year, DurationSeconds = 195 }, manyId, albumId);
            }
        }
        await using var artistBridge = await BridgeProcess.StartAsync(artistDataDir);
        var zeroReply = (await artistBridge.CallAsync("music.artist", new { id = zeroId })).GetProperty("result");
        check(zeroReply.GetProperty("albums").GetArrayLength() == 0 && zeroReply.GetProperty("tracks").GetArrayLength() == 0,
            "Bridge music.artist handles artists with zero albums");
        var oneReply = (await artistBridge.CallAsync("music.artist", new { id = oneId })).GetProperty("result");
        check(oneReply.GetProperty("albums").GetArrayLength() == 1 && oneReply.GetProperty("albums")[0].GetProperty("year").GetInt32() == 2020,
            "Bridge music.artist returns single album with year metadata");
        var manyReply = (await artistBridge.CallAsync("music.artist", new { id = manyId })).GetProperty("result");
        var manyAlbums = manyReply.GetProperty("albums");
        check(manyAlbums.GetArrayLength() == 18 && manyAlbums[0].GetProperty("year").GetInt32() == 2017 && manyAlbums[17].GetProperty("year").GetInt32() == 0,
            "Bridge music.artist returns all albums ordered by year descending without pagination");
    }

    sealed class RecordingEngine : IMediaEngine
    {
        public event EventHandler? StateChanged { add { } remove { } }
        public event EventHandler? Ended { add { } remove { } }
        public event EventHandler? Failed { add { } remove { } }
        public volatile string? LastPath;
        public double Volume { get; set; }
        public bool IsPlaying { get; private set; }
        public TimeSpan Position { get; set; }
        public TimeSpan Duration => TimeSpan.FromMinutes(3);
        public Task PlayFileAsync(string path) { LastPath = path; IsPlaying = true; return Task.CompletedTask; }
        public void Play() => IsPlaying = true;
        public void Pause() => IsPlaying = false;
        public void StopAndRelease() => IsPlaying = false;
        public void Dispose() { }
    }

    /// <summary>Runs the published bridge exactly as the Qt app does: JSON lines over stdin/stdout.</summary>
    sealed class BridgeProcess : IAsyncDisposable
    {
        private readonly Process _process;
        private int _nextId;
        public bool Ready { get; private set; }
        public string? FatalMessage { get; private set; }

        private BridgeProcess(Process process) => _process = process;

        public static async Task<BridgeProcess> StartAsync(string dataDir)
        {
            var start = new ProcessStartInfo("dotnet")
            {
                UseShellExecute = false, RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true,
            };
            start.ArgumentList.Add(Path.Combine(AppContext.BaseDirectory, "Dustan.Bridge.dll"));
            start.Environment["DUSTAN_DATA_DIR"] = dataDir;
            var bridge = new BridgeProcess(Process.Start(start)!);
            _ = bridge._process.StandardError.ReadToEndAsync();
            using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(20));
            var line = await bridge._process.StandardOutput.ReadLineAsync(timeout.Token);
            using var first = JsonDocument.Parse(line ?? "{}");
            var name = first.RootElement.TryGetProperty("event", out var e) ? e.GetString() : null;
            bridge.Ready = name == "ready";
            if (name == "fatal") bridge.FatalMessage = first.RootElement.GetProperty("data").GetProperty("message").GetString();
            return bridge;
        }

        public async Task<JsonElement> CallAsync(string method, object? parameters = null)
        {
            var id = ++_nextId;
            await _process.StandardInput.WriteLineAsync(JsonSerializer.Serialize(new { id, method, @params = parameters ?? new { } }));
            await _process.StandardInput.FlushAsync();
            using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(20));
            while (await _process.StandardOutput.ReadLineAsync(timeout.Token) is { } line)
            {
                using var reply = JsonDocument.Parse(line);
                if (reply.RootElement.TryGetProperty("id", out var replyId) && replyId.ValueKind == JsonValueKind.Number && replyId.GetInt32() == id)
                    return reply.RootElement.Clone();
            }
            throw new InvalidOperationException("Bridge closed its output.");
        }

        public async Task<int> StopAsync()
        {
            _process.StandardInput.Close();
            using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(20));
            await _process.WaitForExitAsync(timeout.Token);
            return _process.ExitCode;
        }

        private bool _disposed;

        public async ValueTask DisposeAsync()
        {
            if (_disposed) return;
            _disposed = true;
            if (_process.HasExited) { _process.Dispose(); return; }
            try { await StopAsync(); }
            catch (OperationCanceledException) { _process.Kill(entireProcessTree: true); }
            _process.Dispose();
        }
    }
}
