#include "llc_core.h"

#include <algorithm>
#include <atomic>
#include <cstring>
#include <new>

struct llc_ring {
    uint32_t channels;
    uint32_t capacity;
    float *samples;
    // Frame counters that only grow. Each has a single writer and its own cache line.
    alignas(64) std::atomic<uint64_t> written{0};
    alignas(64) std::atomic<uint64_t> consumed{0};
};

static_assert(std::atomic<uint64_t>::is_always_lock_free);

namespace {
constexpr uint32_t kMaxChannels = 64;
constexpr uint32_t kMaxFrames = 1u << 22;
}

extern "C" llc_ring *llc_ring_create(uint32_t channels, uint32_t capacity_frames) {
    if (channels == 0 || channels > kMaxChannels || capacity_frames == 0 || capacity_frames > kMaxFrames) return nullptr;
    auto *ring = new (std::nothrow) llc_ring;
    if (!ring) return nullptr;
    ring->channels = channels;
    ring->capacity = capacity_frames;
    ring->samples = new (std::nothrow) float[size_t{channels} * capacity_frames]();
    if (!ring->samples) {
        delete ring;
        return nullptr;
    }
    return ring;
}

extern "C" void llc_ring_destroy(llc_ring *ring) {
    if (!ring) return;
    delete[] ring->samples;
    delete ring;
}

extern "C" uint32_t llc_ring_write(llc_ring *ring, const float *interleaved, uint32_t frames) {
    if (!ring || !interleaved) return 0;
    const uint64_t w = ring->written.load(std::memory_order_relaxed);
    const uint64_t r = ring->consumed.load(std::memory_order_acquire); // the reader is done with those slots
    const uint32_t n = std::min(frames, ring->capacity - static_cast<uint32_t>(w - r));
    const uint32_t at = static_cast<uint32_t>(w % ring->capacity);
    const uint32_t first = std::min(n, ring->capacity - at);
    const size_t c = ring->channels;
    std::memcpy(ring->samples + at * c, interleaved, first * c * sizeof(float));
    std::memcpy(ring->samples, interleaved + first * c, (n - first) * c * sizeof(float));
    ring->written.store(w + n, std::memory_order_release); // publishes the samples
    return n;
}

extern "C" uint32_t llc_ring_read(llc_ring *ring, float *interleaved, uint32_t frames) {
    if (!ring || !interleaved) return 0;
    const uint64_t r = ring->consumed.load(std::memory_order_relaxed);
    const uint64_t w = ring->written.load(std::memory_order_acquire);
    const uint32_t n = static_cast<uint32_t>(std::min<uint64_t>(frames, w - r));
    const uint32_t at = static_cast<uint32_t>(r % ring->capacity);
    const uint32_t first = std::min(n, ring->capacity - at);
    const size_t c = ring->channels;
    std::memcpy(interleaved, ring->samples + at * c, first * c * sizeof(float));
    std::memcpy(interleaved + first * c, ring->samples, (n - first) * c * sizeof(float));
    ring->consumed.store(r + n, std::memory_order_release);
    return n;
}

extern "C" uint32_t llc_ring_fill(const llc_ring *ring) {
    if (!ring) return 0;
    // Read side first, so the difference cannot go negative from a third thread.
    const uint64_t r = ring->consumed.load(std::memory_order_acquire);
    const uint64_t w = ring->written.load(std::memory_order_acquire);
    return static_cast<uint32_t>(std::min<uint64_t>(w - r, ring->capacity));
}

extern "C" void llc_ring_drop(llc_ring *ring, uint32_t frames) {
    if (!ring) return;
    const uint64_t r = ring->consumed.load(std::memory_order_relaxed);
    const uint64_t w = ring->written.load(std::memory_order_acquire);
    ring->consumed.store(r + std::min<uint64_t>(frames, w - r), std::memory_order_release);
}
