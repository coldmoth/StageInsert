using StageInsert.Interop;
using Xunit;

namespace StageInsert.Tests;

public unsafe class AbiLayoutTests
{
    [Fact]
    public void SIAudioDeviceInfo_MatchesMsvcX64()
    {
        SIAudioDeviceInfo value = default;
        Assert.Equal(136, sizeof(SIAudioDeviceInfo));
        Assert.Equal((nint)0, (nint)(value.name) - (nint)(&value));
        Assert.Equal((nint)128, (nint)(&value.input_channels) - (nint)(&value));
        Assert.Equal((nint)132, (nint)(&value.output_channels) - (nint)(&value));
    }

    [Fact]
    public void SIAudioDeviceCapabilities_MatchesMsvcX64()
    {
        SIAudioDeviceCapabilities value = default;
        Assert.Equal(208, sizeof(SIAudioDeviceCapabilities));
        Assert.Equal((nint)0, (nint)(&value.sample_rate_count) - (nint)(&value));
        Assert.Equal((nint)8, (nint)(value.sample_rates) - (nint)(&value));
        Assert.Equal((nint)136, (nint)(&value.buffer_size_count) - (nint)(&value));
        Assert.Equal((nint)140, (nint)(value.buffer_sizes) - (nint)(&value));
    }

    [Fact]
    public void SIAudioStatus_MatchesMsvcX64()
    {
        SIAudioStatus value = default;
        Assert.Equal(344, sizeof(SIAudioStatus));
        Assert.Equal((nint)0, (nint)(&value.is_running) - (nint)(&value));
        Assert.Equal((nint)1, (nint)(value.input_device) - (nint)(&value));
        Assert.Equal((nint)129, (nint)(value.output_device) - (nint)(&value));
        Assert.Equal((nint)264, (nint)(&value.sample_rate) - (nint)(&value));
        Assert.Equal((nint)272, (nint)(&value.buffer_size) - (nint)(&value));
        Assert.Equal((nint)276, (nint)(&value.input_channels) - (nint)(&value));
        Assert.Equal((nint)280, (nint)(&value.output_channels) - (nint)(&value));
        Assert.Equal((nint)284, (nint)(&value.cpu_load) - (nint)(&value));
        Assert.Equal((nint)288, (nint)(&value.dropout_count) - (nint)(&value));
        Assert.Equal((nint)296, (nint)(&value.device_disconnected) - (nint)(&value));
        Assert.Equal((nint)300, (nint)(&value.peak_cpu_load) - (nint)(&value));
        Assert.Equal((nint)304, (nint)(&value.safety_clamp_count) - (nint)(&value));
        Assert.Equal((nint)312, (nint)(&value.input_latency_samples) - (nint)(&value));
        Assert.Equal((nint)316, (nint)(&value.output_latency_samples) - (nint)(&value));
        Assert.Equal((nint)320, (nint)(&value.max_plugin_latency_samples) - (nint)(&value));
        Assert.Equal((nint)324, (nint)(&value.multicore_enabled) - (nint)(&value));
        Assert.Equal((nint)328, (nint)(&value.multicore_worker_count) - (nint)(&value));
        Assert.Equal((nint)336, (nint)(&value.workgroup_stall_count) - (nint)(&value));
    }

    [Fact]
    public void SIPluginInfo_MatchesMsvcX64()
    {
        SIPluginInfo value = default;
        Assert.Equal(593, sizeof(SIPluginInfo));
        Assert.Equal((nint)0, (nint)(value.identifier) - (nint)(&value));
        Assert.Equal((nint)256, (nint)(value.name) - (nint)(&value));
        Assert.Equal((nint)384, (nint)(value.manufacturer) - (nint)(&value));
        Assert.Equal((nint)512, (nint)(value.format) - (nint)(&value));
        Assert.Equal((nint)528, (nint)(value.category) - (nint)(&value));
        Assert.Equal((nint)592, (nint)(&value.is_instrument) - (nint)(&value));
    }

    [Fact]
    public void SISlotInfo_MatchesMsvcX64()
    {
        SISlotInfo value = default;
        Assert.Equal(416, sizeof(SISlotInfo));
        Assert.Equal((nint)0, (nint)(&value.occupied) - (nint)(&value));
        Assert.Equal((nint)1, (nint)(value.plugin_name) - (nint)(&value));
        Assert.Equal((nint)129, (nint)(value.plugin_identifier) - (nint)(&value));
        Assert.Equal((nint)385, (nint)(value.format) - (nint)(&value));
        Assert.Equal((nint)401, (nint)(&value.bypassed) - (nint)(&value));
        Assert.Equal((nint)402, (nint)(&value.deactivated) - (nint)(&value));
        Assert.Equal((nint)404, (nint)(&value.latency_samples) - (nint)(&value));
        Assert.Equal((nint)408, (nint)(&value.latency_ms) - (nint)(&value));
        Assert.Equal((nint)412, (nint)(&value.has_editor) - (nint)(&value));
    }

    [Fact]
    public void SIChainMeter_MatchesMsvcX64()
    {
        SIChainMeter value = default;
        Assert.Equal(28, sizeof(SIChainMeter));
        Assert.Equal((nint)0, (nint)(&value.in_peak_l) - (nint)(&value));
        Assert.Equal((nint)4, (nint)(&value.in_peak_r) - (nint)(&value));
        Assert.Equal((nint)8, (nint)(&value.out_peak_l) - (nint)(&value));
        Assert.Equal((nint)12, (nint)(&value.out_peak_r) - (nint)(&value));
        Assert.Equal((nint)16, (nint)(&value.in_clip) - (nint)(&value));
        Assert.Equal((nint)17, (nint)(&value.out_clip) - (nint)(&value));
        Assert.Equal((nint)20, (nint)(&value.total_latency_samples) - (nint)(&value));
        Assert.Equal((nint)24, (nint)(&value.total_latency_ms) - (nint)(&value));
    }

    [Fact]
    public void SIPluginLoadDiagnostic_MatchesMsvcX64()
    {
        SIPluginLoadDiagnostic value = default;
        Assert.Equal(712, sizeof(SIPluginLoadDiagnostic));
        Assert.Equal((nint)0, (nint)(&value.request_id) - (nint)(&value));
        Assert.Equal((nint)8, (nint)(&value.chain_id) - (nint)(&value));
        Assert.Equal((nint)12, (nint)(&value.slot_index) - (nint)(&value));
        Assert.Equal((nint)16, (nint)(value.plugin_name) - (nint)(&value));
        Assert.Equal((nint)144, (nint)(value.plugin_identifier) - (nint)(&value));
        Assert.Equal((nint)400, (nint)(value.format) - (nint)(&value));
        Assert.Equal((nint)416, (nint)(&value.phase) - (nint)(&value));
        Assert.Equal((nint)420, (nint)(&value.result) - (nint)(&value));
        Assert.Equal((nint)424, (nint)(&value.queue_ms) - (nint)(&value));
        Assert.Equal((nint)428, (nint)(&value.create_ms) - (nint)(&value));
        Assert.Equal((nint)432, (nint)(&value.prepare_ms) - (nint)(&value));
        Assert.Equal((nint)436, (nint)(&value.publish_ms) - (nint)(&value));
        Assert.Equal((nint)440, (nint)(&value.editor_ms) - (nint)(&value));
        Assert.Equal((nint)444, (nint)(&value.total_ms) - (nint)(&value));
        Assert.Equal((nint)448, (nint)(&value.on_main_thread) - (nint)(&value));
        Assert.Equal((nint)449, (nint)(value.error_message) - (nint)(&value));
    }

    [Fact]
    public void SIPeakHold_MatchesMsvcX64()
    {
        SIPeakHold value = default;
        Assert.Equal(12, sizeof(SIPeakHold));
        Assert.Equal((nint)0, (nint)(&value.in_max) - (nint)(&value));
        Assert.Equal((nint)4, (nint)(&value.out_max) - (nint)(&value));
        Assert.Equal((nint)8, (nint)(&value.in_clipped) - (nint)(&value));
        Assert.Equal((nint)9, (nint)(&value.out_clipped) - (nint)(&value));
    }

    [Fact]
    public void SIMasterMeters_MatchesMsvcX64()
    {
        SIMasterMeters value = default;
        Assert.Equal(664, sizeof(SIMasterMeters));
        Assert.Equal((nint)0, (nint)(&value.output_count) - (nint)(&value));
        Assert.Equal((nint)4, (nint)(value.output_peaks) - (nint)(&value));
        Assert.Equal((nint)260, (nint)(value.output_peak_holds) - (nint)(&value));
        Assert.Equal((nint)516, (nint)(value.output_clips) - (nint)(&value));
        Assert.Equal((nint)580, (nint)(value.output_clamped) - (nint)(&value));
        Assert.Equal((nint)644, (nint)(&value.pfl_peak_l) - (nint)(&value));
        Assert.Equal((nint)648, (nint)(&value.pfl_peak_r) - (nint)(&value));
        Assert.Equal((nint)652, (nint)(&value.pfl_peak_hold_l) - (nint)(&value));
        Assert.Equal((nint)656, (nint)(&value.pfl_peak_hold_r) - (nint)(&value));
        Assert.Equal((nint)660, (nint)(&value.pfl_clip) - (nint)(&value));
    }

    [Fact]
    public void SIEditorGeometry_MatchesMsvcX64()
    {
        SIEditorGeometry value = default;
        Assert.Equal(40, sizeof(SIEditorGeometry));
        Assert.Equal((nint)0, (nint)(&value.width) - (nint)(&value));
        Assert.Equal((nint)4, (nint)(&value.height) - (nint)(&value));
        Assert.Equal((nint)8, (nint)(&value.min_width) - (nint)(&value));
        Assert.Equal((nint)12, (nint)(&value.min_height) - (nint)(&value));
        Assert.Equal((nint)16, (nint)(&value.max_width) - (nint)(&value));
        Assert.Equal((nint)20, (nint)(&value.max_height) - (nint)(&value));
        Assert.Equal((nint)24, (nint)(&value.fixed_aspect_ratio) - (nint)(&value));
        Assert.Equal((nint)32, (nint)(&value.resizable) - (nint)(&value));
    }
}
