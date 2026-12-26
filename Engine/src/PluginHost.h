#pragma once

#include <atomic>

#include <juce_audio_processors/juce_audio_processors.h>
#include <optional>

namespace si
{

// Host-side cleanup must survive a stopped JUCE message queue.
void disposeOnMessageThread(std::function<void()> cleanup);

class PluginHost
{
public:
    PluginHost();
    int loadCache();
    int scanAppleAUsFast();
    int scan(bool includeAU, bool includeVST3);
    int writeScanManifest(bool includeAU, bool includeVST3, bool includeCached, const char* path);
    int scanSinglePlugin(const char* formatName, const char* candidateId);
    bool blacklistPlugin(const char* formatName, const char* candidateId);
    int blacklistCount() const;
    bool clearBlacklist() const;
    bool clearCache();
    bool contains(const juce::String& id) const { return known.getTypeForIdentifierString(id) != nullptr; }
    int count() const { return known.getNumTypes(); }
    juce::Array<juce::PluginDescription> descriptions() const { return known.getTypes(); }
    std::optional<juce::PluginDescription> findDescription(const juce::String& identifier) const;
    std::unique_ptr<juce::AudioPluginInstance> create(const juce::String&, double, int, juce::String& error);
    std::unique_ptr<juce::AudioPluginInstance> create(const juce::PluginDescription&, double, int, juce::String& error);
    bool requiresAsyncInstantiation(const juce::PluginDescription&) const;
    void createAsync(const juce::PluginDescription&, double, int, juce::AudioPluginFormat::PluginCreationCallback);

private:
    int scanFormats(bool includeAU, bool includeVST3, bool appleOnly);
    bool saveCache() const;
    bool saveCache(const juce::KnownPluginList& list) const;
    juce::File cacheFile() const;
    juce::File blacklistFile() const;

    const juce::File dataDirectoryOverride;
    juce::AudioPluginFormatManager formats;
    juce::KnownPluginList known;
};
}
