using System.Security.Cryptography;
using System.Text;
using SkiaSharp;

namespace Dustan.Services;

public static class ArtworkCache
{
    private static readonly string[] FolderArtNames =
    [
        "cover.jpg", "cover.jpeg", "cover.png",
        "folder.jpg", "folder.jpeg", "folder.png",
        "front.jpg", "front.jpeg", "front.png"
    ];

    public static string AlbumKey(string albumArtist, string album, string? folderPath = null)
    {
        var folder = NormalizeFolder(folderPath);
        var raw = $"{albumArtist?.Trim() ?? ""}\n{album?.Trim() ?? ""}\n{folder}".ToLowerInvariant();
        var hash = SHA256.HashData(Encoding.UTF8.GetBytes(raw));
        return Convert.ToHexString(hash)[..16].ToLowerInvariant();
    }

    public static string NormalizeFolder(string? folderPath)
    {
        if (string.IsNullOrWhiteSpace(folderPath))
        {
            return "";
        }

        try
        {
            return Path.GetFullPath(folderPath.Trim())
                .TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
        }
        catch
        {
            return folderPath.Trim().TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
        }
    }

    public static string GetThumbnailPath(string albumKey) =>
        Path.Combine(AppPaths.ArtworkDirectory, $"{albumKey}.jpg");

    public static async Task<string?> EnsureThumbnailAsync(
        string albumKey,
        byte[]? embeddedImageBytes,
        string trackDirectory,
        CancellationToken cancellationToken)
    {
        Directory.CreateDirectory(AppPaths.ArtworkDirectory);
        var dest = GetThumbnailPath(albumKey);
        if (File.Exists(dest) && new FileInfo(dest).Length > 0)
        {
            return dest;
        }

        return await WriteThumbnailAsync(dest, embeddedImageBytes, trackDirectory, cancellationToken).ConfigureAwait(false);
    }

    public static Task<string?> ReplaceThumbnailAsync(
        string albumKey,
        byte[]? embeddedImageBytes,
        string trackDirectory,
        CancellationToken cancellationToken)
    {
        Directory.CreateDirectory(AppPaths.ArtworkDirectory);
        var dest = GetThumbnailPath(albumKey);
        try
        {
            if (File.Exists(dest))
            {
                File.Delete(dest);
            }
        }
        catch
        {
            // overwrite below if delete fails
        }

        return WriteThumbnailAsync(dest, embeddedImageBytes, trackDirectory, cancellationToken);
    }

    private static async Task<string?> WriteThumbnailAsync(
        string dest,
        byte[]? embeddedImageBytes,
        string trackDirectory,
        CancellationToken cancellationToken)
    {
        byte[]? source = embeddedImageBytes;
        if (source is null || source.Length == 0)
        {
            source = TryReadFolderArt(trackDirectory);
        }

        if (source is null || source.Length == 0)
        {
            return null;
        }

        try
        {
            await WriteJpegThumbnailAsync(source, dest, 256, 85, cancellationToken).ConfigureAwait(false);
            return File.Exists(dest) ? dest : null;
        }
        catch
        {
            try
            {
                await File.WriteAllBytesAsync(dest, source, cancellationToken).ConfigureAwait(false);
                return dest;
            }
            catch
            {
                return null;
            }
        }
    }

    public static byte[]? TryReadFolderArt(string directory)
    {
        if (string.IsNullOrWhiteSpace(directory) || !Directory.Exists(directory))
        {
            return null;
        }

        foreach (var name in FolderArtNames)
        {
            var path = Path.Combine(directory, name);
            if (!File.Exists(path))
            {
                continue;
            }

            try
            {
                return File.ReadAllBytes(path);
            }
            catch
            {
                // ignore unreadable folder art
            }
        }

        return null;
    }

    /// <summary>
    /// Decodes an image buffer, applies EXIF orientation (1..8), composites any alpha
    /// channel onto a solid dark surface, proportionally downscales to <paramref name="maxEdge"/>
    /// (without upscaling smaller images), and encodes as JPEG.
    /// </summary>
    public static byte[] ResizeToJpegBytes(byte[] imageBytes, int maxEdge, int quality)
    {
        ArgumentNullException.ThrowIfNull(imageBytes);
        using var skData = SKData.CreateCopy(imageBytes);
        using var codec = SKCodec.Create(skData)
            ?? throw new InvalidDataException("Unsupported or corrupt image data.");

        var origin = codec.EncodedOrigin;
        var decodeInfo = new SKImageInfo(codec.Info.Width, codec.Info.Height, SKColorType.Rgba8888, SKAlphaType.Premul);
        using var decoded = SKBitmap.Decode(codec, decodeInfo)
            ?? throw new InvalidDataException("Failed to decode image bitmap.");

        var swapAxes = origin is SKEncodedOrigin.LeftTop
            or SKEncodedOrigin.RightTop
            or SKEncodedOrigin.RightBottom
            or SKEncodedOrigin.LeftBottom;

        var orientedW = swapAxes ? decoded.Height : decoded.Width;
        var orientedH = swapAxes ? decoded.Width : decoded.Height;
        if (orientedW <= 0 || orientedH <= 0)
        {
            throw new InvalidDataException("Image has invalid dimensions.");
        }

        var longest = Math.Max(orientedW, orientedH);
        var targetW = orientedW;
        var targetH = orientedH;
        if (longest > maxEdge)
        {
            var scale = maxEdge / (double)longest;
            targetW = Math.Max(1, (int)Math.Round(orientedW * scale));
            targetH = Math.Max(1, (int)Math.Round(orientedH * scale));
        }

        // First render into an oriented full-size or directly scaled opaque surface so both
        // EXIF orientation and PNG/WebP transparency compositing happen cleanly in one pass.
        var targetInfo = new SKImageInfo(targetW, targetH, SKColorType.Rgba8888, SKAlphaType.Opaque);
        using var surface = SKSurface.Create(targetInfo)
            ?? throw new InvalidOperationException("Failed to allocate image surface.");

        var canvas = surface.Canvas;
        canvas.Clear(SKColors.Black);

        var sx = targetW / (float)orientedW;
        var sy = targetH / (float)orientedH;
        canvas.Scale(sx, sy);

        ApplyOriginTransform(canvas, origin, decoded.Width, decoded.Height);

        using var image = SKImage.FromBitmap(decoded);
        canvas.DrawImage(image, 0, 0, new SKSamplingOptions(SKCubicResampler.Mitchell));
        canvas.Flush();

        using var outputImage = surface.Snapshot();
        using var encoded = outputImage.Encode(SKEncodedImageFormat.Jpeg, Math.Clamp(quality, 1, 100))
            ?? throw new InvalidOperationException("Failed to encode JPEG image.");
        return encoded.ToArray();
    }

    private static void ApplyOriginTransform(SKCanvas canvas, SKEncodedOrigin origin, int rawWidth, int rawHeight)
    {
        switch (origin)
        {
            case SKEncodedOrigin.TopLeft:
                break;
            case SKEncodedOrigin.TopRight:
                canvas.Translate(rawWidth, 0);
                canvas.Scale(-1, 1);
                break;
            case SKEncodedOrigin.BottomRight:
                canvas.Translate(rawWidth, rawHeight);
                canvas.RotateDegrees(180);
                break;
            case SKEncodedOrigin.BottomLeft:
                canvas.Translate(0, rawHeight);
                canvas.Scale(1, -1);
                break;
            case SKEncodedOrigin.LeftTop:
                canvas.Scale(-1, 1);
                canvas.RotateDegrees(90);
                break;
            case SKEncodedOrigin.RightTop:
                canvas.Translate(rawHeight, 0);
                canvas.RotateDegrees(90);
                break;
            case SKEncodedOrigin.RightBottom:
                canvas.Translate(rawHeight, rawWidth);
                canvas.Scale(1, -1);
                canvas.RotateDegrees(90);
                break;
            case SKEncodedOrigin.LeftBottom:
                canvas.Translate(0, rawWidth);
                canvas.RotateDegrees(-90);
                break;
        }
    }

    private static async Task WriteJpegThumbnailAsync(
        byte[] imageBytes,
        string destinationPath,
        int maxEdge,
        int quality,
        CancellationToken cancellationToken)
    {
        var jpegBytes = ResizeToJpegBytes(imageBytes, maxEdge, quality);
        await File.WriteAllBytesAsync(destinationPath, jpegBytes, cancellationToken).ConfigureAwait(false);
    }
}
