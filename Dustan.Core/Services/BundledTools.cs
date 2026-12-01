namespace Dustan.Services;

/// <summary>
/// Resolves external helper executables (such as ffprobe and ffmpeg) from Dustan's own
/// installation directory first, independent of the current working directory and PATH.
/// </summary>
public static class BundledTools
{
    public static string ExecutableName(string toolName, bool? isWindows = null) =>
        (isWindows ?? OperatingSystem.IsWindows()) && !toolName.EndsWith(".exe", StringComparison.OrdinalIgnoreCase)
            ? toolName + ".exe"
            : toolName;

    public static IReadOnlyList<string> CandidateDirectories(string? appDirectory = null, string? baseDirectory = null)
    {
        var dirs = new List<string>(3);
        void AddDir(string? candidate)
        {
            if (string.IsNullOrWhiteSpace(candidate)) return;
            try
            {
                var full = Path.GetFullPath(candidate.Trim()).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
                if (!dirs.Contains(full, PathSafety.Comparer))
                    dirs.Add(full);
            }
            catch
            {
                // Ignore malformed environment overrides and keep checking remaining locations.
            }
        }

        AddDir(appDirectory ?? Environment.GetEnvironmentVariable("DUSTAN_APP_DIR"));
        var resolvedBase = string.IsNullOrWhiteSpace(baseDirectory) ? AppContext.BaseDirectory : baseDirectory;
        AddDir(resolvedBase);
        if (!string.IsNullOrWhiteSpace(resolvedBase))
            AddDir(Path.Combine(resolvedBase, ".."));

        return dirs;
    }

    public static string ExpectedPath(string toolName, string? appDirectory = null, string? baseDirectory = null, bool? isWindows = null)
    {
        var file = ExecutableName(toolName, isWindows);
        var dirs = CandidateDirectories(appDirectory, baseDirectory);
        // When running from <app>/bridge, the primary app root is <app> (DUSTAN_APP_DIR or parent of bridge).
        if (!string.IsNullOrWhiteSpace(appDirectory) || !string.IsNullOrWhiteSpace(Environment.GetEnvironmentVariable("DUSTAN_APP_DIR")))
            return Path.Combine(dirs[0], file);
        if (dirs.Count >= 2 && Path.GetFileName(dirs[0]).Equals("bridge", StringComparison.OrdinalIgnoreCase))
            return Path.Combine(dirs[1], file);
        return Path.Combine(dirs.Count > 0 ? dirs[0] : AppContext.BaseDirectory, file);
    }

    public static string? Find(
        string toolName,
        string? appDirectory = null,
        string? baseDirectory = null,
        string? pathEnvironment = null,
        bool? allowPathFallback = null,
        bool? isWindows = null)
    {
        var win = isWindows ?? OperatingSystem.IsWindows();
        var envOverride = Environment.GetEnvironmentVariable("DUSTAN_" + toolName.ToUpperInvariant());
        if (!string.IsNullOrWhiteSpace(envOverride))
        {
            try
            {
                var explicitPath = Path.GetFullPath(envOverride.Trim());
                if (File.Exists(explicitPath)) return explicitPath;
            }
            catch { }
        }

        var file = ExecutableName(toolName, win);
        foreach (var dir in CandidateDirectories(appDirectory, baseDirectory))
        {
            var bundled = Path.Combine(dir, file);
            if (File.Exists(bundled))
                return bundled;
        }

        // Windows releases bundle every external helper; never search CWD or arbitrary PATH entries by default.
        var checkPath = allowPathFallback ?? !win;
        if (!checkPath)
            return null;

        var rawPath = pathEnvironment ?? Environment.GetEnvironmentVariable("PATH") ?? "";
        var sep = win ? ';' : Path.PathSeparator;
        foreach (var entry in rawPath.Split(sep, StringSplitOptions.RemoveEmptyEntries))
        {
            var trimmed = entry.Trim().Trim('"');
            // Reject relative PATH segments (such as ".") so the current working directory is never searched.
            if (trimmed.Length == 0 || !Path.IsPathFullyQualified(trimmed))
                continue;
            try
            {
                var candidate = Path.Combine(Path.GetFullPath(trimmed), file);
                if (File.Exists(candidate))
                    return candidate;
            }
            catch { }
        }

        return null;
    }

    public static string MissingToolMessage(string toolName, string? expectedPath = null, bool? isWindows = null)
    {
        var win = isWindows ?? OperatingSystem.IsWindows();
        if (win)
        {
            var file = ExecutableName(toolName, true);
            var location = string.IsNullOrWhiteSpace(expectedPath) ? ExpectedPath(toolName, isWindows: true) : expectedPath;
            return $"Dustan's bundled {file} is missing ({location}). Check whether security software quarantined it, or reinstall Dustan to repair the installation.";
        }
        return $"Video scanning needs FFmpeg's {toolName}. Install FFmpeg (including {toolName}), then scan again.";
    }

    public static string StartupFailureMessage(string toolName, string executablePath, Exception error, bool? isWindows = null)
    {
        var win = isWindows ?? OperatingSystem.IsWindows();
        if (win)
        {
            return $"Cannot start Dustan's bundled {ExecutableName(toolName, true)} ({executablePath}). "
                 + $"Check whether security software blocked or quarantined it, or reinstall Dustan to repair the installation. {error.Message}";
        }
        return $"Cannot start {toolName} ({executablePath}). Install FFmpeg (including {toolName}), then scan again. {error.Message}";
    }
}
