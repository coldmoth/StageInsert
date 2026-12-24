#include "PluginHost.h"
#include <algorithm>
#include <chrono>
#include <cstdlib>
#include <dispatch/dispatch.h>
#include <mutex>
#include <thread>

#include "PluginLoadDiagnostics.h"

namespace si
{
void disposeOnMessageThread(std::function<void()> cleanup)
{
    const auto* manager = juce::MessageManager::getInstanceWithoutCreating();
    if (!manager || manager->isThisTheMessageThread())
    {
        cleanup();
        return;
    }

    dispatch_async_f(dispatch_get_main_queue(), new std::function<void()>(std::move(cleanup)),
                     [](void* context)
                     {
                         const std::unique_ptr<std::function<void()>> task(static_cast<std::function<void()>*>(context));
                         (*task)();
                     });
}

#if JUCE_PLUGINHOST_AU
class DirectAudioUnitFormat final : public juce::AudioUnitPluginFormat
{
public:
    std::unique_ptr<juce::AudioPluginInstance> createDirect(const juce::PluginDescription& description,
                                                          double rate, int blockSize, juce::String& error,
                                                          int timeoutMs = 30000,
                                                          const std::atomic<bool>* cancelFlag = nullptr,
                                                          bool* timedOut = nullptr, bool* cancelled = nullptr)
    {
        // The AU override is private. A pointer to the protected base virtual
        // dispatches to it on this thread without JUCE's message-thread hop.
        struct FormatAccess : juce::AudioPluginFormat
        {
            using juce::AudioPluginFormat::createPluginInstance;
        };
        struct State
        {
            std::mutex mutex;
            juce::WaitableEvent done;
            std::unique_ptr<juce::AudioPluginInstance> plugin;
            juce::String error;
            bool finished = false;
            bool abandoned = false;
        };

        const auto configured = juce::SystemStats::getEnvironmentVariable("STAGEINSERT_PLUGIN_LOAD_TIMEOUT_MS", {});
        const auto* setting = configured.toRawUTF8();
        char* end = nullptr;
        const auto value = std::strtol(setting, &end, 10);
        if (end != setting && *end == '\0')
            timeoutMs = static_cast<int>(std::clamp(value, 100L, 120000L));
        timeoutMs = std::clamp(timeoutMs, 100, 120000);

        const auto isCancelled = [cancelFlag] { return cancelFlag && cancelFlag->load(); };
        if (isCancelled())
        {
            if (cancelled)
                *cancelled = true;
            error = pluginLoadCancelled;
            return {};
        }

        auto state = std::make_shared<State>();
        using Clock = std::chrono::steady_clock;
        const auto deadline = Clock::now() + std::chrono::milliseconds(timeoutMs);
        auto isolatedFormat = std::make_shared<DirectAudioUnitFormat>();
        std::thread loader(
            [isolatedFormat = std::move(isolatedFormat), description, rate, blockSize, state, deadline]()
            {
                (isolatedFormat.get()->*&FormatAccess::createPluginInstance)(description, rate, blockSize,
                    [state, deadline](std::unique_ptr<juce::AudioPluginInstance> instance, const juce::String& message)
                    {
                        {
                            std::lock_guard lock(state->mutex);
                            if (!state->abandoned && Clock::now() < deadline)
                            {
                                state->plugin = std::move(instance);
                                state->error = message;
                                state->finished = true;
                                state->done.signal();
                                return;
                            }
                        }

                        if (instance)
                            disposeOnMessageThread([late = std::shared_ptr(std::move(instance))]() mutable { late.reset(); });
                    });
            });

        for (;;)
        {
            std::unique_ptr<juce::AudioPluginInstance> result;
            bool done = false;
            bool aborted = false;
            {
                std::lock_guard lock(state->mutex);
                if (state->finished)
                {
                    error = state->error;
                    result = std::move(state->plugin);
                    done = true;
                }
                else
                {
                    const bool cancel = isCancelled();
                    if (cancel || Clock::now() >= deadline)
                    {
                        state->abandoned = true;
                        if (cancelled)
                            *cancelled = cancel;
                        if (timedOut)
                            *timedOut = !cancel;
                        error = cancel ? juce::String(pluginLoadCancelled)
                                       : "Plugin load timed out after " + juce::String(timeoutMs) + " ms.";
                        aborted = true;
                    }
                }
            }

            if (done)
            {
                if (loader.joinable())
                    loader.join();
                return result;
            }
            if (aborted)
            {
                if (loader.joinable())
                    loader.detach();
                return {};
            }

            const auto remaining = std::chrono::duration<double, std::milli>(deadline - Clock::now()).count();
            state->done.wait(std::clamp(remaining, 0.0, 50.0));
        }
    }
};
#endif

namespace
{
juce::File pluginDataDirectoryOverride()
{
    const auto path = juce::SystemStats::getEnvironmentVariable("STAGEINSERT_DATA_DIR", {});
    return path.isEmpty() ? juce::File{} : juce::File::getCurrentWorkingDirectory().getChildFile(path);
}

bool validEntry(const juce::String& format, const juce::String& candidate)
{
    return format.isNotEmpty() && !format.containsAnyOf("\t\r\n")
        && candidate.isNotEmpty() && !candidate.containsAnyOf("\r\n");
}

juce::String entryLine(const juce::String& format, const juce::String& candidate)
{
    return format + "\t" + candidate;
}

bool readBlacklist(const juce::File& file, juce::StringArray& entries)
{
    if (!file.exists())
        return true;
    auto stream = file.createInputStream();
    if (!stream)
        return false;
    for (const auto& line : juce::StringArray::fromLines(stream->readEntireStreamAsString()))
    {
        const auto separator = line.indexOfChar('\t');
        if (separator > 0 && validEntry(line.substring(0, separator), line.substring(separator + 1)))
            entries.addIfNotAlreadyThere(line);
    }
    return stream->getStatus().wasOk();
}

bool writeEntries(const juce::File& destination, const juce::StringArray& entries)
{
    if (destination.getParentDirectory().createDirectory().failed())
        return false;
    const auto body = entries.isEmpty() ? juce::String{} : entries.joinIntoString("\n") + "\n";
    juce::TemporaryFile temporary(destination);
    {
        juce::FileOutputStream stream(temporary.getFile());
        if (!stream.openedOk() || !stream.write(body.toRawUTF8(), body.getNumBytesAsUTF8()))
            return false;
        stream.flush();
        if (stream.getStatus().failed())
            return false;
    }
    return temporary.overwriteTargetFileWithTemporary();
}
}

PluginHost::PluginHost()
    : dataDirectoryOverride(pluginDataDirectoryOverride())
{
#if JUCE_PLUGINHOST_AU
    auto au = std::make_unique<DirectAudioUnitFormat>();
    directAUFormat = au.get();
    formats.addFormat(std::move(au));
#endif
#if JUCE_PLUGINHOST_VST3
    formats.addFormat(std::make_unique<juce::VST3PluginFormat>());
#endif
}

juce::File PluginHost::cacheFile() const
{
    if (dataDirectoryOverride != juce::File{})
        return dataDirectoryOverride.getChildFile("known_plugins.xml");
    return juce::File::getSpecialLocation(juce::File::userApplicationDataDirectory)
        .getChildFile("StageInsert/known_plugins.xml");
}

juce::File PluginHost::blacklistFile() const
{
    if (dataDirectoryOverride != juce::File{})
        return dataDirectoryOverride.getChildFile("plugin_blacklist.txt");
    return juce::File::getSpecialLocation(juce::File::userApplicationDataDirectory)
        .getChildFile("Application Support/StageInsert/plugin_blacklist.txt");
}

int PluginHost::loadCache()
{
    if (auto xml = juce::XmlDocument::parse(cacheFile()); xml && xml->hasTagName("KNOWNPLUGINS"))
        known.recreateFromXml(*xml);
    return count();
}

int PluginHost::scanAppleAUsFast()
{
    return scanFormats(true, false, true);
}

int PluginHost::scan(bool includeAU, bool includeVST3)
{
    scanFormats(includeAU, includeVST3, false);
    saveCache();
    return count();
}

bool PluginHost::saveCache() const
{
    const auto destination = cacheFile();
    if (destination.getParentDirectory().createDirectory().failed())
        return false;
    juce::TemporaryFile temporary(destination);
    const auto xml = known.createXml();
    return xml && xml->writeTo(temporary.getFile()) && temporary.overwriteTargetFileWithTemporary();
}

int PluginHost::writeScanManifest(bool includeAU, bool includeVST3, bool includeCached, const char* path)
{
    if (!path || !*path)
        return -1;

    juce::StringArray blacklist, entries;
    if (!readBlacklist(blacklistFile(), blacklist))
        return -1;

    juce::KnownPluginList persisted;
    if (!includeCached)
        if (auto xml = juce::XmlDocument::parse(cacheFile()); xml && xml->hasTagName("KNOWNPLUGINS"))
            persisted.recreateFromXml(*xml);
    const auto cached = persisted.getTypes();

    for (auto* format : formats.getFormats())
    {
        const auto name = format->getName();
        if (!((includeAU && name == "AudioUnit") || (includeVST3 && name == "VST3")))
            continue;

        juce::StringArray cachedCandidates;
        for (const auto& description : cached)
            if (description.pluginFormatName == name)
                cachedCandidates.add(description.fileOrIdentifier);

        for (const auto& candidate : format->searchPathsForPlugins(format->getDefaultLocationsToSearch(), true, false))
        {
            if (!validEntry(name, candidate))
                return -1;
            const auto line = entryLine(name, candidate);
            if (!blacklist.contains(line) && !cachedCandidates.contains(candidate))
                entries.addIfNotAlreadyThere(line);
        }
    }

    return writeEntries(juce::File::getCurrentWorkingDirectory().getChildFile(juce::String::fromUTF8(path)), entries)
         ? entries.size() : -1;
}

int PluginHost::scanSinglePlugin(const char* formatName, const char* candidateId)
{
    if (!formatName || !candidateId || !*candidateId)
        return -1;
    const auto name = juce::String::fromUTF8(formatName);
    for (auto* format : formats.getFormats())
    {
        if (format->getName() != name)
            continue;
        juce::OwnedArray<juce::PluginDescription> found;
        known.scanAndAddFile(juce::String::fromUTF8(candidateId), true, found, *format);
        return saveCache() ? found.size() : -1;
    }
    return -1;
}

bool PluginHost::blacklistPlugin(const char* formatName, const char* candidateId)
{
    if (!formatName || !candidateId)
        return false;
    const auto format = juce::String::fromUTF8(formatName);
    const auto candidate = juce::String::fromUTF8(candidateId);
    if (!validEntry(format, candidate))
        return false;

    const auto file = blacklistFile();
    juce::StringArray entries;
    if (!readBlacklist(file, entries))
        return false;
    const auto line = entryLine(format, candidate);
    if (entries.contains(line))
        return true;
    entries.add(line);
    return writeEntries(file, entries);
}

int PluginHost::blacklistCount() const
{
    juce::StringArray entries;
    return readBlacklist(blacklistFile(), entries) ? entries.size() : -1;
}

bool PluginHost::clearBlacklist() const
{
    const auto file = blacklistFile();
    return !file.exists() || writeEntries(file, {});
}

int PluginHost::scanFormats(bool includeAU, bool includeVST3, bool appleOnly)
{
    for (auto* format : formats.getFormats())
    {
        const bool isAU = format->getName() == "AudioUnit";
        const bool isVST3 = format->getName() == "VST3";
        if ((!isAU || !includeAU) && (!isVST3 || !includeVST3))
            continue;

        for (const auto& candidate : format->searchPathsForPlugins(format->getDefaultLocationsToSearch(), true, false))
        {
            if (appleOnly && !candidate.endsWith(",appl"))
                continue;
            juce::OwnedArray<juce::PluginDescription> found;
            known.scanAndAddFile(candidate, true, found, *format);
        }
    }
    return count();
}

std::optional<juce::PluginDescription> PluginHost::findDescription(const juce::String& identifier) const
{
    if (const auto description = known.getTypeForIdentifierString(identifier))
        return *description;
    return std::nullopt;
}

std::unique_ptr<juce::AudioPluginInstance> PluginHost::create(const juce::String& identifier, double rate,
                                                             int blockSize, juce::String& error)
{
    auto description = findDescription(identifier);
    if (!description)
    {
        error = "Unknown plugin identifier.";
        return {};
    }
    return create(*description, rate, blockSize, error);
}

std::unique_ptr<juce::AudioPluginInstance> PluginHost::create(const juce::PluginDescription& description,
                                                             double rate, int blockSize, juce::String& error)
{
    return formats.createPluginInstance(description, rate, blockSize, error);
}

std::unique_ptr<juce::AudioPluginInstance> PluginHost::createDirectAU(
    [[maybe_unused]] const juce::PluginDescription& description, [[maybe_unused]] double rate,
    [[maybe_unused]] int blockSize, juce::String& error, [[maybe_unused]] int timeoutMs,
    [[maybe_unused]] const std::atomic<bool>* cancelFlag, bool* timedOut, bool* cancelled) const
{
    if (timedOut)
        *timedOut = false;
    if (cancelled)
        *cancelled = false;
#if JUCE_PLUGINHOST_AU
    if (directAUFormat)
    {
        const auto* manager = juce::MessageManager::getInstanceWithoutCreating();
        const auto& format = static_cast<const juce::AudioPluginFormat&>(*directAUFormat);
        if (manager && manager->isThisTheMessageThread() && format.requiresUnblockedMessageThreadDuringCreation(description))
        {
            error = "This plug-in cannot be instantiated synchronously";
            return {};
        }
        return directAUFormat->createDirect(description, rate, blockSize, error, timeoutMs, cancelFlag, timedOut, cancelled);
    }
#endif
    error = "AudioUnit hosting is unavailable.";
    return {};
}
}
