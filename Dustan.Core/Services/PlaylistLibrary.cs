using System.Text.Json;
using Dustan.Models;

namespace Dustan.Services;

/// <summary>Persists user-curated playlists independently of the music index.</summary>
public sealed class PlaylistLibrary
{
    private sealed class PlaylistState
    {
        public List<Playlist> Playlists { get; set; } = [];
    }

    private static readonly JsonSerializerOptions JsonOptions = new() { WriteIndented = true };
    private readonly string _statePath;
    private readonly object _lock = new();
    private List<Playlist> _playlists = [];

    public string? LoadError { get; private set; }

    public IReadOnlyList<Playlist> Playlists
    {
        get
        {
            lock (_lock)
            {
                return _playlists.ToList();
            }
        }
    }

    public PlaylistLibrary(string statePath)
    {
        _statePath = statePath;
        Load();
    }

    public Playlist? Get(string id)
    {
        if (string.IsNullOrWhiteSpace(id))
        {
            return null;
        }

        lock (_lock)
        {
            return _playlists.FirstOrDefault(p => string.Equals(p.Id, id, StringComparison.Ordinal));
        }
    }

    public Playlist Create(string name, IEnumerable<string>? trackPaths = null)
    {
        var cleanName = NormalizeName(name);
        var cleanPaths = DeduplicatePaths(trackPaths);
        var now = DateTimeOffset.UtcNow;

        lock (_lock)
        {
            EnsureWritableUnlocked();
            var playlist = new Playlist
            {
                Name = cleanName,
                TrackPaths = cleanPaths,
                CreatedUtc = now,
                UpdatedUtc = now
            };
            _playlists.Add(playlist);
            SaveUnlocked();
            return playlist;
        }
    }

    public Playlist Rename(string id, string name)
    {
        var cleanName = NormalizeName(name);

        lock (_lock)
        {
            EnsureWritableUnlocked();
            var index = FindIndexUnlocked(id);
            var updated = _playlists[index] with
            {
                Name = cleanName,
                UpdatedUtc = DateTimeOffset.UtcNow
            };
            _playlists[index] = updated;
            SaveUnlocked();
            return updated;
        }
    }

    public (Playlist Playlist, int Added) AddTracks(string id, IEnumerable<string> trackPaths)
    {
        lock (_lock)
        {
            EnsureWritableUnlocked();
            var index = FindIndexUnlocked(id);
            var existing = _playlists[index];
            var paths = existing.TrackPaths.ToList();
            var seen = new HashSet<string>(paths, PathSafety.Comparer);
            var added = 0;

            foreach (var raw in trackPaths)
            {
                var path = raw?.Trim() ?? "";
                if (path.Length > 0 && seen.Add(path))
                {
                    paths.Add(path);
                    added++;
                }
            }

            if (added == 0)
            {
                return (existing, 0);
            }

            var updated = existing with
            {
                TrackPaths = paths,
                UpdatedUtc = DateTimeOffset.UtcNow
            };
            _playlists[index] = updated;
            SaveUnlocked();
            return (updated, added);
        }
    }

    public Playlist RemoveTrackPath(string id, string trackPath)
    {
        lock (_lock)
        {
            EnsureWritableUnlocked();
            var index = FindIndexUnlocked(id);
            var existing = _playlists[index];
            var paths = existing.TrackPaths.ToList();
            var pos = paths.FindIndex(p => PathSafety.Comparer.Equals(p, trackPath));
            if (pos < 0)
            {
                return existing;
            }

            paths.RemoveAt(pos);
            var updated = existing with
            {
                TrackPaths = paths,
                UpdatedUtc = DateTimeOffset.UtcNow
            };
            _playlists[index] = updated;
            SaveUnlocked();
            return updated;
        }
    }

    public Playlist RemoveTrackAt(string id, int trackIndex)
    {
        lock (_lock)
        {
            EnsureWritableUnlocked();
            var index = FindIndexUnlocked(id);
            var existing = _playlists[index];
            if (trackIndex < 0 || trackIndex >= existing.TrackPaths.Count)
            {
                throw new ArgumentOutOfRangeException(nameof(trackIndex), "Track position is out of range.");
            }

            var paths = existing.TrackPaths.ToList();
            paths.RemoveAt(trackIndex);
            var updated = existing with
            {
                TrackPaths = paths,
                UpdatedUtc = DateTimeOffset.UtcNow
            };
            _playlists[index] = updated;
            SaveUnlocked();
            return updated;
        }
    }

    public Playlist MoveTrack(string id, int fromIndex, int toIndex)
    {
        lock (_lock)
        {
            EnsureWritableUnlocked();
            var index = FindIndexUnlocked(id);
            var existing = _playlists[index];
            var count = existing.TrackPaths.Count;
            if (fromIndex < 0 || fromIndex >= count)
            {
                throw new ArgumentOutOfRangeException(nameof(fromIndex), "Source position is out of range.");
            }

            toIndex = Math.Clamp(toIndex, 0, count - 1);
            if (fromIndex == toIndex)
            {
                return existing;
            }

            var paths = existing.TrackPaths.ToList();
            var item = paths[fromIndex];
            paths.RemoveAt(fromIndex);
            paths.Insert(toIndex, item);

            var updated = existing with
            {
                TrackPaths = paths,
                UpdatedUtc = DateTimeOffset.UtcNow
            };
            _playlists[index] = updated;
            SaveUnlocked();
            return updated;
        }
    }

    public Playlist MoveTrackPath(string id, string trackPath, int delta)
    {
        lock (_lock)
        {
            EnsureWritableUnlocked();
            var index = FindIndexUnlocked(id);
            var existing = _playlists[index];
            var pos = existing.TrackPaths.FindIndex(p => PathSafety.Comparer.Equals(p, trackPath));
            if (pos < 0 || delta == 0)
            {
                return existing;
            }

            var target = Math.Clamp(pos + delta, 0, existing.TrackPaths.Count - 1);
            if (pos == target)
            {
                return existing;
            }

            var paths = existing.TrackPaths.ToList();
            var item = paths[pos];
            paths.RemoveAt(pos);
            paths.Insert(target, item);

            var updated = existing with
            {
                TrackPaths = paths,
                UpdatedUtc = DateTimeOffset.UtcNow
            };
            _playlists[index] = updated;
            SaveUnlocked();
            return updated;
        }
    }

    public bool Remove(string id)
    {
        if (string.IsNullOrWhiteSpace(id))
        {
            return false;
        }

        lock (_lock)
        {
            EnsureWritableUnlocked();
            var removed = _playlists.RemoveAll(p => string.Equals(p.Id, id, StringComparison.Ordinal)) > 0;
            if (removed)
            {
                SaveUnlocked();
            }

            return removed;
        }
    }

    private int FindIndexUnlocked(string id)
    {
        if (string.IsNullOrWhiteSpace(id))
        {
            throw new ArgumentException("Playlist id is required.", nameof(id));
        }

        var index = _playlists.FindIndex(p => string.Equals(p.Id, id, StringComparison.Ordinal));
        if (index < 0)
        {
            throw new KeyNotFoundException("This playlist no longer exists.");
        }

        return index;
    }

    private static string NormalizeName(string? name)
    {
        var trimmed = name?.Trim() ?? "";
        if (trimmed.Length == 0)
        {
            throw new ArgumentException("Enter a playlist name.", nameof(name));
        }

        return trimmed;
    }

    private static List<string> DeduplicatePaths(IEnumerable<string>? trackPaths)
    {
        if (trackPaths is null)
        {
            return [];
        }

        var seen = new HashSet<string>(PathSafety.Comparer);
        var result = new List<string>();
        foreach (var raw in trackPaths)
        {
            var path = raw?.Trim() ?? "";
            if (path.Length > 0 && seen.Add(path))
            {
                result.Add(path);
            }
        }

        return result;
    }

    private void Load()
    {
        lock (_lock)
        {
            if (!File.Exists(_statePath))
            {
                _playlists = [];
                LoadError = null;
                return;
            }

            try
            {
                var json = File.ReadAllText(_statePath);
                if (string.IsNullOrWhiteSpace(json))
                {
                    _playlists = [];
                    LoadError = null;
                    return;
                }

                var state = JsonSerializer.Deserialize<PlaylistState>(json);
                _playlists = state?.Playlists ?? [];
                LoadError = null;
            }
            catch (Exception ex)
            {
                _playlists = [];
                LoadError = $"Could not read playlists ({ex.Message}). Fix or remove {_statePath} to reset.";
            }
        }
    }

    private void EnsureWritableUnlocked()
    {
        if (LoadError is not null)
        {
            throw new IOException(LoadError);
        }
    }

    private void SaveUnlocked()
    {
        var dir = Path.GetDirectoryName(_statePath);
        if (!string.IsNullOrEmpty(dir))
        {
            Directory.CreateDirectory(dir);
        }

        var tmp = _statePath + ".tmp";
        File.WriteAllText(tmp, JsonSerializer.Serialize(new PlaylistState { Playlists = _playlists }, JsonOptions));
        File.Move(tmp, _statePath, overwrite: true);
    }
}
