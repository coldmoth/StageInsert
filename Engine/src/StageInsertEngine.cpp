#include "EngineCore.h"
#include <algorithm>
#include <cmath>
#include <type_traits>

struct SIEngine
{
    juce::ScopedJuceInitialiser_GUI gui;
    si::EngineCore core;
};

namespace
{
template <int Error = 0, typename Operation>
auto withEngine(SIEngine* engine, Operation operation) noexcept
    -> std::invoke_result_t<Operation, si::EngineCore&>
{
    try
    {
        if (engine)
            return operation(engine->core);
    }
    catch (...)
    {
        // C callers cannot handle C++ exceptions.
    }
    if constexpr (Error != 0)
        return Error;
    else
        return std::invoke_result_t<Operation, si::EngineCore&>{};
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

void si_engine_set_global_bypass(SIEngine* engine, bool bypassed)
{
    withEngine(engine, [&](auto& core) { core.graph.globalBypass.store(bypassed, std::memory_order_relaxed); });
}

bool si_engine_get_global_bypass(SIEngine* engine)
{
    return withEngine(engine, [](auto& core) { return core.graph.globalBypass.load(std::memory_order_relaxed); });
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
    return withEngine(engine, [&](auto& core) { return core.plugins.scan(includeAU, includeVST3); });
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

bool si_engine_remove_chain(SIEngine* engine, int32_t id)
{
    return withEngine(engine, [&](auto& core) { return core.removeChain(id); });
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

bool si_engine_unload_plugin(SIEngine* engine, int32_t id, int32_t index)
{
    return withEngine(engine, [&](auto& core) { return core.unloadPlugin(id, index); });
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
            si::copyString(info->format, slot->format);
            info->bypassed = slot->bypassed.load(std::memory_order_relaxed);
            const auto liveLatency = slot->currentLatency();
            info->latency_samples = liveLatency;
            info->latency_ms = core.toMilliseconds(liveLatency);
            info->has_editor = slot->hasEditor;
        }
        return true;
    });
}

bool si_engine_open_slot_editor(SIEngine* engine, int32_t id, int32_t index, void* parent,
                                int32_t* width, int32_t* height)
{
    return parent && width && height && withEngine(engine, [&](auto& core)
    {
        auto* slot = core.findSlot(id, index);
        if (!slot || !slot->hasEditor)
            return false;
        if (!slot->editor)
            slot->editor.reset(slot->processor->createEditorAndMakeActive());
        if (!slot->editor)
            return false;
        slot->editor->removeFromDesktop();
        slot->editor->addToDesktop(0, parent);
        slot->editor->setVisible(true);
        *width = slot->editor->getWidth();
        *height = slot->editor->getHeight();
        return true;
    });
}

void si_engine_close_slot_editor(SIEngine* engine, int32_t id, int32_t index)
{
    withEngine(engine, [&](auto& core)
    {
        if (auto* slot = core.findSlot(id, index))
            slot->closeEditor();
    });
}

void si_engine_resize_slot_editor(SIEngine* engine, int32_t id, int32_t index, int32_t width, int32_t height)
{
    withEngine(engine, [&](auto& core)
    {
        if (auto* slot = core.findSlot(id, index); slot && slot->editor && width > 0 && height > 0)
            slot->editor->setSize(width, height);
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
                  state.inClip.load(std::memory_order_relaxed), state.outClip.load(std::memory_order_relaxed),
                  latency, core.toMilliseconds(latency)};
        return true;
    });
}

void si_engine_reset_chain_clips(SIEngine* engine, int32_t id)
{
    withEngine(engine, [&](auto& core)
    {
        if (const auto* chain = core.findChain(id))
        {
            chain->state->inClip.store(false, std::memory_order_relaxed);
            chain->state->outClip.store(false, std::memory_order_relaxed);
        }
    });
}
