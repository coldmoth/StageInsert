#include "PluginHost.h"
#include <algorithm>
#include <chrono>
#include <cstdlib>
#if defined(__APPLE__)
#include <dispatch/dispatch.h>
#endif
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

#if defined(__APPLE__)
    dispatch_async_f(dispatch_get_main_queue(), new std::function<void()>(std::move(cleanup)),
                     [](void* context)
                     {
                         const std::unique_ptr<std::function<void()>> task(static_cast<std::function<void()>*>(context));
                         (*task)();
                     });
#elif defined(_WIN32)
    juce::MessageManager::callAsync(std::move(cleanup));
#endif
}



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
    formats.addFormat(std::make_unique<juce::AudioUnitPluginFormat>());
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
    const auto file = cacheFile();
    if (!file.exists())
        known.clear();
    else if (auto xml = juce::XmlDocument::parse(file); xml && xml->hasTagName("KNOWNPLUGINS"))
        known.recreateFromXml(*xml);
    return count();
}

bool PluginHost::clearCache()
{
    known.clear();
    return saveCache();
}

int PluginHost::scanAppleAUsFast()
{
    return scanFormats(true, false, true);
}

int PluginHost::scan(bool includeAU, bool includeVST3)
{
    scanFormats(includeAU, includeVST3, false);
    return saveCache() ? count() : -1;
}

bool PluginHost::saveCache() const
{
    return saveCache(known);
}

bool PluginHost::saveCache(const juce::KnownPluginList& list) const
{
    const auto destination = cacheFile();
    if (destination.getParentDirectory().createDirectory().failed())
        return false;
    juce::TemporaryFile temporary(destination);
    const auto xml = list.createXml();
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
    bool pruned = false;

    for (auto* format : formats.getFormats())
    {
        const auto name = format->getName();
        if (!((includeAU && name == "AudioUnit") || (includeVST3 && name == "VST3")))
            continue;

        const auto locations = format->getDefaultLocationsToSearch();
        const auto candidates = format->searchPathsForPlugins(locations, true, false);
        const auto cached = persisted.getTypesForFormat(*format);
        juce::StringArray cachedCandidates;
        if (!cached.isEmpty())
        {
            // AUv3 components are registered even when the scanner cannot queue them.
            const auto installed = name == "AudioUnit"
                ? format->searchPathsForPlugins(locations, true, true) : candidates;
            for (const auto& description : cached)
            {
                if (installed.contains(description.fileOrIdentifier))
                    cachedCandidates.add(description.fileOrIdentifier);
                else
                {
                    persisted.removeType(description);
                    pruned = true;
                }
            }
        }

        for (const auto& candidate : candidates)
        {
            if (!validEntry(name, candidate))
                return -1;
            const auto line = entryLine(name, candidate);
            if (!blacklist.contains(line) && !cachedCandidates.contains(candidate))
                entries.addIfNotAlreadyThere(line);
        }
    }

    if (pruned && !saveCache(persisted))
        return -1;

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

bool PluginHost::requiresAsyncInstantiation(const juce::PluginDescription& description) const
{
    for (const auto* format : formats.getFormats())
        if (format->getName() == description.pluginFormatName)
            return format->requiresUnblockedMessageThreadDuringCreation(description);
    return false;
}

void PluginHost::createAsync(const juce::PluginDescription& description, double rate, int blockSize,
                             juce::AudioPluginFormat::PluginCreationCallback callback)
{
    formats.createPluginInstanceAsync(description, rate, blockSize, std::move(callback));
}
}
