#include "EditorSession.h"
#include <limits>

namespace si
{
EditorSession::EditorSession(juce::AudioProcessorEditor& component, uint64_t instance, const EditorCallback& cb)
    : editor(component), id(instance), callback(cb)
{
    editor.addComponentListener(this);
}

EditorSession::~EditorSession()
{
    editor.removeComponentListener(this);
    cancelPendingUpdate();
}

void EditorSession::componentMovedOrResized(juce::Component&, bool, bool resized)
{
    if (resized && callback.function)
        triggerAsyncUpdate();
}

void EditorSession::handleAsyncUpdate()
{
    if (callback.function)
        callback.function(callback.context, id, editor.getWidth(), editor.getHeight());
}

SIEditorGeometry EditorSession::geometry() const
{
    const int w = editor.getWidth(), h = editor.getHeight();
    if (!editor.isResizable())
        return {w, h, w, h, w, h, 0, false};
    if (auto* c = editor.getConstrainer())
        return {w, h, c->getMinimumWidth(), c->getMinimumHeight(), c->getMaximumWidth(),
                c->getMaximumHeight(), c->getFixedAspectRatio(), true};
    constexpr auto limit = std::numeric_limits<int>::max();
    return {w, h, 1, 1, limit, limit, 0, true};
}

bool EditorSession::constrain(int& w, int& h, bool left, bool top, bool right, bool bottom) const
{
    if (w <= 0 || h <= 0)
        return false;
    if (!editor.isResizable())
    {
        w = editor.getWidth();
        h = editor.getHeight();
    }
    else if (auto* c = editor.getConstrainer())
    {
        const auto old = editor.getLocalBounds();
        juce::Rectangle<int> bounds(left ? old.getWidth() - w : 0, top ? old.getHeight() - h : 0, w, h);
        c->checkBounds(bounds, old, juce::Rectangle<int>::leftTopRightBottom(-1000000, -1000000, 1000000, 1000000),
                       top, left, bottom, right);
        w = bounds.getWidth();
        h = bounds.getHeight();
    }
    return w > 0 && h > 0;
}

bool EditorSession::resize(int& w, int& h)
{
    if (!constrain(w, h, false, false, true, true))
        return false;
    if (editor.isResizable())
        editor.setSize(w, h);
    w = editor.getWidth();
    h = editor.getHeight();
    return true;
}
}
