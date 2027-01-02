using System.Runtime.InteropServices;

namespace StageInsert.Interop;

public static class NativeConstants
{
    public const int SI_CHANNEL_UNASSIGNED = -1;
    public const int SI_MAX_SLOTS_PER_CHAIN = 16;
    public const int SI_MAX_LINK_GROUPS = 4;
    public const uint SI_PEAK_RESET_IN = 1;
    public const uint SI_PEAK_RESET_OUT = 2;
    public const uint SI_PEAK_RESET_BOTH = 3;
    public const int SI_MAX_OUTPUT_METERS = 64;
    public const int SI_COPY_ERR_INVALID_SOURCE = -1;
    public const int SI_COPY_ERR_OCCUPIED = -2;
    public const int SI_COPY_ERR_MISSING_PLUGIN = -3;
    public const int SI_COPY_ERR_INCOMPATIBLE_LAYOUT = -4;
    public const int SI_COPY_ERR_CREATE_FAILED = -5;
    public const int SI_COPY_ERR_STATE_TOO_LARGE = -6;
    public const int SI_COPY_ERR_INTERNAL = -7;
    public const int SI_COPY_ERR_INVALID_DESTINATION = -8;
}

public enum SILoadPhase
{
    SI_LOAD_PHASE_IDLE = 0,
    SI_LOAD_PHASE_QUEUED = 1,
    SI_LOAD_PHASE_CREATING = 2,
    SI_LOAD_PHASE_PREPARING = 3,
    SI_LOAD_PHASE_PUBLISHING = 4,
    SI_LOAD_PHASE_OPENING_EDITOR = 5,
    SI_LOAD_PHASE_COMPLETED = 6,
    SI_LOAD_PHASE_FAILED = 7,
    SI_LOAD_PHASE_CANCELLED = 8,
    SI_LOAD_PHASE_TIMED_OUT = 9,
}

[StructLayout(LayoutKind.Sequential)]
public unsafe struct SIAudioDeviceInfo
{
    public fixed byte name[128];
    public int input_channels;
    public int output_channels;
}

[StructLayout(LayoutKind.Sequential)]
public unsafe struct SIAudioDeviceCapabilities
{
    public int sample_rate_count;
    public fixed double sample_rates[16];
    public int buffer_size_count;
    public fixed int buffer_sizes[16];
}

[StructLayout(LayoutKind.Sequential)]
public unsafe struct SIAudioStatus
{
    public byte is_running;
    public fixed byte input_device[128];
    public fixed byte output_device[128];
    public double sample_rate;
    public int buffer_size;
    public int input_channels;
    public int output_channels;
    public float cpu_load;
    public ulong dropout_count;
    public byte device_disconnected;
    public float peak_cpu_load;
    public ulong safety_clamp_count;
    public int input_latency_samples;
    public int output_latency_samples;
    public int max_plugin_latency_samples;
    public byte multicore_enabled;
    public int multicore_worker_count;
    public ulong workgroup_stall_count;
}

[StructLayout(LayoutKind.Sequential)]
public unsafe struct SIPluginInfo
{
    public fixed byte identifier[256];
    public fixed byte name[128];
    public fixed byte manufacturer[128];
    public fixed byte format[16];
    public fixed byte category[64];
    public byte is_instrument;
}

[StructLayout(LayoutKind.Sequential)]
public unsafe struct SISlotInfo
{
    public byte occupied;
    public fixed byte plugin_name[128];
    public fixed byte plugin_identifier[256];
    public fixed byte format[16];
    public byte bypassed;
    public byte deactivated;
    public int latency_samples;
    public float latency_ms;
    public byte has_editor;
}

[StructLayout(LayoutKind.Sequential)]
public unsafe struct SIChainMeter
{
    public float in_peak_l;
    public float in_peak_r;
    public float out_peak_l;
    public float out_peak_r;
    public byte in_clip;
    public byte out_clip;
    public int total_latency_samples;
    public float total_latency_ms;
}

[StructLayout(LayoutKind.Sequential)]
public unsafe struct SIPluginLoadDiagnostic
{
    public ulong request_id;
    public int chain_id;
    public int slot_index;
    public fixed byte plugin_name[128];
    public fixed byte plugin_identifier[256];
    public fixed byte format[16];
    public int phase;
    public int result;
    public int queue_ms;
    public int create_ms;
    public int prepare_ms;
    public int publish_ms;
    public int editor_ms;
    public int total_ms;
    public byte on_main_thread;
    public fixed byte error_message[256];
}

[StructLayout(LayoutKind.Sequential)]
public unsafe struct SIPeakHold
{
    public float in_max;
    public float out_max;
    public byte in_clipped;
    public byte out_clipped;
}

[StructLayout(LayoutKind.Sequential)]
public unsafe struct SIMasterMeters
{
    public int output_count;
    public fixed float output_peaks[NativeConstants.SI_MAX_OUTPUT_METERS];
    public fixed float output_peak_holds[NativeConstants.SI_MAX_OUTPUT_METERS];
    public fixed byte output_clips[NativeConstants.SI_MAX_OUTPUT_METERS];
    public fixed byte output_clamped[NativeConstants.SI_MAX_OUTPUT_METERS];
    public float pfl_peak_l;
    public float pfl_peak_r;
    public float pfl_peak_hold_l;
    public float pfl_peak_hold_r;
    public byte pfl_clip;
}

[StructLayout(LayoutKind.Sequential)]
public unsafe struct SIEditorGeometry
{
    public int width;
    public int height;
    public int min_width;
    public int min_height;
    public int max_width;
    public int max_height;
    public double fixed_aspect_ratio;
    public byte resizable;
}
