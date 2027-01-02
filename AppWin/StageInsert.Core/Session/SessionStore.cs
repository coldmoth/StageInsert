using System.Text.Json;
using System.Text.Json.Serialization;

namespace StageInsert.Core.Session;

public static class SessionStore
{
    public const int CurrentSchemaVersion = 1;
    public const string FileExtension = ".stageinsert";

    private static readonly JsonSerializerOptions Options = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
        WriteIndented = true
    };

    public static SessionDocument Decode(ReadOnlySpan<byte> data)
    {
        // Check the version before applying the v1 model's required fields.
        var reader = new Utf8JsonReader(data);
        using var root = JsonDocument.ParseValue(ref reader);
        if (reader.Read() || root.RootElement.ValueKind != JsonValueKind.Object
            || !root.RootElement.TryGetProperty("schemaVersion", out var version)
            || version.ValueKind != JsonValueKind.Number || !version.TryGetInt32(out var schema))
            throw new JsonException("Invalid StageInsert session schemaVersion.");
        CheckSchema(schema);
        var document = root.RootElement.Deserialize<SessionDocument>(Options)
            ?? throw new JsonException("Empty StageInsert session.");
        Validate(document);
        return document;
    }

    public static byte[] Encode(SessionDocument document)
    {
        CheckSchema(document.SchemaVersion);
        Validate(document);
        return JsonSerializer.SerializeToUtf8Bytes(document, Options);
    }

    public static SessionDocument Read(string path) => Decode(File.ReadAllBytes(path));

    public static void Write(string path, SessionDocument document)
    {
        var data = Encode(document);
        var destination = Path.GetFullPath(path);
        var temporary = Path.Combine(Path.GetDirectoryName(destination)!, $".{Guid.NewGuid():N}.tmp");
        try
        {
            using (var stream = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write))
            {
                stream.Write(data);
                stream.Flush(flushToDisk: true);
            }
            File.Move(temporary, destination, overwrite: true);
        }
        finally
        {
            File.Delete(temporary);
        }
    }

    private static void CheckSchema(int schema)
    {
        if (schema != CurrentSchemaVersion)
            throw new NotSupportedException($"Unsupported session file schema version {schema}.");
    }

    private static void Validate(SessionDocument document)
    {
        if (document.AppVersion is null || document.Chains is null
            || document.Audio is { InputDevice: null } or { OutputDevice: null }
            || document.LinkGroups?.Any(group => group?.ChainIndices is null) == true
            || document.Chains.Any(chain => chain?.Name is null || chain.Slots is null
                || chain.Slots.Any(slot => slot?.PluginIdentifier is null || slot.PluginName is null || slot.Format is null)))
            throw new JsonException("StageInsert session is missing required data.");
    }
}
