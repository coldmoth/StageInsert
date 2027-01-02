using System.Text.Json;
using System.Text.Json.Serialization;

namespace StageInsert.Core.Session;

public sealed record SessionDocument
{
    [JsonRequired] public int SchemaVersion { get; init; } = 1;
    [JsonRequired] public string AppVersion { get; init; } = "";
    [JsonRequired] public bool GlobalBypass { get; init; }
    public SessionAudio? Audio { get; init; }
    public JsonElement? Ui { get; init; }
    [JsonRequired] public IReadOnlyList<SessionChain> Chains { get; init; } = [];
    public IReadOnlyList<int>? LinkedChainIndices { get; init; }
    public IReadOnlyList<SessionLinkGroup>? LinkGroups { get; init; }
    public int? PflOutputChannel { get; init; }
    [JsonPropertyName("pflTrimDB")] public float? PflTrimDb { get; init; }
    public JsonElement? Snapshots { get; init; }
    [JsonPropertyName("activeSnapshotID")] public Guid? ActiveSnapshotId { get; init; }
    [JsonExtensionData] public Dictionary<string, JsonElement>? Extra { get; init; }
}

public sealed record SessionAudio(
    [property: JsonRequired] string InputDevice,
    [property: JsonRequired] string OutputDevice,
    [property: JsonRequired] double SampleRate,
    [property: JsonRequired] int BufferSize)
{
    [JsonExtensionData] public Dictionary<string, JsonElement>? Extra { get; init; }
}

public sealed record SessionLinkGroup(
    [property: JsonRequired] int Index,
    [property: JsonRequired] IReadOnlyList<int> ChainIndices,
    [property: JsonRequired] JsonElement Scope)
{
    [JsonExtensionData] public Dictionary<string, JsonElement>? Extra { get; init; }
}

public sealed record SessionChain
{
    [JsonRequired] public string Name { get; init; } = "";
    [JsonRequired] public bool Stereo { get; init; }
    [JsonRequired] public int Input { get; init; } = -1;
    [JsonRequired] public int Output { get; init; } = -1;
    [JsonRequired] public float Trim { get; init; }
    [JsonRequired] public float Mix { get; init; } = 1;
    [JsonRequired] public bool Inverted { get; init; }
    [JsonRequired] public bool Bypassed { get; init; }
    [JsonRequired] public bool Muted { get; init; }
    [JsonRequired] public int ColorIndex { get; init; }
    [JsonRequired] public IReadOnlyList<SessionSlot> Slots { get; init; } = [];
    public bool? IsBus { get; init; }
    public int? OutputBusIndex { get; init; }
    public bool? Pfl { get; init; }
    [JsonPropertyName("persistentID")] public Guid? PersistentId { get; init; }
    [JsonExtensionData] public Dictionary<string, JsonElement>? Extra { get; init; }
}

public sealed record SessionSlot
{
    [JsonRequired] public int Index { get; init; }
    [JsonRequired] public string PluginIdentifier { get; init; } = "";
    [JsonRequired] public string PluginName { get; init; } = "";
    [JsonRequired] public string Format { get; init; } = "";
    [JsonRequired] public bool Bypassed { get; init; }
    public bool? Deactivated { get; init; } = false;
    public string? StateBase64 { get; init; }
    [JsonExtensionData] public Dictionary<string, JsonElement>? Extra { get; init; }
}
