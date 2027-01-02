using System.Runtime.InteropServices;

namespace StageInsert.Interop;

[UnmanagedFunctionPointer(CallingConvention.Cdecl)]
public delegate void SILoadPluginCallback(nint context, int chain_id, int slot_index,
    int result, [MarshalAs(UnmanagedType.LPUTF8Str)] string? error_message);

[UnmanagedFunctionPointer(CallingConvention.Cdecl)]
public delegate void SIEditorBoundsCallback(nint context, ulong instance_id, int width, int height);

internal static unsafe class NativeMethods
{
    internal const string LibraryName = "StageInsertEngine";

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    internal static extern nint si_engine_create();

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    internal static extern void si_engine_destroy(nint engine);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    internal static extern int si_engine_get_device_count(EngineHandle engine);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool si_engine_get_device_info(EngineHandle engine, int index,
        SIAudioDeviceInfo* out_info);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool si_engine_start_default_device(EngineHandle engine);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool si_engine_select_device(EngineHandle engine,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string? input_device_name,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string? output_device_name, double sample_rate, int buffer_size);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool si_engine_get_device_capabilities(EngineHandle engine,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string? input_device_name,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string? output_device_name, SIAudioDeviceCapabilities* out_caps);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool si_engine_get_audio_status(EngineHandle engine, SIAudioStatus* out_status);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    internal static extern void si_engine_reset_dropouts(EngineHandle engine);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    internal static extern void si_engine_reset_peak_cpu(EngineHandle engine);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    internal static extern void si_engine_reset_safety_clamps(EngineHandle engine);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    internal static extern void si_engine_set_multicore_enabled(EngineHandle engine,
        [MarshalAs(UnmanagedType.I1)] bool enabled);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool si_engine_get_multicore_enabled(EngineHandle engine);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    internal static extern void si_engine_set_global_bypass(EngineHandle engine,
        [MarshalAs(UnmanagedType.I1)] bool bypassed);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool si_engine_get_global_bypass(EngineHandle engine);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    internal static extern int si_engine_load_cached_plugins(EngineHandle engine);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    internal static extern int si_engine_scan_apple_aus_fast(EngineHandle engine);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    internal static extern int si_engine_scan_plugins(EngineHandle engine,
        [MarshalAs(UnmanagedType.I1)] bool include_au, [MarshalAs(UnmanagedType.I1)] bool include_vst3);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    internal static extern int si_engine_write_scan_manifest(EngineHandle engine,
        [MarshalAs(UnmanagedType.I1)] bool include_au, [MarshalAs(UnmanagedType.I1)] bool include_vst3,
        [MarshalAs(UnmanagedType.I1)] bool include_cached,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string? manifest_path);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    internal static extern int si_engine_scan_single_plugin(EngineHandle engine,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string? format_name,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string? candidate_id);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool si_engine_blacklist_plugin(EngineHandle engine,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string? format_name,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string? candidate_id);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    internal static extern int si_engine_get_blacklist_count(EngineHandle engine);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool si_engine_clear_plugin_blacklist(EngineHandle engine);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool si_engine_clear_plugin_cache(EngineHandle engine);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    internal static extern int si_engine_get_plugin_count(EngineHandle engine);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool si_engine_get_plugin_info(EngineHandle engine, int index, SIPluginInfo* out_info);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    internal static extern int si_engine_add_chain(EngineHandle engine,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string? name, [MarshalAs(UnmanagedType.I1)] bool is_stereo,
        int input_channel, int output_channel);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    internal static extern int si_engine_add_bus(EngineHandle engine,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string? name, [MarshalAs(UnmanagedType.I1)] bool is_stereo,
        int output_channel);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool si_engine_set_chain_output_bus(EngineHandle engine, int chain_id, int bus_id);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool si_engine_remove_chain(EngineHandle engine, int chain_id);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool si_engine_set_link_group(EngineHandle engine, int group_index, int* chain_ids,
        int count, [MarshalAs(UnmanagedType.I1)] bool sync_plugin_params);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool si_engine_set_linked_chains(EngineHandle engine, int* chain_ids, int count);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    internal static extern void si_engine_pump_link_events(EngineHandle engine);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool si_engine_set_chain_routing(EngineHandle engine, int chain_id,
        [MarshalAs(UnmanagedType.I1)] bool is_stereo, int input_channel, int output_channel);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool si_engine_set_chain_params(EngineHandle engine, int chain_id, float trim_db,
        [MarshalAs(UnmanagedType.I1)] bool invert_phase, [MarshalAs(UnmanagedType.I1)] bool muted,
        [MarshalAs(UnmanagedType.I1)] bool bypassed, float wet_dry);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool si_engine_set_pfl_bus(EngineHandle engine, int output_channel, float trim_db);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool si_engine_set_chain_pfl(EngineHandle engine, int chain_id,
        [MarshalAs(UnmanagedType.I1)] bool enabled);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    internal static extern void si_engine_clear_all_pfl(EngineHandle engine);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool si_engine_set_chain_name(EngineHandle engine, int chain_id,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string? name);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    internal static extern int si_engine_load_plugin(EngineHandle engine, int chain_id, int slot_index,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string? plugin_identifier, byte* err_buf, int err_buf_size);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool si_engine_load_plugin_async(EngineHandle engine, int chain_id, int slot_index,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string? plugin_identifier, SILoadPluginCallback callback, nint context);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool si_engine_cancel_plugin_load(EngineHandle engine, int chain_id, int slot_index);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool si_engine_get_slot_load_status(EngineHandle engine, int chain_id, int slot_index,
        SIPluginLoadDiagnostic* out_diag);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    internal static extern int si_engine_get_load_diagnostic_count(EngineHandle engine);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool si_engine_get_load_diagnostic(EngineHandle engine, int index,
        SIPluginLoadDiagnostic* out_diag);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    internal static extern void si_engine_clear_load_diagnostics(EngineHandle engine);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool si_engine_move_slot(EngineHandle engine, int from_chain_id, int from_slot_index,
        int to_chain_id, int to_slot_index);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool si_engine_unload_plugin(EngineHandle engine, int chain_id, int slot_index);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool si_engine_set_slot_bypass(EngineHandle engine, int chain_id, int slot_index,
        [MarshalAs(UnmanagedType.I1)] bool bypassed);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool si_engine_set_slot_deactivated(EngineHandle engine, int chain_id, int slot_index,
        [MarshalAs(UnmanagedType.I1)] bool deactivated);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool si_engine_get_slot_state(EngineHandle engine, int chain_id, int slot_index,
        byte* out_buf, int buf_size, int* out_size);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool si_engine_set_slot_state(EngineHandle engine, int chain_id, int slot_index,
        byte* data, int size, byte* err_buf, int err_buf_size);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool si_engine_get_slot_info(EngineHandle engine, int chain_id, int slot_index,
        SISlotInfo* out_info);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool si_engine_open_slot_editor(EngineHandle engine, int chain_id, int slot_index,
        nint parent_ns_view, int* out_width, int* out_height);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    internal static extern void si_engine_close_slot_editor(EngineHandle engine, int chain_id, int slot_index);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    internal static extern void si_engine_resize_slot_editor(EngineHandle engine, int chain_id, int slot_index,
        int width, int height);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool si_engine_poll_chain_meter(EngineHandle engine, int chain_id,
        SIChainMeter* out_meter);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    internal static extern void si_engine_reset_chain_clips(EngineHandle engine, int chain_id);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool si_engine_get_chain_peak_hold(EngineHandle engine, int chain_id,
        SIPeakHold* out_peak);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool si_engine_reset_chain_peaks(EngineHandle engine, int chain_id, uint mask);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    internal static extern void si_engine_reset_all_peaks(EngineHandle engine);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool si_engine_poll_master_meters(EngineHandle engine, SIMasterMeters* out_meters);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    internal static extern void si_engine_reset_master_peaks(EngineHandle engine);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    internal static extern ulong si_engine_get_slot_instance_id(EngineHandle engine, int chain_id, int slot_index);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool si_engine_reorder_slot(EngineHandle engine, int chain_id, int from_slot,
        int to_slot);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    internal static extern int si_engine_copy_slot(EngineHandle engine, int src_chain, int src_slot, int dst_chain,
        int dst_slot, [MarshalAs(UnmanagedType.I1)] bool allow_overwrite, byte* error_buf, int error_buf_size);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    internal static extern int si_engine_copy_chain_slots(EngineHandle engine, int src_chain, int dst_chain,
        [MarshalAs(UnmanagedType.I1)] bool replace_existing, byte* error_buf, int error_buf_size);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    internal static extern int si_engine_duplicate_chain(EngineHandle engine, int src_chain,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string? new_name, int input_channel, int output_channel,
        byte* error_buf, int error_buf_size);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool si_engine_get_editor_geometry(EngineHandle engine, ulong instance_id,
        SIEditorGeometry* out_geom);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool si_engine_constrain_editor_size(EngineHandle engine, ulong instance_id,
        int proposed_width, int proposed_height, [MarshalAs(UnmanagedType.I1)] bool stretching_left,
        [MarshalAs(UnmanagedType.I1)] bool stretching_top, [MarshalAs(UnmanagedType.I1)] bool stretching_right,
        [MarshalAs(UnmanagedType.I1)] bool stretching_bottom, int* out_width, int* out_height);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool si_engine_set_editor_size(EngineHandle engine, ulong instance_id, int width,
        int height, int* out_actual_width, int* out_actual_height);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    internal static extern void si_engine_set_editor_bounds_callback(EngineHandle engine,
        SIEditorBoundsCallback? callback, nint context);

    [DllImport(LibraryName, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.I1)]
    internal static extern bool si_engine_close_editor_by_instance(EngineHandle engine, ulong instance_id);
}
