#pragma once

#include "ChainProcessor.h"
#include <vector>

namespace si
{
struct AudioSnapshot
{
    std::vector<Chain> chains;
};

class AudioGraph
{
public:
    const AudioSnapshot& current() const { return *owned; }
    void publish(std::unique_ptr<AudioSnapshot>);
    void process(const float* const*, int, float* const*, int, int samples, int blockSize);

    std::atomic<bool> globalBypass{false};

private:
    std::unique_ptr<AudioSnapshot> owned = std::make_unique<AudioSnapshot>();
    std::atomic<const AudioSnapshot*> active{owned.get()};
    std::atomic<uint64_t> callbackEpoch{0};
};

static_assert(std::atomic<const AudioSnapshot*>::is_always_lock_free);
static_assert(std::atomic<uint64_t>::is_always_lock_free);
static_assert(std::atomic<float>::is_always_lock_free);
static_assert(std::atomic<bool>::is_always_lock_free);
}
