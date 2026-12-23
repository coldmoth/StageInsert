#pragma once

#include <StageInsertEngine.h>
#include <juce_audio_processors/juce_audio_processors.h>

namespace si
{
struct EditorCallback
{
    SIEditorBoundsCallback function = nullptr;
    void* context = nullptr;
};

// One session per open slot. All operations run on the JUCE message thread.
class EditorSession final : private juce::ComponentListener, private juce::AsyncUpdater
{
public:
    EditorSession(juce::AudioProcessorEditor&, uint64_t, const EditorCallback&);
    ~EditorSession() override;
    SIEditorGeometry geometry() const;
    bool constrain(int&, int&, bool left, bool top, bool right, bool bottom) const;
    bool resize(int&, int&);

private:
    void componentMovedOrResized(juce::Component&, bool, bool) override;
    void handleAsyncUpdate() override;
    juce::AudioProcessorEditor& editor;
    const uint64_t id;
    const EditorCallback& callback;
};
}
