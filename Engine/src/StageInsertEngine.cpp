#include "EngineCore.h"
#include <algorithm>
#include <cmath>
#include <type_traits>

namespace
{
template <int Error = 0, bool LockControl = true, typename Operation>
auto withEngine(SIEngine* engine, Operation operation) noexcept
    -> std::invoke_result_t<Operation, si::EngineCore&>
{
    try
    {
        if (engine)
        {
            if constexpr (LockControl)
            {
                std::lock_guard lock(engine->core.controlMutex);
                return operation(engine->core);
            }
            return operation(engine->core);
        }
    }
    catch (...)
    {
        // C callers cannot handle C++ exceptions.
    }
    using Result = std::invoke_result_t<Operation, si::EngineCore&>;
    if constexpr (Error != 0)
        return Error;
    else if constexpr (std::is_void_v<Result>)
        return;
    else
        return Result{};
}

void copyError(char* buffer, int32_t size, const juce::String& error)
{
    if (buffer && size > 0)
        error.copyToUTF8(buffer, static_cast<size_t>(size));
}
}

SIEngine* si_engine_create(void)
{
    try { return new SIEngine; }
    catch (...) { return nullptr; }
}

void si_engine_destroy(SIEngine* engine) { delete engine; }

int32_t si_engine_get_device_count(SIEngine* engine)
{
    return withEngine(engine, [](auto& core) { return core.deviceNames().size(); });
}

bool si_engine_get_device_info(SIEngine* engine, int32_t index, SIAudioDeviceInfo* info)
{
    return info && withEngine(engine, [&](auto& core) { return core.deviceInfo(index, *info); });
}

bool si_engine_start_default_device(SIEngine* engine)
{
    return si_engine_select_device(engine, nullptr, nullptr, 0.0, 0);
}

bool si_engine_select_device(SIEngine* engine, const char* input, const char* output, double rate, int32_t size)
{
    return withEngine(engine, [&](auto& core) { return core.selectDevice(input, output, rate, size); });
}

bool si_engine_get_device_capabilities(SIEngine* engine, const char* input, const char* output,
                                       SIAudioDeviceCapabilities* caps)
{
    return caps && withEngine(engine, [&](auto& core) { return core.deviceCapabilities(input, output, *caps); });
}

bool si_engine_get_audio_status(SIEngine* engine, SIAudioStatus* status)
{
    return status && withEngine(engine, [&](auto& core) { core.audioStatus(*status); return true; });
}

void si_engine_reset_dropouts(SIEngine* engine)
{
    withEngine(engine, [](auto& core) { core.resetDropouts(); });
}

void si_engine_reset_peak_cpu(SIEngine* engine)
{
    withEngine(engine, [](auto& core) { core.resetPeakCpu(); });
}

void si_engine_reset_safety_clamps(SIEngine* engine)
{
    withEngine(engine, [](auto& core) { core.resetSafetyClamps(); });
}

void si_engine_set_multicore_enabled(SIEngine* engine, bool enabled)
{
    withEngine(engine, [&](auto& core) { core.setMulticoreEnabled(enabled); });
}

bool si_engine_get_multicore_enabled(SIEngine* engine)
{
    return withEngine(engine, [](auto& core) { return core.getMulticoreEnabled(); });
}

void si_engine_set_global_bypass(SIEngine* engine, bool bypassed)
{
    withEngine(engine, [&](auto& core) { core.graph.globalBypass.store(bypassed, std::memory_order_relaxed); });
}

bool si_engine_get_global_bypass(SIEngine* engine)
{
    return withEngine(engine, [](auto& core) { return core.graph.globalBypass.load(std::memory_order_relaxed); });
}

bool si_engine_set_pfl_bus(SIEngine* engine, int32_t outputChannel, float trimDb)
{
    return withEngine<0, false>(engine, [&](auto& core) { return core.setPflBus(outputChannel, trimDb); });
}

bool si_engine_set_chain_pfl(SIEngine* engine, int32_t chainId, bool enabled)
{
    return withEngine<0, false>(engine, [&](auto& core) { return core.setChainPfl(chainId, enabled); });
}

void si_engine_clear_all_pfl(SIEngine* engine)
{
    withEngine<0, false>(engine, [](auto& core) { core.clearAllPfl(); });
}

int32_t si_engine_load_cached_plugins(SIEngine* engine)
{
    return withEngine(engine, [](auto& core) { return core.plugins.loadCache(); });
}

int32_t si_engine_scan_apple_aus_fast(SIEngine* engine)
{
    return withEngine(engine, [](auto& core) { return core.plugins.scanAppleAUsFast(); });
}

int32_t si_engine_scan_plugins(SIEngine* engine, bool includeAU, bool includeVST3)
{
    return withEngine<-1>(engine, [&](auto& core) { return core.plugins.scan(includeAU, includeVST3); });
}

int32_t si_engine_write_scan_manifest(SIEngine* engine, bool includeAU, bool includeVST3,
                                      bool includeCached, const char* path)
{
    return withEngine<-1>(engine, [&](auto& core) {
        return core.plugins.writeScanManifest(includeAU, includeVST3, includeCached, path);
    });
}

int32_t si_engine_scan_single_plugin(SIEngine* engine, const char* format, const char* candidate)
{
    return withEngine<-1>(engine, [&](auto& core) { return core.plugins.scanSinglePlugin(format, candidate); });
}

bool si_engine_blacklist_plugin(SIEngine* engine, const char* format, const char* candidate)
{
    return withEngine(engine, [&](auto& core) { return core.plugins.blacklistPlugin(format, candidate); });
}

int32_t si_engine_get_blacklist_count(SIEngine* engine)
{
    return withEngine(engine, [](auto& core) { return core.plugins.blacklistCount(); });
}

bool si_engine_clear_plugin_blacklist(SIEngine* engine)
{
    return withEngine(engine, [](auto& core) { return core.plugins.clearBlacklist(); });
}

bool si_engine_clear_plugin_cache(SIEngine* engine)
{
    return withEngine(engine, [](auto& core) { return core.plugins.clearCache(); });
}

int32_t si_engine_get_plugin_count(SIEngine* engine)
{
    return withEngine(engine, [](auto& core) { return core.plugins.count(); });
}

bool si_engine_get_plugin_info(SIEngine* engine, int32_t index, SIPluginInfo* info)
{
    return info && withEngine(engine, [&](auto& core)
    {
        const auto descriptions = core.plugins.descriptions();
        if (index < 0 || index >= descriptions.size())
            return false;
        const auto& plugin = descriptions.getReference(index);
        *info = {};
        si::copyString(info->identifier, plugin.createIdentifierString());
        si::copyString(info->name, plugin.name);
        si::copyString(info->manufacturer, plugin.manufacturerName);
        si::copyString(info->format, plugin.pluginFormatName);
        si::copyString(info->category, plugin.category);
        info->is_instrument = plugin.isInstrument;
        return true;
    });
}

int32_t si_engine_add_chain(SIEngine* engine, const char* name, bool stereo, int32_t input, int32_t output)
{
    return withEngine(engine, [&](auto& core) { return core.addChain(name, stereo, input, output); });
}

int32_t si_engine_add_bus(SIEngine* engine, const char* name, bool stereo, int32_t output)
{
    return withEngine<-1>(engine, [&](auto& core) { return core.addBus(name, stereo, output); });
}

bool si_engine_set_chain_output_bus(SIEngine* engine, int32_t chainId, int32_t busId)
{
    return withEngine(engine, [&](auto& core) { return core.setChainOutputBus(chainId, busId); });
}

bool si_engine_remove_chain(SIEngine* engine, int32_t id)
{
    return withEngine(engine, [&](auto& core) { return core.removeChain(id); });
}

bool si_engine_set_linked_chains(SIEngine* engine, const int32_t* chainIds, int32_t count)
{
    return withEngine(engine, [&](auto& core) { return core.setLinkedChains(chainIds, count); });
}

bool si_engine_set_link_group(SIEngine* engine, int32_t groupIndex, const int32_t* chainIds,
                              int32_t count, bool syncPluginParams)
{
    return withEngine(engine, [&](auto& core) { return core.setLinkGroup(groupIndex, chainIds, count, syncPluginParams); });
}

void si_engine_pump_link_events(SIEngine* engine)
{
    try
    {
        if (engine)
            engine->core.pumpLinkEvents();
    }
    catch (...)
    {
        // C callers cannot handle C++ exceptions.
    }
}

bool si_engine_set_chain_routing(SIEngine* engine, int32_t id, bool stereo, int32_t input, int32_t output)
{
    return withEngine(engine, [&](auto& core) { return core.routeChain(id, stereo, input, output); });
}

bool si_engine_set_chain_params(SIEngine* engine, int32_t id, float trimDb, bool invert, bool muted,
                                bool bypassed, float wetDry)
{
    if (!std::isfinite(trimDb) || !std::isfinite(wetDry))
        return false;
    const auto trim = std::pow(10.0f, trimDb / 20.0f);
    if (!std::isfinite(trim))
        return false;
    return withEngine(engine, [&](auto& core)
    {
        const auto* chain = core.findChain(id);
        if (!chain)
            return false;
        auto& state = *chain->state;
        state.trim.store(trim, std::memory_order_relaxed);
        state.polarity.store(invert ? -1.0f : 1.0f, std::memory_order_relaxed);
        state.muted.store(muted, std::memory_order_relaxed);
        state.bypassed.store(bypassed, std::memory_order_relaxed);
        state.wetDry.store(std::clamp(wetDry, 0.0f, 1.0f), std::memory_order_relaxed);
        return true;
    });
}

bool si_engine_set_chain_name(SIEngine* engine, int32_t id, const char* name)
{
    return withEngine(engine, [&](auto& core) { return core.nameChain(id, name); });
}

int32_t si_engine_load_plugin(SIEngine* engine, int32_t id, int32_t index, const char* identifier,
                              char* buffer, int32_t size)
{
    try
    {
        juce::String error;
        if (!engine)
            error = "Invalid engine.";
        const auto loaded = engine && engine->core.loadPlugin(id, index, identifier, error);
        copyError(buffer, size, error);
        return loaded ? 0 : -1;
    }
    catch (...)
    {
        copyError(buffer, size, "Plugin loading failed.");
        return -1;
    }
}

bool si_engine_load_plugin_async(SIEngine* engine, int32_t id, int32_t index, const char* identifier,
                                 SILoadPluginCallback callback, void* context)
{
    try
    {
        return engine && callback && engine->core.loadPluginAsync(id, index, identifier,
            [callback, context](int32_t chain, int32_t slot, int32_t result, const juce::String& error)
            {
                callback(context, chain, slot, result, error.toRawUTF8());
            });
    }
    catch (...)
    {
        return false;
    }
}

bool si_engine_cancel_plugin_load(SIEngine* engine, int32_t id, int32_t index)
{
    return withEngine<0, false>(engine, [&](auto& core) { return core.cancelPluginLoad(id, index); });
}

bool si_engine_get_slot_load_status(SIEngine* engine, int32_t id, int32_t index, SIPluginLoadDiagnostic* out)
{
    return out && withEngine<0, false>(engine, [&](auto& core) { return core.loadDiagnostics.status(id, index, *out); });
}

int32_t si_engine_get_load_diagnostic_count(SIEngine* engine)
{
    return withEngine<0, false>(engine, [](auto& core) { return core.loadDiagnostics.size(); });
}

bool si_engine_get_load_diagnostic(SIEngine* engine, int32_t index, SIPluginLoadDiagnostic* out)
{
    return out && withEngine<0, false>(engine, [&](auto& core) { return core.loadDiagnostics.get(index, *out); });
}

void si_engine_clear_load_diagnostics(SIEngine* engine)
{
    withEngine<0, false>(engine, [](auto& core) { core.loadDiagnostics.clear(); });
}

bool si_engine_unload_plugin(SIEngine* engine, int32_t id, int32_t index)
{
    return withEngine(engine, [&](auto& core) { return core.unloadPlugin(id, index); });
}

bool si_engine_move_slot(SIEngine* engine, int32_t fromId, int32_t fromIndex, int32_t toId, int32_t toIndex)
{
    return withEngine(engine, [&](auto& core) { return core.moveSlot(fromId, fromIndex, toId, toIndex); });
}

bool si_engine_set_slot_bypass(SIEngine* engine, int32_t id, int32_t index, bool bypassed)
{
    return withEngine(engine, [&](auto& core)
    {
        auto* slot = core.findSlot(id, index);
        if (!slot)
            return false;
        slot->bypassed.store(bypassed, std::memory_order_relaxed);
        return true;
    });
}

bool si_engine_set_slot_deactivated(SIEngine* engine, int32_t id, int32_t index, bool deactivated)
{
    return withEngine(engine, [&](auto& core) { return core.setSlotDeactivated(id, index, deactivated); });
}

bool si_engine_get_slot_info(SIEngine* engine, int32_t id, int32_t index, SISlotInfo* info)
{
    return info && withEngine(engine, [&](auto& core)
    {
        if (index < 0 || index >= SI_MAX_SLOTS_PER_CHAIN || !core.findChain(id))
            return false;
        *info = {};
        if (const auto* slot = core.findSlot(id, index))
        {
            info->occupied = true;
            si::copyString(info->plugin_name, slot->name);
            si::copyString(info->plugin_identifier, slot->pluginIdentifier);
            si::copyString(info->format, slot->format);
            info->bypassed = slot->bypassed.load(std::memory_order_relaxed);
            info->deactivated = slot->deactivated.load(std::memory_order_relaxed);
            const auto liveLatency = slot->currentLatency();
            info->latency_samples = liveLatency;
            info->latency_ms = core.toMilliseconds(liveLatency);
            info->has_editor = slot->hasEditor;
        }
        return true;
    });
}

namespace
{
bool isMessageThread()
{
    auto* mm = juce::MessageManager::getInstanceWithoutCreating();
    return mm == nullptr || mm->isThisTheMessageThread();
}
}

bool si_engine_get_slot_state(SIEngine* engine, int32_t id, int32_t index, uint8_t* buffer, int32_t size, int32_t* outSize)
{
    if (!outSize) return false;
    *outSize = -1;
    if (!isMessageThread() || size < 0) return false;
    return withEngine(engine, [&](auto& core) {
        juce::MemoryBlock state; juce::String error;
        if (!core.getSlotState(id, index, state, error)) return false;
        *outSize = static_cast<int32_t>(state.getSize());
        if (!buffer || size < *outSize) return false;
        if (*outSize) std::memcpy(buffer, state.getData(), state.getSize());
        return true;
    });
}

bool si_engine_set_slot_state(SIEngine* engine, int32_t id, int32_t index, const uint8_t* data, int32_t size, char* buffer, int32_t bufferSize)
{
    juce::String error;
    bool result = false;
    if (isMessageThread() && size >= 0 && (data || size == 0))
        result = withEngine(engine, [&](auto& core) { return core.setSlotState(id, index, data, static_cast<size_t>(size), error); });
    if (!result && error.isEmpty()) error = "Invalid engine, thread or state";
    copyError(buffer, bufferSize, error);
    return result;
}

bool si_engine_open_slot_editor(SIEngine* engine, int32_t id, int32_t index, void* parent,
                                int32_t* width, int32_t* height)
{
    return isMessageThread() && parent && width && height && withEngine(engine, [&](auto& core)
    {
        return core.openSlotEditor(id, index, parent, *width, *height);
    });
}

void si_engine_close_slot_editor(SIEngine* engine, int32_t id, int32_t index)
{
    if (!isMessageThread())
        return;
    withEngine(engine, [&](auto& core)
    {
        if (auto* slot = core.findSlot(id, index))
            slot->closeEditor();
    });
}

void si_engine_resize_slot_editor(SIEngine* engine, int32_t id, int32_t index, int32_t width, int32_t height)
{
    if (!isMessageThread())
        return;
    withEngine(engine, [&](auto& core)
    {
        if (auto* slot = core.findSlot(id, index); slot && slot->session)
            slot->session->resize(width, height);
    });
}

bool si_engine_poll_chain_meter(SIEngine* engine, int32_t id, SIChainMeter* meter)
{
    return meter && withEngine(engine, [&](auto& core)
    {
        const auto* chain = core.findChain(id);
        if (!chain)
            return false;
        const auto& state = *chain->state;
        const auto latency = chain->latency();
        *meter = {state.inPeak[0].load(std::memory_order_relaxed), state.inPeak[1].load(std::memory_order_relaxed),
                  state.outPeak[0].load(std::memory_order_relaxed), state.outPeak[1].load(std::memory_order_relaxed),
                  state.inHold.read() >= 1.0f, state.outHold.read() >= 1.0f,
                  latency, core.toMilliseconds(latency)};
        return true;
    });
}

void si_engine_reset_chain_clips(SIEngine* engine, int32_t id)
{
    si_engine_reset_chain_peaks(engine, id, SI_PEAK_RESET_BOTH);
}

bool si_engine_get_chain_peak_hold(SIEngine* engine, int id, SIPeakHold* peak)
{
    return peak && withEngine(engine, [&](auto& core)
    {
        const auto* chain = core.findChain(id);
        if (!chain)
            return false;
        const auto in = chain->state->inHold.read(), out = chain->state->outHold.read();
        *peak = {in, out, in >= 1.0f, out >= 1.0f};
        return true;
    });
}

bool si_engine_reset_chain_peaks(SIEngine* engine, int id, uint32_t mask)
{
    return withEngine(engine, [&](auto& core)
    {
        const auto* chain = core.findChain(id);
        if (!chain || !mask || (mask & ~SI_PEAK_RESET_BOTH))
            return false;
        if (mask & SI_PEAK_RESET_IN)
            chain->state->inHold.reset();
        if (mask & SI_PEAK_RESET_OUT)
            chain->state->outHold.reset();
        return true;
    });
}

void si_engine_reset_all_peaks(SIEngine* engine)
{
    withEngine(engine, [](auto& core)
    {
        for (auto& chain : core.graph.current().chains)
        {
            chain.state->inHold.reset();
            chain.state->outHold.reset();
        }
        core.resetMasterPeaks();
    });
}

bool si_engine_poll_master_meters(SIEngine* engine, SIMasterMeters* out_meters)
{
    return out_meters && withEngine(engine, [&](auto& core)
    {
        core.pollMasterMeters(*out_meters);
        return true;
    });
}

void si_engine_reset_master_peaks(SIEngine* engine)
{
    withEngine<0, false>(engine, [](auto& core) { core.resetMasterPeaks(); });
}

uint64_t si_engine_get_slot_instance_id(SIEngine* engine, int id, int index)
{
    return withEngine(engine, [&](auto& core)
    {
        auto* slot = core.findSlot(id, index);
        return slot ? slot->instanceID : uint64_t{};
    });
}

bool si_engine_reorder_slot(SIEngine* engine, int id, int from, int to)
{
    return withEngine(engine, [&](auto& core) { return core.reorderSlot(id, from, to); });
}

namespace
{
int copyResult(SIEngine* engine, char* buffer, int size, auto operation)
{
    const int code = withEngine<SI_COPY_ERR_INTERNAL>(engine, operation);
    const char* message = "";
    switch (code)
    {
        case SI_COPY_ERR_INVALID_SOURCE: message = "Invalid source."; break;
        case SI_COPY_ERR_INVALID_DESTINATION: message = "Invalid destination."; break;
        case SI_COPY_ERR_OCCUPIED: message = "Destination occupied."; break;
        case SI_COPY_ERR_MISSING_PLUGIN: message = "Plugin not found."; break;
        case SI_COPY_ERR_INCOMPATIBLE_LAYOUT: message = "Incompatible bus layout."; break;
        case SI_COPY_ERR_CREATE_FAILED: message = "Plugin creation failed."; break;
        case SI_COPY_ERR_STATE_TOO_LARGE: message = "Plugin state exceeds 64 MiB."; break;
        case SI_COPY_ERR_INTERNAL: message = "Plugin copy failed."; break;
    }
    if (buffer && size > 0)
        std::snprintf(buffer, size, "%s", message);
    return code;
}
}

int si_engine_copy_slot(SIEngine* engine, int src, int from, int dst, int to, bool overwrite, char* buf, int size)
{
    return copyResult(engine, buf, size, [&](auto& core) { return core.copySlot(src, from, dst, to, overwrite); });
}

int si_engine_copy_chain_slots(SIEngine* engine, int src, int dst, bool replace, char* buf, int size)
{
    return copyResult(engine, buf, size, [&](auto& core) { return core.copyChainSlots(src, dst, replace); });
}

int si_engine_duplicate_chain(SIEngine* engine, int src, const char* name, int in, int out, char* buf, int size)
{
    return copyResult(engine, buf, size, [&](auto& core) { return core.duplicateChain(src, name, in, out); });
}

bool si_engine_get_editor_geometry(SIEngine* engine, uint64_t id, SIEditorGeometry* geometry)
{
    return isMessageThread() && geometry && withEngine(engine, [&](auto& core)
    {
        auto* slot = core.findInstance(id);
        if (!slot || !slot->session)
            return false;
        *geometry = slot->session->geometry();
        return true;
    });
}

bool si_engine_constrain_editor_size(SIEngine* engine, uint64_t id, int w, int h, bool left, bool top,
                                     bool right, bool bottom, int* width, int* height)
{
    return isMessageThread() && width && height && withEngine(engine, [&](auto& core)
    {
        auto* slot = core.findInstance(id);
        if (!slot || !slot->session || !slot->session->constrain(w, h, left, top, right, bottom))
            return false;
        *width = w;
        *height = h;
        return true;
    });
}

bool si_engine_set_editor_size(SIEngine* engine, uint64_t id, int w, int h, int* width, int* height)
{
    return isMessageThread() && width && height && withEngine(engine, [&](auto& core)
    {
        auto* slot = core.findInstance(id);
        if (!slot || !slot->session || !slot->session->resize(w, h))
            return false;
        *width = w;
        *height = h;
        return true;
    });
}

void si_engine_set_editor_bounds_callback(SIEngine* engine, SIEditorBoundsCallback callback, void* context)
{
    if (!isMessageThread())
        return;
    withEngine(engine, [&](auto& core) { core.editorCallback = {callback, context}; });
}

bool si_engine_close_editor_by_instance(SIEngine* engine, uint64_t id)
{
    return isMessageThread() && withEngine(engine, [&](auto& core)
    {
        auto* slot = core.findInstance(id);
        if (!slot || !slot->editor)
            return false;
        slot->closeEditor();
        return true;
    });
}
