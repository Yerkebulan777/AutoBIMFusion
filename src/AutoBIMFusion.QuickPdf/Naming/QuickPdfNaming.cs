#if NET8_0_OR_GREATER
using System.Buffers;
#endif
using System.Text;

namespace AutoBIMFusion.QuickPdf.Naming;

public readonly struct PdfDestination
{
    public PdfDestination(string folder, string prefix)
    {
        Folder = folder;
        Prefix = prefix;
    }

    public string Folder { get; }

    public string Prefix { get; }
}

public static class QuickPdfNaming
{
#if NET8_0_OR_GREATER
    private static readonly SearchValues<char> InvalidFileNameChars =
        SearchValues.Create(Path.GetInvalidFileNameChars());
#else
    private static readonly char[] InvalidFileNameChars = Path.GetInvalidFileNameChars();
#endif

    public static string SafeName(string? drawingName)
    {
        if (string.IsNullOrWhiteSpace(drawingName))
        {
            return "Drawing";
        }

        ReadOnlySpan<char> span = drawingName.AsSpan();
        int separator = Max(span.LastIndexOf('\\'), span.LastIndexOf('/'));
        if (separator >= 0)
        {
            span = span[(separator + 1)..];
        }

        int dot = span.LastIndexOf('.');
        if (dot > 0)
        {
            span = span[..dot];
        }

        var builder = new StringBuilder(span.Length);
        foreach (char c in span)
        {
#if NET8_0_OR_GREATER
            bool isInvalid = InvalidFileNameChars.Contains(c);
#else
            bool isInvalid = Array.IndexOf(InvalidFileNameChars, c) >= 0;
#endif
            builder.Append(isInvalid ? '_' : c);
        }

        string trimmed = builder.ToString().Trim(' ', '.');
        return trimmed.Length == 0 ? "Drawing" : trimmed;
    }

    public static PdfDestination Resolve(string? selectedPath, string? drawingName)
    {
        if (string.IsNullOrWhiteSpace(selectedPath))
        {
            string prefix = SafeName(drawingName);
            return new PdfDestination(Path.Combine(ResolveDesktop(), prefix), prefix);
        }

        string? directory = Path.GetDirectoryName(selectedPath);
        return new PdfDestination(
            string.IsNullOrWhiteSpace(directory) ? ResolveDesktop() : directory,
            SafeName(Path.GetFileName(selectedPath)));
    }

    public static string DrawingName(string? dwgName, string? documentName)
    {
        return dwgName is { Length: > 0 } ? dwgName : documentName ?? string.Empty;
    }

    public static string ResolveDesktop()
    {
        string desktop = Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory);
        return desktop.Length > 0 ? desktop : Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
    }
}