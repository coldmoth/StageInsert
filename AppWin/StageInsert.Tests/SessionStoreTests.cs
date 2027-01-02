using System.Text.Json;
using System.Text.Json.Nodes;
using StageInsert.Core.Session;
using StageInsert.Core.ViewModels;
using StageInsert.Interop;
using Xunit;

namespace StageInsert.Tests;

public sealed class SessionStoreTests
{
    private static ReadOnlySpan<byte> MacSession => """
        {
          "schemaVersion": 1,
          "appVersion": "42",
          "globalBypass": true,
          "audio": {"inputDevice":"Mac Input","outputDevice":"Mac Output","sampleRate":48000,"bufferSize":64},
          "ui": {"layout":"strips","stripWidth":252,"listHeight":116,"showPreviews":true},
          "chains": [
            {
              "name":"Vocal","stereo":false,"input":4,"output":6,"trim":-2,"mix":0.7,
              "inverted":true,"bypassed":false,"muted":false,"colorIndex":3,
              "outputBusIndex":1,"pfl":true,"persistentID":"e2ace872-574d-48e2-90fb-afc9d4854c8f",
              "slots":[
                {"index":0,"pluginIdentifier":"AudioUnit:Missing","pluginName":"Mac EQ","format":"AudioUnit",
                 "bypassed":true,"deactivated":true,"stateBase64":"AQID","futureState":{"v":2}},
                {"index":15,"pluginIdentifier":"VST3:Missing","pluginName":"Missing VST","format":"VST3",
                 "bypassed":false,"stateBase64":"BAUG"}
              ],
              "futureChain":true
            },
            {"name":"Bus","stereo":true,"input":-1,"output":0,"trim":0,"mix":1,
             "inverted":false,"bypassed":false,"muted":false,"colorIndex":4,"slots":[],"isBus":true}
          ],
          "linkedChainIndices":[0,1],
          "linkGroups":[{"index":0,"chainIndices":[0,1],"scope":{
            "trim":true,"mix":true,"polarity":true,"bypass":true,"mute":true,"inserts":true,"pluginParams":false
          }}],
          "pflOutputChannel":4,
          "pflTrimDB":-6,
          "snapshots":[{"id":"8452d573-9244-4587-8fd1-21ba96ce6f85","name":"Opening","notes":"","globalBypass":true,
             "chains":[{"chainIndex":0,"chainID":"e2ace872-574d-48e2-90fb-afc9d4854c8f","chainName":"Vocal",
                "isBus":false,"trim":-2,"mix":0.7,"inverted":true,"bypassed":false,"muted":false,"slots":[]}]}],
          "activeSnapshotID":"8452d573-9244-4587-8fd1-21ba96ce6f85",
          "futureDocument":[1,2]
        }
        """u8;

    [Fact]
    public void RoundTripsMacSessionAndUnknownFields()
    {
        var session = SessionStore.Decode(MacSession);
        Assert.Equal(1, session.SchemaVersion);
        Assert.Equal("42", session.AppVersion);
        Assert.True(session.GlobalBypass);
        Assert.Equal("Mac Output", session.Audio!.OutputDevice);
        Assert.Equal(-6f, session.PflTrimDb);
        Assert.Equal(1, session.Chains[0].OutputBusIndex);
        Assert.True(session.Chains[0].Pfl);
        Assert.True(session.Chains[1].IsBus);
        Assert.True(session.Chains[0].Slots[0].Deactivated);
        Assert.False(session.Chains[0].Slots[1].Deactivated);
        Assert.Equal("AQID", session.Chains[0].Slots[0].StateBase64);

        var encoded = SessionStore.Encode(session);
        var original = JsonNode.Parse(MacSession)!;
        var restored = JsonNode.Parse(encoded)!;

        foreach (var key in new[] { "ui", "snapshots", "activeSnapshotID", "linkedChainIndices", "linkGroups",
                     "pflOutputChannel", "pflTrimDB", "futureDocument" })
            Assert.True(JsonNode.DeepEquals(original[key], restored[key]), key);
        Assert.True(JsonNode.DeepEquals(original["chains"]![0]!["slots"]![0], restored["chains"]![0]!["slots"]![0]));
        Assert.True(JsonNode.DeepEquals(original["chains"]![0]!["persistentID"], restored["chains"]![0]!["persistentID"]));
        Assert.True(JsonNode.DeepEquals(original["chains"]![0]!["futureChain"], restored["chains"]![0]!["futureChain"]));
        Assert.True(JsonNode.DeepEquals(original["chains"]![1], restored["chains"]![1]));
    }

    [Fact]
    public void RejectsUnsupportedSchemaBeforeDeserializingV1Fields()
    {
        Assert.Throws<NotSupportedException>(() => SessionStore.Decode("""{"schemaVersion":2}"""u8));
        Assert.Throws<JsonException>(() => SessionStore.Decode("""{"chains":[]}"""u8));
    }

    [Fact]
    public void MissingAuAndVst3SlotsSurviveOpeningAndSaving()
    {
        var directory = Directory.CreateTempSubdirectory("StageInsertSessionTests-");
        try
        {
            var source = Path.Combine(directory.FullName, "mac.stageinsert");
            var target = Path.Combine(directory.FullName, "win.stageinsert");
            File.WriteAllBytes(source, MacSession.ToArray());
            using var engine = System.Reflection.DispatchProxy.Create<IEngineClient, MissingPluginEngine>();
            var viewModel = new MainViewModel(engine);

            Assert.True(viewModel.Open(source, applyAudioDevice: false));
            var missing = viewModel.Chains[0].MissingSlots;
            Assert.Equal(2, missing.Count);
            Assert.Equal("AudioUnit:Missing", missing[0].PluginIdentifier);
            Assert.True(missing[0].Deactivated);
            Assert.Equal("BAUG", missing[15].StateBase64);
            Assert.Equal(2, viewModel.Warnings.Count);

            Assert.True(viewModel.SaveAs(target));
            var saved = SessionStore.Read(target);
            Assert.Equal(new[] { "AudioUnit:Missing", "VST3:Missing" },
                saved.Chains[0].Slots.Select(slot => slot.PluginIdentifier));
            Assert.Equal("AQID", saved.Chains[0].Slots[0].StateBase64);
            Assert.Equal("BAUG", saved.Chains[0].Slots[1].StateBase64);
            Assert.Equal(2, saved.Chains[0].Slots[0].Extra!["futureState"].GetProperty("v").GetInt32());
        }
        finally
        {
            directory.Delete(recursive: true);
        }
    }

    public class MissingPluginEngine : System.Reflection.DispatchProxy
    {
        private int id;
        private bool bypass;

        protected override object? Invoke(System.Reflection.MethodInfo? method, object?[]? args) =>
            method?.Name switch
            {
                nameof(IEngineClient.AddChain) or nameof(IEngineClient.AddBus) => ++id,
                nameof(IEngineClient.SetChainParams) or nameof(IEngineClient.SetChainOutputBus)
                    or nameof(IEngineClient.SetPflBus) or nameof(IEngineClient.SetChainPfl)
                    or nameof(IEngineClient.SetLinkGroup) => true,
                nameof(IEngineClient.LoadPlugin) => "Plug-in is unavailable.",
                nameof(IEngineClient.LoadCachedPlugins) => 0,
                nameof(IEngineClient.GetPlugins) => Array.Empty<PluginInfo>(),
                nameof(IEngineClient.ClearAllPfl) or nameof(IEngineClient.GetAudioStatus)
                    or nameof(IEngineClient.GetSlotInfo) or nameof(IEngineClient.Dispose) => null,
                "get_GlobalBypass" => bypass,
                "set_GlobalBypass" => bypass = (bool)args![0]!,
                _ => throw new NotImplementedException(method?.Name)
            };
    }
}
