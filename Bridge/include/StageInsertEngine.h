#ifndef STAGE_INSERT_ENGINE_H
#define STAGE_INSERT_ENGINE_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct SIEngine SIEngine;
enum { SI_MAX_SLOTS_PER_CHAIN = 16 };
enum { SI_MAX_LINK_GROUPS = 4 };
#define SI_CHANNEL_UNASSIGNED (-1)

typedef struct {
    char name[128];
    int32_t input_channels;
    int32_t output_channels;
} SIAudioDeviceInfo;

typedef struct {
    int32_t sample_rate_count;
    double sample_rates[16];
    int32_t buffer_size_count;
    int32_t buffer_sizes[16];
} SIAudioDeviceCapabilities;

typedef struct {
    bool is_running;
    char input_device[128];
    char output_device[128];
    double sample_rate;
    int32_t buffer_size;
    int32_t input_channels;
    int32_t output_channels;
    float cpu_load;
    uint64_t dropout_count;
    bool device_disconnected;
    float peak_cpu_load;
    uint64_t safety_clamp_count;
    int32_t input_latency_samples;
    int32_t output_latency_samples;
    int32_t max_plugin_latency_samples;
    bool multicore_enabled;
    int32_t multicore_worker_count;
    uint64_t workgroup_stall_count;
} SIAudioStatus;

typedef struct {
    char identifier[256];
    char name[128];
    char manufacturer[128];
    char format[16];
    char category[64];
    bool is_instrument;
} SIPluginInfo;

typedef struct {
    bool occupied;
    char plugin_name[128];
    char plugin_identifier[256];
    char format[16];
    bool bypassed;
    bool deactivated;
    int32_t latency_samples;
    float latency_ms;
    bool has_editor;
} SISlotInfo;

typedef struct {
    float in_peak_l;
    float in_peak_r;
    float out_peak_l;
    float out_peak_r;
    bool in_clip;
    bool out_clip;
    int32_t total_latency_samples;
    float total_latency_ms;
} SIChainMeter;

/* Call the control API on the macOS main thread. Creating an engine does not open a device. */
SIEngine* si_engine_create(void);
void si_engine_destroy(SIEngine* engine);
int32_t si_engine_get_device_count(SIEngine* engine);
bool si_engine_get_device_info(SIEngine* engine, int32_t index, SIAudioDeviceInfo* out_info);
bool si_engine_start_default_device(SIEngine* engine);
/* NULL selects the default for that direction, and an empty string disables that direction.
   Use zero for the device's default rate or buffer size. */
bool si_engine_select_device(SIEngine* engine, const char* input_device_name, const char* output_device_name,
                             double sample_rate, int32_t buffer_size);
/* Uses the same device names as si_engine_select_device and does not open a device. */
bool si_engine_get_device_capabilities(SIEngine* engine, const char* input_device_name,
                                       const char* output_device_name, SIAudioDeviceCapabilities* out_caps);
bool si_engine_get_audio_status(SIEngine* engine, SIAudioStatus* out_status);
void si_engine_reset_dropouts(SIEngine* engine);
void si_engine_reset_peak_cpu(SIEngine* engine);
void si_engine_reset_safety_clamps(SIEngine* engine);
void si_engine_set_multicore_enabled(SIEngine* engine, bool enabled);
bool si_engine_get_multicore_enabled(SIEngine* engine);
void si_engine_set_global_bypass(SIEngine* engine, bool bypassed);
bool si_engine_get_global_bypass(SIEngine* engine);
int32_t si_engine_load_cached_plugins(SIEngine* engine);
int32_t si_engine_scan_apple_aus_fast(SIEngine* engine);
/* Returns plugin count, or -1 on error. */
int32_t si_engine_scan_plugins(SIEngine* engine, bool include_au, bool include_vst3);
/* Manifest and single-plugin scan return a count, or -1 on error. */
int32_t si_engine_write_scan_manifest(SIEngine* engine, bool include_au, bool include_vst3,
                                      bool include_cached, const char* manifest_path);
int32_t si_engine_scan_single_plugin(SIEngine* engine, const char* format_name, const char* candidate_id);
bool si_engine_blacklist_plugin(SIEngine* engine, const char* format_name, const char* candidate_id);
int32_t si_engine_get_blacklist_count(SIEngine* engine);
bool si_engine_clear_plugin_blacklist(SIEngine* engine);
bool si_engine_clear_plugin_cache(SIEngine* engine);
int32_t si_engine_get_plugin_count(SIEngine* engine);
bool si_engine_get_plugin_info(SIEngine* engine, int32_t index, SIPluginInfo* out_info);
/* Channel and slot indices are zero-based. Stereo uses the indicated channel and its successor.
   Pass SI_CHANNEL_UNASSIGNED (-1) to unassign either physical input or output. */
int32_t si_engine_add_chain(SIEngine* engine, const char* name, bool is_stereo, int32_t input_channel, int32_t output_channel);
/* Creates a summing bus. Pass SI_CHANNEL_UNASSIGNED (-1) to unassign its physical output.
   Returns its positive chain ID, or -1 on error. */
int32_t si_engine_add_bus(SIEngine* engine, const char* name, bool is_stereo, int32_t output_channel);
/* Routes an insert chain to a bus. Pass 0 to restore the chain's hardware output. */
bool si_engine_set_chain_output_bus(SIEngine* engine, int32_t chain_id, int32_t bus_id);
bool si_engine_remove_chain(SIEngine* engine, int32_t chain_id);
/* Configures link group group_index (0 .. SI_MAX_LINK_GROUPS-1).
   A chain belongs to at most one group; assigning it here removes it from any other group.
   Pass NULL or a count of 0 or 1 to clear that group. Negative counts are invalid. */
bool si_engine_set_link_group(SIEngine* engine, int32_t group_index, const int32_t* chain_ids,
                              int32_t count, bool sync_plugin_params);
/* Compatibility wrapper for group 0 with plugin parameter sync enabled. */
bool si_engine_set_linked_chains(SIEngine* engine, const int32_t* chain_ids, int32_t count);
/* Message thread only. Mirrors queued linked plugin parameter changes to matching peer slots. */
void si_engine_pump_link_events(SIEngine* engine);
/* Pass SI_CHANNEL_UNASSIGNED (-1) to unassign physical input or output. Bus input is ignored. */
bool si_engine_set_chain_routing(SIEngine* engine, int32_t chain_id, bool is_stereo, int32_t input_channel, int32_t output_channel);
bool si_engine_set_chain_params(SIEngine* engine, int32_t chain_id, float trim_db, bool invert_phase, bool muted, bool bypassed, float wet_dry);
/* Selects a stereo output pair starting at output_channel, or -1 to disable hardware output.
   Finite trim values are clamped to [-48, 12] dB. */
bool si_engine_set_pfl_bus(SIEngine* engine, int32_t output_channel, float trim_db);
/* Enables the pre-mute listen tap for an insert chain or a bus. */
bool si_engine_set_chain_pfl(SIEngine* engine, int32_t chain_id, bool enabled);
/* Fades out all listen taps. */
void si_engine_clear_all_pfl(SIEngine* engine);
bool si_engine_set_chain_name(SIEngine* engine, int32_t chain_id, const char* name);
/* Returns zero on success. A supplied error buffer is always NUL terminated. */
int32_t si_engine_load_plugin(SIEngine* engine, int32_t chain_id, int32_t slot_index, const char* plugin_identifier,
                              char* err_buf, int32_t err_buf_size);
/* Called on the macOS main/message thread. Result is zero on success.
   The error string is valid only for the duration of the callback. */
typedef void (*SILoadPluginCallback)(void* context, int32_t chain_id, int32_t slot_index,
                                     int32_t result, const char* error_message);
/* Returns true when accepted. Completion is delivered once while the engine and message queue are available.
   Unknown plugins report an asynchronous error. Invalid arguments return false without a callback.
   AUv2 and VST3 instantiate synchronously on the main thread and can be cancelled while queued.
   Timeout and mid-flight cancellation apply to asynchronous AUv3 instantiation. */
bool si_engine_load_plugin_async(SIEngine* engine, int32_t chain_id, int32_t slot_index,
                                 const char* plugin_identifier, SILoadPluginCallback callback, void* context);
typedef enum SILoadPhase {
    SI_LOAD_PHASE_IDLE = 0,
    SI_LOAD_PHASE_QUEUED = 1,
    SI_LOAD_PHASE_CREATING = 2,
    SI_LOAD_PHASE_PREPARING = 3,
    SI_LOAD_PHASE_PUBLISHING = 4,
    SI_LOAD_PHASE_OPENING_EDITOR = 5,
    SI_LOAD_PHASE_COMPLETED = 6,
    SI_LOAD_PHASE_FAILED = 7,
    SI_LOAD_PHASE_CANCELLED = 8,
    SI_LOAD_PHASE_TIMED_OUT = 9
} SILoadPhase;

typedef struct SIPluginLoadDiagnostic {
    uint64_t request_id;
    int32_t chain_id;
    int32_t slot_index;
    char plugin_name[128];
    char plugin_identifier[256];
    char format[16];
    int32_t phase;
    int32_t result;
    int32_t queue_ms, create_ms, prepare_ms, publish_ms, editor_ms, total_ms;
    bool on_main_thread;
    char error_message[256];
} SIPluginLoadDiagnostic;

/* Requests cancellation before publication. Async cancellation completes with result -2.
   AUv2 and VST3 main-thread instantiation can only be cancelled while queued;
   mid-flight cancellation applies to async AUv3. */
bool si_engine_cancel_plugin_load(SIEngine* engine, int32_t chain_id, int32_t slot_index);
/* Returns the newest active request for the slot. */
bool si_engine_get_slot_load_status(SIEngine* engine, int32_t chain_id, int32_t slot_index,
                                    SIPluginLoadDiagnostic* out_diag);
/* History is indexed newest first. Clearing history leaves active requests intact. */
int32_t si_engine_get_load_diagnostic_count(SIEngine* engine);
bool si_engine_get_load_diagnostic(SIEngine* engine, int32_t index, SIPluginLoadDiagnostic* out_diag);
void si_engine_clear_load_diagnostics(SIEngine* engine);

bool si_engine_move_slot(SIEngine* engine, int32_t from_chain_id, int32_t from_slot_index, int32_t to_chain_id, int32_t to_slot_index);
bool si_engine_unload_plugin(SIEngine* engine, int32_t chain_id, int32_t slot_index);
bool si_engine_set_slot_bypass(SIEngine* engine, int32_t chain_id, int32_t slot_index, bool bypassed);
bool si_engine_set_slot_deactivated(SIEngine* engine, int32_t chain_id, int32_t slot_index, bool deactivated);
/* Message thread only. Query with NULL to receive the required size; errors set it to -1. Maximum state size: 64 MiB. */
bool si_engine_get_slot_state(SIEngine*, int32_t chain_id, int32_t slot_index, uint8_t* out_buf, int32_t buf_size, int32_t* out_size);
bool si_engine_set_slot_state(SIEngine*, int32_t chain_id, int32_t slot_index, const uint8_t* data, int32_t size, char* err_buf, int32_t err_buf_size);
bool si_engine_get_slot_info(SIEngine* engine, int32_t chain_id, int32_t slot_index, SISlotInfo* out_info);
bool si_engine_open_slot_editor(SIEngine* engine, int32_t chain_id, int32_t slot_index, void* parent_ns_view,
                                int32_t* out_width, int32_t* out_height);
void si_engine_close_slot_editor(SIEngine* engine, int32_t chain_id, int32_t slot_index);
void si_engine_resize_slot_editor(SIEngine* engine, int32_t chain_id, int32_t slot_index, int32_t width, int32_t height);
bool si_engine_poll_chain_meter(SIEngine* engine, int32_t chain_id, SIChainMeter* out_meter);
void si_engine_reset_chain_clips(SIEngine* engine, int32_t chain_id);

typedef struct {
    float in_max, out_max;
    bool in_clipped, out_clipped;
} SIPeakHold;

enum { SI_PEAK_RESET_IN = 1u, SI_PEAK_RESET_OUT = 2u, SI_PEAK_RESET_BOTH = 3u };
bool si_engine_get_chain_peak_hold(SIEngine*, int32_t chain_id, SIPeakHold* out_peak);
bool si_engine_reset_chain_peaks(SIEngine*, int32_t chain_id, uint32_t mask);
void si_engine_reset_all_peaks(SIEngine*);

enum { SI_MAX_OUTPUT_METERS = 64 };

typedef struct {
    int32_t output_count;
    float output_peaks[SI_MAX_OUTPUT_METERS];
    float output_peak_holds[SI_MAX_OUTPUT_METERS];
    bool output_clips[SI_MAX_OUTPUT_METERS];
    bool output_clamped[SI_MAX_OUTPUT_METERS];
    float pfl_peak_l;
    float pfl_peak_r;
    float pfl_peak_hold_l;
    float pfl_peak_hold_r;
    bool pfl_clip;
} SIMasterMeters;

/* Poll consumes instantaneous peaks. Holds, clips, and clamp flags latch until reset. */
bool si_engine_poll_master_meters(SIEngine* engine, SIMasterMeters* out_meters);
void si_engine_reset_master_peaks(SIEngine* engine);

uint64_t si_engine_get_slot_instance_id(SIEngine*, int32_t chain_id, int32_t slot_index);
bool si_engine_reorder_slot(SIEngine*, int32_t chain_id, int32_t from_slot, int32_t to_slot);

enum {
    SI_COPY_ERR_INVALID_SOURCE = -1,
    SI_COPY_ERR_OCCUPIED = -2,
    SI_COPY_ERR_MISSING_PLUGIN = -3,
    SI_COPY_ERR_INCOMPATIBLE_LAYOUT = -4,
    SI_COPY_ERR_CREATE_FAILED = -5,
    SI_COPY_ERR_STATE_TOO_LARGE = -6,
    SI_COPY_ERR_INTERNAL = -7,
    SI_COPY_ERR_INVALID_DESTINATION = -8
};
/* Copy returns zero, duplicate returns a positive chain ID. Errors are negative.
   Run plugin and editor operations on the message thread. */
int32_t si_engine_copy_slot(SIEngine*, int32_t src_chain, int32_t src_slot, int32_t dst_chain,
                            int32_t dst_slot, bool allow_overwrite, char* error_buf, int32_t error_buf_size);
int32_t si_engine_copy_chain_slots(SIEngine*, int32_t src_chain, int32_t dst_chain, bool replace_existing,
                                   char* error_buf, int32_t error_buf_size);
int32_t si_engine_duplicate_chain(SIEngine*, int32_t src_chain, const char* new_name, int32_t input_channel,
                                  int32_t output_channel, char* error_buf, int32_t error_buf_size);

typedef struct {
    int32_t width, height, min_width, min_height, max_width, max_height;
    double fixed_aspect_ratio;
    bool resizable;
} SIEditorGeometry;

typedef void (*SIEditorBoundsCallback)(void* context, uint64_t instance_id, int32_t width, int32_t height);
bool si_engine_get_editor_geometry(SIEngine*, uint64_t instance_id, SIEditorGeometry* out_geom);
bool si_engine_constrain_editor_size(SIEngine*, uint64_t instance_id, int32_t proposed_width,
    int32_t proposed_height, bool stretching_left, bool stretching_top, bool stretching_right,
    bool stretching_bottom, int32_t* out_width, int32_t* out_height);
bool si_engine_set_editor_size(SIEngine*, uint64_t instance_id, int32_t width, int32_t height,
                               int32_t* out_actual_width, int32_t* out_actual_height);
void si_engine_set_editor_bounds_callback(SIEngine*, SIEditorBoundsCallback callback, void* context);
bool si_engine_close_editor_by_instance(SIEngine*, uint64_t instance_id);

#ifdef __cplusplus
}
#endif
#endif
