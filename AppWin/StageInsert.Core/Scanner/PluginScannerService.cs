using System.Diagnostics;
using System.Globalization;
using StageInsert.Interop;

namespace StageInsert.Core.Scanner;

public sealed record ScanProgress(int Completed, int Total, string? Candidate, bool Blacklisted = false);

public sealed class PluginScannerService(IEngineClient engine, string? scannerPath = null)
{
    private readonly string scanner = Path.GetFullPath(scannerPath ?? ResolveDefaultScannerPath());
    private int scanning;

    private static string ResolveDefaultScannerPath()
    {
        var exeDir = Path.GetDirectoryName(Environment.ProcessPath);
        if (!string.IsNullOrEmpty(exeDir))
        {
            var besideExe = Path.Combine(exeDir, "StageInsertScanner.exe");
            if (File.Exists(besideExe))
                return besideExe;
        }
        return Path.Combine(AppContext.BaseDirectory, "StageInsertScanner.exe");
    }

    /// <summary>Start from the owning UI thread so native calls resume there after awaits.</summary>
    public async Task<int> ScanAsync(IProgress<ScanProgress>? progress = null, CancellationToken cancellationToken = default)
    {
        cancellationToken.ThrowIfCancellationRequested();
        if (Interlocked.Exchange(ref scanning, 1) != 0)
            throw new InvalidOperationException("A plug-in scan is already running.");
        DirectoryInfo? directory = null;
        try
        {
            directory = Directory.CreateTempSubdirectory("StageInsertScan-");
            var manifest = Path.Combine(directory.FullName, "manifest.txt");
            var marker = Path.Combine(directory.FullName, "progress.txt");
            var count = engine.WriteScanManifest(manifest, includeAu: false, includeVst3: true, includeCached: false);
            if (count < 0)
                throw new IOException("Could not write the VST3 scan manifest.");
            var entries = File.ReadAllLines(manifest).Select(ParseEntry).ToArray();
            if (count != entries.Length)
                throw new InvalidDataException("VST3 scan manifest count differs from the engine result.");

            progress?.Report(new(0, count, null));
            try
            {
                for (var start = 0; start < count;)
                {
                    cancellationToken.ThrowIfCancellationRequested();
                    File.Delete(marker);
                    var (exitCode, last) = await RunScannerAsync(directory.FullName, marker, start, entries,
                        progress, cancellationToken);
                    if (exitCode == 0 && last == ("OK", count - 1))
                        break;
                    // Exit 1, 2 and 3 are explicit errors in the native TRY/OK/ERR protocol.
                    if (exitCode == 0 || last is null || last.Value.State == "ERR"
                        || (last.Value.State != "START" && exitCode is 1 or 2 or 3))
                        throw new IOException($"VST3 scanner stopped at entry {last?.Index ?? start} (exit {exitCode}).");

                    var (state, index) = last.Value;
                    var entry = entries[index];
                    if (state is "START" or "TRY")
                    {
                        if (!engine.BlacklistPlugin(entry.Format, entry.Candidate))
                            throw new IOException($"Could not blacklist VST3 plug-in '{entry.Candidate}'.");
                        progress?.Report(new(index + 1, count, entry.Candidate, Blacklisted: true));
                    }
                    start = index + 1;
                }
            }
            catch
            {
                // Pick up entries committed before cancellation or a scanner error.
                engine.LoadCachedPlugins();
                throw;
            }
            if (engine.LoadCachedPlugins() < 0)
                throw new IOException("Could not reload the VST3 plug-in cache.");
            progress?.Report(new(count, count, null));
            return count;
        }
        finally
        {
            try { directory?.Delete(recursive: true); }
            finally { Volatile.Write(ref scanning, 0); }
        }
    }

    private async Task<(int ExitCode, (string State, int Index)? Marker)> RunScannerAsync(
        string directory, string marker, int start, (string Format, string Candidate)[] entries,
        IProgress<ScanProgress>? progress, CancellationToken cancellationToken)
    {
        var info = new ProcessStartInfo(scanner)
        {
            UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = directory
        };
        // The native Windows scanner uses narrow argv and file APIs. Relative filenames are ASCII.
        info.ArgumentList.Add("--scan-range");
        info.ArgumentList.Add("manifest.txt");
        info.ArgumentList.Add(start.ToString(CultureInfo.InvariantCulture));
        info.ArgumentList.Add("progress.txt");

        using var child = Process.Start(info) ?? throw new IOException("Could not launch the VST3 scanner.");
        var exited = child.WaitForExitAsync();
        try
        {
            (string State, int Index)? reported = null;
            while (await Task.WhenAny(exited, Task.Delay(100, cancellationToken)) != exited)
            {
                cancellationToken.ThrowIfCancellationRequested();
                var current = ReadMarker(marker, start, entries.Length);
                if (current is { } value && current != reported)
                {
                    reported = current;
                    progress?.Report(new(value.Index + (value.State == "OK" ? 1 : 0),
                        entries.Length, entries[value.Index].Candidate));
                }
            }
            await exited;
            cancellationToken.ThrowIfCancellationRequested();
            return (child.ExitCode, ReadMarker(marker, start, entries.Length));
        }
        finally
        {
            if (!child.HasExited)
            {
                try { child.Kill(entireProcessTree: true); }
                catch (InvalidOperationException) when (child.HasExited) { }
                catch (System.ComponentModel.Win32Exception) when (child.HasExited) { }
                await exited;
            }
        }
    }

    private static (string Format, string Candidate) ParseEntry(string line)
    {
        var split = line.IndexOf('\t');
        if (split <= 0 || split == line.Length - 1 || line.Contains('\0'))
            throw new InvalidDataException("Invalid VST3 scan manifest entry.");
        return (line[..split], line[(split + 1)..]);
    }

    private static (string State, int Index)? ReadMarker(string path, int start, int count)
    {
        try
        {
            using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            using var reader = new StreamReader(stream);
            var fields = reader.ReadLine()?.Split(' ');
            if (fields is { Length: 2 } && fields[0] is "START" or "TRY" or "OK" or "ERR"
                && int.TryParse(fields[1], NumberStyles.None, CultureInfo.InvariantCulture, out var index)
                && index >= start && index < count)
                return (fields[0], index);
        }
        catch (FileNotFoundException) { }
        return null;
    }
}
