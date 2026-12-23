using System.Text.Json;
using Dustan.Models;

namespace Dustan.Services;

/// <summary>Persists saved artist radio stations independently of the music index.</summary>
public sealed class RadioLibrary
{
    private sealed class RadioState
    {
        public List<RadioStation> Stations { get; set; } = [];
    }

    private static readonly JsonSerializerOptions JsonOptions = new() { WriteIndented = true };
    private readonly string _statePath;
    private readonly object _lock = new();
    private List<RadioStation> _stations = [];

    public string? LoadError { get; private set; }

    public IReadOnlyList<RadioStation> Stations
    {
        get
        {
            lock (_lock)
            {
                return _stations.ToList();
            }
        }
    }

    public RadioLibrary(string statePath)
    {
        _statePath = statePath;
        Load();
    }

    public RadioStation? Get(string id)
    {
        if (string.IsNullOrWhiteSpace(id))
        {
            return null;
        }

        lock (_lock)
        {
            return _stations.FirstOrDefault(s => string.Equals(s.Id, id, StringComparison.Ordinal));
        }
    }

    public RadioStation Add(string name, IEnumerable<string> artists)
    {
        var cleanName = NormalizeName(name);
        var cleanArtists = NormalizeArtists(artists);

        lock (_lock)
        {
            EnsureWritableUnlocked();
            var station = new RadioStation
            {
                Name = cleanName,
                Artists = cleanArtists,
                CreatedUtc = DateTimeOffset.UtcNow
            };
            _stations.Add(station);
            SaveUnlocked();
            return station;
        }
    }

    public RadioStation Update(string id, string name, IEnumerable<string> artists)
    {
        if (string.IsNullOrWhiteSpace(id))
        {
            throw new ArgumentException("Station id is required.", nameof(id));
        }

        var cleanName = NormalizeName(name);
        var cleanArtists = NormalizeArtists(artists);

        lock (_lock)
        {
            EnsureWritableUnlocked();
            var index = _stations.FindIndex(s => string.Equals(s.Id, id, StringComparison.Ordinal));
            if (index < 0)
            {
                throw new KeyNotFoundException("This radio station no longer exists.");
            }

            var existing = _stations[index];
            var updated = existing with
            {
                Name = cleanName,
                Artists = cleanArtists
            };
            _stations[index] = updated;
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
            var removed = _stations.RemoveAll(s => string.Equals(s.Id, id, StringComparison.Ordinal)) > 0;
            if (removed)
            {
                SaveUnlocked();
            }

            return removed;
        }
    }

    private static string NormalizeName(string? name)
    {
        var trimmed = name?.Trim() ?? "";
        if (trimmed.Length == 0)
        {
            throw new ArgumentException("Enter a station name.", nameof(name));
        }

        return trimmed;
    }

    private static List<string> NormalizeArtists(IEnumerable<string>? artists)
    {
        if (artists is null)
        {
            throw new ArgumentException("Pick at least one artist for the station.", nameof(artists));
        }

        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var result = new List<string>();
        foreach (var artist in artists)
        {
            var trimmed = artist?.Trim() ?? "";
            if (trimmed.Length > 0 && seen.Add(trimmed))
            {
                result.Add(trimmed);
            }
        }

        if (result.Count == 0)
        {
            throw new ArgumentException("Pick at least one artist for the station.", nameof(artists));
        }

        return result;
    }

    private void Load()
    {
        lock (_lock)
        {
            if (!File.Exists(_statePath))
            {
                _stations = [];
                LoadError = null;
                return;
            }

            try
            {
                var json = File.ReadAllText(_statePath);
                if (string.IsNullOrWhiteSpace(json))
                {
                    _stations = [];
                    LoadError = null;
                    return;
                }

                var state = JsonSerializer.Deserialize<RadioState>(json);
                _stations = state?.Stations ?? [];
                LoadError = null;
            }
            catch (Exception ex)
            {
                _stations = [];
                LoadError = $"Could not read radio stations ({ex.Message}). Fix or remove {_statePath} to reset.";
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
        File.WriteAllText(tmp, JsonSerializer.Serialize(new RadioState { Stations = _stations }, JsonOptions));
        File.Move(tmp, _statePath, overwrite: true);
    }
}
