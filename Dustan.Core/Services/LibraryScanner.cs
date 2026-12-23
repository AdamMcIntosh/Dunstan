using Dustan.Models;
using File = System.IO.File;

namespace Dustan.Services;

public sealed class LibraryScanner
{
    private static readonly HashSet<string> AudioExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        ".mp3", ".flac", ".m4a"
    };

    private readonly LibraryDb _db;
    private readonly object _progressLock = new();
    private CancellationTokenSource? _cts;
    private Task? _scanTask;

    public event EventHandler<ScanProgress>? ProgressChanged;

    public bool IsScanning => _scanTask is { IsCompleted: false };

    public LibraryScanner(LibraryDb db)
    {
        _db = db;
    }

    public Task StartScanAsync(string libraryRoot)
    {
        if (string.IsNullOrWhiteSpace(libraryRoot))
        {
            throw new ArgumentException("Library path is required.", nameof(libraryRoot));
        }

        if (!Directory.Exists(libraryRoot))
        {
            throw new DirectoryNotFoundException($"Library path not found: {libraryRoot}");
        }

        Cancel();
        _cts = new CancellationTokenSource();
        var token = _cts.Token;
        _scanTask = Task.Run(() => Scan(libraryRoot, token), token);
        return _scanTask;
    }

    public void Cancel()
    {
        try
        {
            _cts?.Cancel();
        }
        catch
        {
            // ignored
        }
    }

    private void Scan(string libraryRoot, CancellationToken token)
    {
        var filesSeen = 0;
        var filesTagged = 0;
        var filesSkipped = 0;
        var filesRemoved = 0;

        void Report(string current, bool complete = false, string? error = null)
        {
            lock (_progressLock)
            {
                ProgressChanged?.Invoke(this, new ScanProgress
                {
                    FilesSeen = filesSeen,
                    FilesTagged = filesTagged,
                    FilesSkipped = filesSkipped,
                    FilesRemoved = filesRemoved,
                    CurrentPath = current,
                    IsComplete = complete,
                    Error = error
                });
            }
        }

        try
        {
            var existing = _db.GetTrackFingerprints();
            var seenPaths = new HashSet<string>(PathSafety.Comparer);
            var folderCache = new Dictionary<string, TagReader.FolderFallback?>(PathSafety.Comparer);

            foreach (var (filePath, size, mtime) in EnumerateAudioFiles(libraryRoot, token))
            {
                token.ThrowIfCancellationRequested();
                filesSeen++;
                seenPaths.Add(filePath);
                Report(filePath);

                try
                {
                    if (existing.TryGetValue(filePath, out var fingerprint)
                        && fingerprint.Size == size
                        && fingerprint.Mtime == mtime
                        && !NeedsFallbackUpgrade(fingerprint, filePath, libraryRoot, folderCache))
                    {
                        filesSkipped++;
                        continue;
                    }

                    var track = TagReader.Read(filePath, size, mtime, libraryRoot, folderCache);
                    var artistName = string.IsNullOrWhiteSpace(track.Artist) ? "Unknown Artist" : track.Artist;
                    var albumArtist = string.IsNullOrWhiteSpace(track.AlbumArtist) ? artistName : track.AlbumArtist;
                    var albumName = string.IsNullOrWhiteSpace(track.Album) ? "Unknown Album" : track.Album;

                    var embeddedArt = TagReader.ReadArtwork(filePath);

                    var trackFolder = ArtworkCache.NormalizeFolder(Path.GetDirectoryName(filePath));
                    var albumKey = ArtworkCache.AlbumKey(albumArtist, albumName, trackFolder);
                    string? artworkPath = null;
                    try
                    {
                        artworkPath = ArtworkCache.EnsureThumbnailAsync(
                            albumKey,
                            embeddedArt,
                            trackFolder,
                            token).GetAwaiter().GetResult();
                    }
                    catch
                    {
                        // keep scanning without art
                    }

                    var artistId = _db.UpsertArtist(artistName);
                    if (!string.Equals(albumArtist, artistName, StringComparison.OrdinalIgnoreCase))
                    {
                        _db.UpsertArtist(albumArtist);
                    }
                    var albumId = _db.UpsertAlbum(albumName, albumArtist, track.Year, artworkPath, trackFolder);
                    track = new TrackInfo
                    {
                        Path = track.Path,
                        FileSize = track.FileSize,
                        ModifiedUtcTicks = track.ModifiedUtcTicks,
                        Title = track.Title,
                        Artist = artistName,
                        Album = albumName,
                        AlbumArtist = albumArtist,
                        TrackNumber = track.TrackNumber,
                        DiscNumber = track.DiscNumber,
                        Year = track.Year,
                        Genre = track.Genre,
                        DurationSeconds = track.DurationSeconds,
                        AlbumId = albumId,
                        ArtistId = artistId
                    };
                    _db.UpsertTrack(track, artistId, albumId);
                    filesTagged++;
                }
                catch (Exception ex) when (ex is not OperationCanceledException)
                {
                    // Bad file: skip without aborting the scan.
                    Report($"{filePath} (failed: {ex.Message})");
                }

                if (filesSeen % 25 == 0)
                {
                    Report(filePath);
                }
            }

            token.ThrowIfCancellationRequested();

            var orphanIds = existing
                .Where(kv => !seenPaths.Contains(kv.Key))
                .Select(kv => kv.Value.Id)
                .ToList();
            filesRemoved = _db.DeleteTracksByIds(orphanIds);
            _db.CleanupOrphans();
            Report("", complete: true);
            LibraryEvents.RaiseChanged();
        }
        catch (OperationCanceledException)
        {
            Report("", complete: true, error: "Scan cancelled.");
        }
        catch (Exception ex)
        {
            Report("", complete: true, error: ex.Message);
        }
    }

    private static bool NeedsFallbackUpgrade(
        LibraryDb.TrackFingerprint fingerprint,
        string filePath,
        string libraryRoot,
        IDictionary<string, TagReader.FolderFallback?> folderCache)
    {
        var artistUnknown = string.IsNullOrWhiteSpace(fingerprint.Artist)
            || string.Equals(fingerprint.Artist, "Unknown Artist", StringComparison.OrdinalIgnoreCase)
            || string.Equals(fingerprint.AlbumArtist, "Unknown Artist", StringComparison.OrdinalIgnoreCase);
        var albumUnknown = string.IsNullOrWhiteSpace(fingerprint.Album)
            || string.Equals(fingerprint.Album, "Unknown Album", StringComparison.OrdinalIgnoreCase);
        if (!artistUnknown && !albumUnknown)
        {
            return false;
        }

        return TagReader.CanImproveUnknown(
            filePath,
            libraryRoot,
            artistUnknown ? "Unknown Artist" : fingerprint.Artist,
            albumUnknown ? "Unknown Album" : fingerprint.Album,
            folderCache);
    }

    private static IEnumerable<(string Path, long Size, long MtimeUtcTicks)> EnumerateAudioFiles(
        string root,
        CancellationToken token)
    {
        var pending = new Stack<string>();
        var visited = new HashSet<string>(PathSafety.Comparer);
        try
        {
            visited.Add(Path.GetFullPath(root));
        }
        catch
        {
            visited.Add(root);
        }

        pending.Push(root);

        while (pending.Count > 0)
        {
            token.ThrowIfCancellationRequested();
            var dir = pending.Pop();

            IEnumerable<FileSystemInfo> entries;
            try
            {
                entries = new DirectoryInfo(dir).EnumerateFileSystemInfos();
            }
            catch
            {
                continue;
            }

            foreach (var entry in entries)
            {
                token.ThrowIfCancellationRequested();
                FileAttributes attrs;
                try
                {
                    attrs = entry.Attributes;
                }
                catch
                {
                    continue;
                }

                if ((attrs & FileAttributes.Directory) != 0)
                {
                    if ((attrs & FileAttributes.ReparsePoint) != 0)
                    {
                        continue;
                    }

                    string canon;
                    try
                    {
                        canon = Path.GetFullPath(entry.FullName);
                    }
                    catch
                    {
                        continue;
                    }

                    if (!visited.Add(canon))
                    {
                        continue;
                    }

                    pending.Push(entry.FullName);
                    continue;
                }

                if (entry is FileInfo fi && AudioExtensions.Contains(fi.Extension))
                {
                    long size;
                    long mtime;
                    try
                    {
                        size = fi.Length;
                        mtime = fi.LastWriteTimeUtc.Ticks;
                    }
                    catch
                    {
                        continue;
                    }

                    yield return (fi.FullName, size, mtime);
                }
            }
        }
    }

}
