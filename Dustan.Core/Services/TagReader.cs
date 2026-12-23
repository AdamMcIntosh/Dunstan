using System.Globalization;
using System.Text.RegularExpressions;
using Dustan.Models;
using TagLib;

namespace Dustan.Services;

public static class TagReader
{
    public sealed record FolderFallback(string? Artist, string? Album, int Year);

    private const string UnknownArtist = "Unknown Artist";
    private const string UnknownAlbum = "Unknown Album";

    private static readonly Regex LeadingTrackRegex = new(
        @"^(\d{1,3})(?:\s*[.\-_]\s*|\s+)(.+)$",
        RegexOptions.Compiled);

    private static readonly Regex TxtHeaderDateRegex = new(
        @"^(.+?)\s*-\s*([A-Za-z]+\s+\d{1,2},\s*\d{4}|\d{4}-\d{2}-\d{2})$",
        RegexOptions.Compiled);

    private static readonly Regex ArtistDashAlbumRegex = new(
        @"^(.+?)\s+-\s+(.+)$",
        RegexOptions.Compiled);

    private static readonly Regex LeadingYearRegex = new(
        @"^(19\d{2}|20\d{2})\s*[-–—]?\s*(.+)$",
        RegexOptions.Compiled);

    private static readonly Regex FourDigitYearRegex = new(
        @"(?:\((19\d{2}|20\d{2})\)|\[(19\d{2}|20\d{2})\]|-(19\d{2}|20\d{2})$)",
        RegexOptions.Compiled);

    private static readonly Regex GdShortDateRegex = new(
        @"^gd(\d{2})-(\d{2})-(\d{2})\b",
        RegexOptions.Compiled | RegexOptions.IgnoreCase);

    private static readonly Regex PureYearRegex = new(
        @"^(19\d{2}|20\d{2})$",
        RegexOptions.Compiled);

    private static readonly Regex PureDigitsRegex = new(
        @"^\d+$",
        RegexOptions.Compiled);

    private static readonly HashSet<string> GenericContainerNames = new(StringComparer.OrdinalIgnoreCase)
    {
        "Songs", "Music", "Albums", "Various", "Discography", "GD"
    };

    public static TrackInfo Read(string path, long size, long mtime) =>
        Read(path, size, mtime, libraryRoot: null, folderInfoCache: null);

    public static TrackInfo Read(
        string path,
        long size,
        long mtime,
        string? libraryRoot,
        IDictionary<string, FolderFallback?>? folderInfoCache = null)
    {
        var (parsedTrackNumber, parsedTitle) = ParseFilename(Path.GetFileNameWithoutExtension(path));
        var fallbackTitle = string.IsNullOrWhiteSpace(parsedTitle)
            ? Path.GetFileNameWithoutExtension(path)
            : parsedTitle;

        try
        {
            using var file = TagLib.File.Create(path);
            var tag = file.Tag;
            var rawTitle = FirstNonEmpty(tag.Title);
            var rawArtist = FirstNonEmpty(tag.FirstPerformer, tag.FirstAlbumArtist);
            var rawAlbumArtist = FirstNonEmpty(tag.FirstAlbumArtist, tag.FirstPerformer);
            var rawAlbum = FirstNonEmpty(tag.Album);
            var genre = tag.FirstGenre ?? "";
            var year = (int)tag.Year;
            var trackNumber = (int)tag.Track;
            var discNumber = (int)tag.Disc;
            var duration = file.Properties?.Duration.TotalSeconds ?? 0;

            FolderFallback? fallback = null;
            if (rawArtist.Length == 0 || rawAlbumArtist.Length == 0 || rawAlbum.Length == 0)
            {
                fallback = InferFromPath(path, libraryRoot, folderInfoCache);
            }

            var title = rawTitle.Length > 0 ? rawTitle : fallbackTitle;
            var artist = FirstNonEmpty(rawArtist, fallback?.Artist, UnknownArtist);
            var albumArtist = FirstNonEmpty(rawAlbumArtist, rawArtist, fallback?.Artist, UnknownArtist);
            var album = FirstNonEmpty(rawAlbum, fallback?.Album, UnknownAlbum);
            if (year == 0 && fallback is { Year: > 0 })
            {
                year = fallback.Year;
            }
            if (trackNumber == 0 && parsedTrackNumber > 0)
            {
                trackNumber = parsedTrackNumber;
            }

            return new TrackInfo
            {
                Path = path,
                FileSize = size,
                ModifiedUtcTicks = mtime,
                Title = title,
                Artist = artist,
                Album = album,
                AlbumArtist = albumArtist,
                TrackNumber = trackNumber,
                DiscNumber = discNumber,
                Year = year,
                Genre = genre,
                DurationSeconds = duration
            };
        }
        catch
        {
            var fallback = InferFromPath(path, libraryRoot, folderInfoCache);
            var artist = FirstNonEmpty(fallback?.Artist, UnknownArtist);
            return new TrackInfo
            {
                Path = path,
                FileSize = size,
                ModifiedUtcTicks = mtime,
                Title = fallbackTitle,
                Artist = artist,
                Album = FirstNonEmpty(fallback?.Album, UnknownAlbum),
                AlbumArtist = artist,
                TrackNumber = parsedTrackNumber,
                Year = fallback?.Year ?? 0
            };
        }
    }

    public static (int TrackNumber, string Title) ParseFilename(string fileNameWithoutExt)
    {
        if (string.IsNullOrWhiteSpace(fileNameWithoutExt))
        {
            return (0, "");
        }

        var trimmed = fileNameWithoutExt.Trim();
        var match = LeadingTrackRegex.Match(trimmed);
        if (match.Success
            && int.TryParse(match.Groups[1].Value, out var trackNum)
            && trackNum > 0
            && !PureYearRegex.IsMatch(match.Groups[1].Value))
        {
            var rest = match.Groups[2].Value.Trim();
            if (rest.Length > 0)
            {
                return (trackNum, rest);
            }
        }

        return (0, trimmed);
    }

    public static bool CanImproveUnknown(
        string filePath,
        string? libraryRoot,
        string currentArtist,
        string currentAlbum,
        IDictionary<string, FolderFallback?>? cache = null)
    {
        var unknownArtist = string.IsNullOrWhiteSpace(currentArtist)
            || string.Equals(currentArtist, UnknownArtist, StringComparison.OrdinalIgnoreCase);
        var unknownAlbum = string.IsNullOrWhiteSpace(currentAlbum)
            || string.Equals(currentAlbum, UnknownAlbum, StringComparison.OrdinalIgnoreCase);
        if (!unknownArtist && !unknownAlbum)
        {
            return false;
        }

        var fallback = InferFromPath(filePath, libraryRoot, cache);
        if (fallback is null)
        {
            return false;
        }

        return (unknownArtist && !string.IsNullOrWhiteSpace(fallback.Artist))
               || (unknownAlbum && !string.IsNullOrWhiteSpace(fallback.Album));
    }

    public static FolderFallback? InferFromPath(
        string filePath,
        string? libraryRoot,
        IDictionary<string, FolderFallback?>? cache = null)
    {
        var dir = Path.GetDirectoryName(filePath);
        if (string.IsNullOrWhiteSpace(dir))
        {
            return null;
        }

        var normalizedDir = NormalizeDir(dir);
        if (cache is not null && cache.TryGetValue(normalizedDir, out var cached))
        {
            return cached;
        }

        var result = InferForDirectory(normalizedDir, NormalizeDir(libraryRoot));
        if (cache is not null)
        {
            cache[normalizedDir] = result;
        }

        return result;
    }

    private static FolderFallback? InferForDirectory(string dir, string normalizedRoot)
    {
        if (dir.Length == 0 || (normalizedRoot.Length > 0 && IsSameOrAboveRoot(dir, normalizedRoot)))
        {
            return null;
        }

        var (artist, album, year) = TryReadTxtShowInfo(dir);
        var folderName = Path.GetFileName(dir);

        if (!string.IsNullOrWhiteSpace(folderName) && (artist is null || album is null || year == 0))
        {
            var dashMatch = ArtistDashAlbumRegex.Match(folderName);
            if (dashMatch.Success)
            {
                var left = dashMatch.Groups[1].Value.Trim();
                var right = dashMatch.Groups[2].Value.Trim();
                if (!PureYearRegex.IsMatch(left) && !PureDigitsRegex.IsMatch(left) && right.Length > 0)
                {
                    artist ??= left;
                    album ??= right;
                }
            }

            if (album is null)
            {
                var yearMatch = LeadingYearRegex.Match(folderName);
                if (yearMatch.Success && int.TryParse(yearMatch.Groups[1].Value, out var leadingYear))
                {
                    if (year == 0)
                    {
                        year = leadingYear;
                    }
                    var remainder = yearMatch.Groups[2].Value.Trim();
                    album = remainder.Length > 0 ? remainder : folderName;
                }
                else
                {
                    album = folderName;
                }
            }

            if (year == 0)
            {
                year = ExtractYearFromName(folderName);
            }
        }

        if (artist is null)
        {
            artist = FindAncestorArtist(dir, normalizedRoot);
        }

        if (artist is null && album is null && year == 0)
        {
            return null;
        }

        return new FolderFallback(artist, album, year);
    }

    private static (string? Artist, string? Album, int Year) TryReadTxtShowInfo(string dir)
    {
        try
        {
            if (!Directory.Exists(dir))
            {
                return (null, null, 0);
            }

            foreach (var txtPath in Directory.EnumerateFiles(dir, "*.txt").OrderBy(p => p, StringComparer.OrdinalIgnoreCase))
            {
                var lines = ReadLeadingNonEmptyLines(txtPath, maxLines: 10, maxBytes: 2048);
                if (lines.Count == 0)
                {
                    continue;
                }

                var header = TxtHeaderDateRegex.Match(lines[0]);
                if (!header.Success
                    || !DateTime.TryParse(header.Groups[2].Value, CultureInfo.InvariantCulture, DateTimeStyles.None, out var date))
                {
                    continue;
                }

                var artist = header.Groups[1].Value.Trim();
                var isoDate = date.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
                var album = lines.Count >= 2 && !lines[1].EndsWith(':')
                    ? $"{isoDate} {lines[1]}"
                    : isoDate;
                return (artist.Length > 0 ? artist : null, album, date.Year);
            }
        }
        catch
        {
            // ignore unreadable info files
        }

        return (null, null, 0);
    }

    private static List<string> ReadLeadingNonEmptyLines(string path, int maxLines, int maxBytes)
    {
        var result = new List<string>(maxLines);
        try
        {
            using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
            var len = (int)Math.Min(maxBytes, stream.Length);
            var buffer = new byte[len];
            var read = stream.Read(buffer, 0, len);
            var text = System.Text.Encoding.UTF8.GetString(buffer, 0, read);
            using var reader = new StringReader(text);
            while (result.Count < maxLines && reader.ReadLine() is { } line)
            {
                var trimmed = line.Trim();
                if (trimmed.Length > 0)
                {
                    result.Add(trimmed);
                }
            }
        }
        catch
        {
            // ignore unreadable files
        }

        return result;
    }

    private static int ExtractYearFromName(string folderName)
    {
        var match = FourDigitYearRegex.Match(folderName);
        if (match.Success)
        {
            var value = FirstNonEmpty(match.Groups[1].Value, match.Groups[2].Value, match.Groups[3].Value);
            if (int.TryParse(value, out var y))
            {
                return y;
            }
        }

        var gdMatch = GdShortDateRegex.Match(folderName);
        if (gdMatch.Success && int.TryParse(gdMatch.Groups[1].Value, out var yy))
        {
            return yy >= 50 ? 1900 + yy : 2000 + yy;
        }

        return 0;
    }

    private static string? FindAncestorArtist(string dir, string normalizedRoot)
    {
        var parent = Path.GetDirectoryName(dir);
        while (!string.IsNullOrWhiteSpace(parent))
        {
            var normalizedParent = NormalizeDir(parent);
            if (normalizedRoot.Length > 0 && IsSameOrAboveRoot(normalizedParent, normalizedRoot))
            {
                return null;
            }

            if (normalizedRoot.Length == 0)
            {
                // Without a library root, only check the immediate parent folder.
                var immediate = Path.GetFileName(normalizedParent);
                return IsUsableArtistFolder(immediate) ? immediate.Trim() : null;
            }

            var name = Path.GetFileName(normalizedParent);
            if (IsUsableArtistFolder(name))
            {
                return name.Trim();
            }

            parent = Path.GetDirectoryName(normalizedParent);
        }

        return null;
    }

    private static bool IsUsableArtistFolder(string? name) =>
        !string.IsNullOrWhiteSpace(name)
        && !PureYearRegex.IsMatch(name.Trim())
        && !GenericContainerNames.Contains(name.Trim());

    private static string NormalizeDir(string? path)
    {
        if (string.IsNullOrWhiteSpace(path))
        {
            return "";
        }

        try
        {
            return Path.GetFullPath(path.Trim())
                .TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
        }
        catch
        {
            return path.Trim().TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
        }
    }

    private static bool IsSameOrAboveRoot(string candidateDir, string normalizedRoot)
    {
        if (string.Equals(candidateDir, normalizedRoot, PathSafety.Comparison))
        {
            return true;
        }

        var rootWithSep = normalizedRoot + Path.DirectorySeparatorChar;
        return !candidateDir.StartsWith(rootWithSep, PathSafety.Comparison);
    }

    public static byte[]? ReadArtwork(string path)
    {
        try
        {
            using var file = TagLib.File.Create(path);
            var picture = file.Tag.Pictures?
                .OrderByDescending(p => p.Type == PictureType.FrontCover)
                .FirstOrDefault();
            return picture?.Data?.Data is { Length: > 0 } data ? data : null;
        }
        catch
        {
            return null;
        }
    }

    public static string FirstNonEmpty(params string?[] values)
    {
        foreach (var value in values)
        {
            if (!string.IsNullOrWhiteSpace(value))
            {
                return value.Trim();
            }
        }

        return "";
    }
}
