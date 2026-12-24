#pragma once

#include <StageInsertEngine.h>
#include <juce_audio_processors/juce_audio_processors.h>
#include <algorithm>
#include <array>
#include <atomic>
#include <chrono>
#include <limits>
#include <map>
#include <memory>
#include <mutex>
#include <optional>

namespace si
{
inline constexpr auto pluginLoadCancelled = "Plugin load cancelled.";

class PluginLoadDiagnostics
{
public:
    using Clock = std::chrono::steady_clock;

    struct Request
    {
        SIPluginLoadDiagnostic diagnostic{};
        std::atomic<bool> cancelRequested{false};

    private:
        friend class PluginLoadDiagnostics;
        Clock::time_point started = Clock::now();
        Clock::time_point phaseStarted = started;
        std::array<Clock::duration, SI_LOAD_PHASE_PUBLISHING + 1> elapsed{};
        bool timing = true;
    };

    using Handle = std::shared_ptr<Request>;

    Handle begin(int32_t chain, int32_t slot, const juce::String& identifier)
    {
        auto request = std::make_shared<Request>();
        auto& d = request->diagnostic;
        d.chain_id = chain;
        d.slot_index = slot;
        d.phase = SI_LOAD_PHASE_QUEUED;
        identifier.copyToUTF8(d.plugin_identifier, sizeof d.plugin_identifier);
        std::lock_guard lock(mutex);
        d.request_id = nextId++;
        active.emplace(d.request_id, request);
        return request;
    }

    void describe(const Handle& request, const juce::PluginDescription& description)
    {
        std::lock_guard lock(mutex);
        auto& d = request->diagnostic;
        description.name.copyToUTF8(d.plugin_name, sizeof d.plugin_name);
        description.pluginFormatName.copyToUTF8(d.format, sizeof d.format);
    }

    bool enter(const Handle& request, SILoadPhase phase, std::optional<bool> explicitOnMainThread = std::nullopt)
    {
        std::lock_guard lock(mutex);
        if (request->cancelRequested.load())
            return false;
        const auto now = Clock::now();
        stopTiming(*request, now);
        request->diagnostic.phase = phase;
        if (phase == SI_LOAD_PHASE_CREATING)
        {
            if (explicitOnMainThread.has_value())
                request->diagnostic.on_main_thread = *explicitOnMainThread;
            else
            {
                const auto* manager = juce::MessageManager::getInstanceWithoutCreating();
                request->diagnostic.on_main_thread = manager && manager->isThisTheMessageThread();
            }
        }
        request->phaseStarted = now;
        request->timing = true;
        return true;
    }

    void pause(const Handle& request)
    {
        std::lock_guard lock(mutex);
        stopTiming(*request, Clock::now());
    }

    int32_t finish(const Handle& request, SILoadPhase phase, juce::String& error, uint64_t instance = 0)
    {
        std::lock_guard lock(mutex);
        const auto now = Clock::now();
        stopTiming(*request, now);
        if (request->cancelRequested.load())
        {
            phase = SI_LOAD_PHASE_CANCELLED;
            error = pluginLoadCancelled;
        }
        auto d = snapshot(*request, now);
        d.phase = phase;
        d.result = phase == SI_LOAD_PHASE_COMPLETED ? 0 : (phase == SI_LOAD_PHASE_CANCELLED ? -2 : -1);
        error.copyToUTF8(d.error_message, sizeof d.error_message);
        records[nextRecord] = {d, phase == SI_LOAD_PHASE_COMPLETED ? instance : 0};
        nextRecord = (nextRecord + 1) % records.size();
        count = std::min(count + 1, records.size());
        active.erase(d.request_id);
        return d.result;
    }

    bool cancel(int32_t chain, int32_t slot)
    {
        std::lock_guard lock(mutex);
        bool found = false;
        for (const auto& [id, request] : active)
            if (matches(*request, chain, slot) && request->diagnostic.phase != SI_LOAD_PHASE_PUBLISHING)
            {
                request->cancelRequested.store(true);
                found = true;
            }
        return found;
    }

    void cancelAll()
    {
        std::lock_guard lock(mutex);
        for (const auto& [id, request] : active)
            if (request->diagnostic.phase != SI_LOAD_PHASE_PUBLISHING)
                request->cancelRequested.store(true);
    }

    bool status(int32_t chain, int32_t slot, SIPluginLoadDiagnostic& out) const
    {
        std::lock_guard lock(mutex);
        for (auto it = active.rbegin(); it != active.rend(); ++it)
            if (matches(*it->second, chain, slot))
            {
                out = snapshot(*it->second, Clock::now());
                return true;
            }
        return false;
    }

    int32_t size() const
    {
        std::lock_guard lock(mutex);
        return static_cast<int32_t>(count);
    }

    bool get(int32_t index, SIPluginLoadDiagnostic& out) const
    {
        std::lock_guard lock(mutex);
        if (index < 0 || static_cast<size_t>(index) >= count)
            return false;
        out = recent(static_cast<size_t>(index)).diagnostic;
        return true;
    }

    void clear()
    {
        std::lock_guard lock(mutex);
        count = 0;
    }

    void recordEditor(uint64_t instance, Clock::duration duration)
    {
        std::lock_guard lock(mutex);
        for (size_t i = 0; i < count; ++i)
            if (auto& record = recent(i); record.instance == instance)
            {
                record.diagnostic.editor_ms = milliseconds(duration);
                break;
            }
    }

private:
    struct Record
    {
        SIPluginLoadDiagnostic diagnostic{};
        uint64_t instance = 0;
    };

    static bool matches(const Request& request, int32_t chain, int32_t slot)
    {
        return request.diagnostic.chain_id == chain && request.diagnostic.slot_index == slot;
    }

    static int32_t milliseconds(Clock::duration duration)
    {
        return static_cast<int32_t>(std::min<int64_t>(
            std::chrono::duration_cast<std::chrono::milliseconds>(duration).count(),
            std::numeric_limits<int32_t>::max()));
    }

    static void stopTiming(Request& request, Clock::time_point now)
    {
        if (request.timing)
        {
            request.elapsed[request.diagnostic.phase] += now - request.phaseStarted;
            request.timing = false;
        }
    }

    static SIPluginLoadDiagnostic snapshot(const Request& request, Clock::time_point now)
    {
        auto d = request.diagnostic;
        auto elapsed = request.elapsed;
        if (request.timing)
            elapsed[d.phase] += now - request.phaseStarted;
        d.queue_ms = milliseconds(elapsed[SI_LOAD_PHASE_QUEUED]);
        d.create_ms = milliseconds(elapsed[SI_LOAD_PHASE_CREATING]);
        d.prepare_ms = milliseconds(elapsed[SI_LOAD_PHASE_PREPARING]);
        d.publish_ms = milliseconds(elapsed[SI_LOAD_PHASE_PUBLISHING]);
        d.total_ms = milliseconds(now - request.started);
        return d;
    }

    const Record& recent(size_t index) const
    {
        return records[(nextRecord + records.size() - 1 - index) % records.size()];
    }

    Record& recent(size_t index)
    {
        return records[(nextRecord + records.size() - 1 - index) % records.size()];
    }

    mutable std::mutex mutex;
    std::map<uint64_t, Handle> active;
    std::array<Record, 64> records{};
    size_t count = 0;
    size_t nextRecord = 0;
    uint64_t nextId = 1;
};
}
