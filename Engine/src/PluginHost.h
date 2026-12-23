#pragma once

#include <juce_audio_processors/juce_audio_processors.h>

namespace si
{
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
    bool contains(const juce::String& id) const { return known.getTypeForIdentifierString(id) != nullptr; }
    int count() const { return known.getNumTypes(); }
    juce::Array<juce::PluginDescription> descriptions() const { return known.getTypes(); }
    std::unique_ptr<juce::AudioPluginInstance> create(const juce::String&, double, int, juce::String& error);

private:
    int scanFormats(bool includeAU, bool includeVST3, bool appleOnly);
    bool saveCache() const;
    juce::File cacheFile() const;
    juce::File blacklistFile() const;

    const juce::File dataDirectoryOverride;
    juce::AudioPluginFormatManager formats;
    juce::KnownPluginList known;
};
}
