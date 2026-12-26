#include "llc_core.h"

#include <cstring>
#include <new>

namespace {

constexpr uint16_t kPa = 0xf872;
constexpr uint16_t kPb = 0x4e1f;
// 250 ms of stereo 16-bit words at 48 kHz.
constexpr uint32_t kTimeoutWords = 12000 * 2;
constexpr size_t kMaxPayload = 65536;

enum class State : uint8_t { SeekPa, Pb, Pc, Pd, Payload };
enum class Check : uint8_t { Ac3, Dts, DtsHd, Mat, Mpeg };

struct Type {
    llc_bitstream_kind kind;
    Check check;
    bool length_in_bytes;
    uint32_t max_bytes; // repetition period minus the preamble
};

bool lookup(unsigned data_type, Type &type) {
    switch (data_type) {
    case 1: type = {LLC_BITSTREAM_AC3, Check::Ac3, false, 1536 * 4 - 8}; return true;
    case 21: type = {LLC_BITSTREAM_EAC3, Check::Ac3, true, 6144 * 4 - 8}; return true;
    case 11: type = {LLC_BITSTREAM_DTS, Check::Dts, false, 512 * 4}; return true;
    case 12: type = {LLC_BITSTREAM_DTS, Check::Dts, false, 1024 * 4}; return true;
    case 13: type = {LLC_BITSTREAM_DTS, Check::Dts, false, 2048 * 4}; return true;
    case 17: type = {LLC_BITSTREAM_DTS, Check::DtsHd, true, kMaxPayload - 8}; return true;
    case 22: type = {LLC_BITSTREAM_TRUEHD, Check::Mat, true, 61440 - 8}; return true;
    case 4: case 5: case 6: case 7: case 8: case 9: case 10:
        type = {LLC_BITSTREAM_OTHER, Check::Mpeg, false, 4096 * 4 - 8};
        return true;
    default: return false;
    }
}

size_t sync_bytes(Check check) {
    switch (check) {
    case Check::Dts: return 4;
    case Check::DtsHd: return 10;
    default: return 2;
    }
}

bool has_sync(Check check, const uint8_t *p) {
    switch (check) {
    case Check::Ac3: return p[0] == 0x0b && p[1] == 0x77;
    case Check::Mat: return p[0] == 0x07 && p[1] == 0x9e;
    case Check::Mpeg: return p[0] == 0xff && (p[1] & 0xe0) == 0xe0;
    case Check::DtsHd: {
        static constexpr uint8_t start[10] = {0x01, 0, 0, 0, 0, 0, 0, 0, 0xfe, 0xfe};
        return std::memcmp(p, start, sizeof start) == 0;
    }
    case Check::Dts: {
        const uint32_t w = uint32_t{p[0]} << 24 | p[1] << 16 | p[2] << 8 | p[3];
        return w == 0x7ffe8001 || w == 0xfe7f0180 || w == 0x1fffe800 || w == 0xff1f00e8;
    }
    }
    return false;
}

} // namespace

struct llc_iec61937_scanner {
    State state;
    llc_bitstream_kind kind;
    bool suspect;
    bool pause; // current burst only keeps the stream alive
    uint16_t pc;
    Type type;
    uint32_t length;   // payload bytes announced
    uint32_t received; // payload bytes collected
    uint32_t since_sync;
    uint32_t since_burst;
    uint8_t payload[kMaxPayload];
};

namespace {

void begin_burst(llc_iec61937_scanner &s, uint16_t pd) {
    s.state = State::SeekPa;
    const unsigned data_type = s.pc & 0x1f;
    if (s.pc & 0x80) return; // the sender marked the burst as damaged
    if (data_type == 3) {    // pause
        if (s.kind != LLC_BITSTREAM_NONE) s.since_burst = 0;
        return;
    }
    if (!lookup(data_type, s.type)) return;
    // The MPEG sync is short, so also require the unused Pc bits to be clear.
    if (s.type.check == Check::Mpeg && (s.pc & 0xffe0)) return;
    const uint32_t bytes = s.type.length_in_bytes ? pd : (uint32_t{pd} + 7) / 8;
    if (bytes < sync_bytes(s.type.check) || bytes > s.type.max_bytes) return;
    s.length = bytes;
    s.received = 0;
    s.state = State::Payload;
}

void take(llc_iec61937_scanner &s, uint16_t word, llc_burst_callback callback, void *context) {
    switch (s.state) {
    case State::SeekPa:
        if (word == kPa) s.state = State::Pb;
        break;
    case State::Pb:
        if (word == kPb) {
            s.state = State::Pc;
            s.suspect = true;
            s.since_sync = 0;
        } else if (word != kPa) {
            s.state = State::SeekPa;
        }
        break;
    case State::Pc:
        s.pc = word;
        s.state = State::Pd;
        break;
    case State::Pd:
        begin_burst(s, word);
        break;
    case State::Payload: {
        const uint32_t before = s.received;
        s.payload[s.received++] = static_cast<uint8_t>(word >> 8);
        if (s.received < s.length) s.payload[s.received++] = static_cast<uint8_t>(word);
        const size_t need = sync_bytes(s.type.check);
        if (before < need && s.received >= need && !has_sync(s.type.check, s.payload)) {
            s.state = word == kPa ? State::Pb : State::SeekPa;
            break;
        }
        if (s.received < s.length) break;
        s.state = State::SeekPa;
        s.kind = s.type.kind;
        s.suspect = true;
        s.since_sync = 0;
        s.since_burst = 0;
        if (callback) callback(context, s.type.kind, s.payload, s.length);
        break;
    }
    }
}

} // namespace

extern "C" llc_iec61937_scanner *llc_iec61937_create(void) {
    auto *s = new (std::nothrow) llc_iec61937_scanner;
    if (s) llc_iec61937_reset(s);
    return s;
}

extern "C" void llc_iec61937_destroy(llc_iec61937_scanner *s) { delete s; }

extern "C" void llc_iec61937_reset(llc_iec61937_scanner *s) {
    if (!s) return;
    s->state = State::SeekPa;
    s->kind = LLC_BITSTREAM_NONE;
    s->suspect = false;
    s->pc = 0;
    s->length = s->received = 0;
    s->since_sync = s->since_burst = 0;
}

extern "C" void llc_iec61937_push(llc_iec61937_scanner *s, const int16_t *frames, size_t frame_count,
                                  llc_burst_callback callback, void *context) {
    if (!s || !frames) return;
    for (size_t i = 0; i < frame_count * 2; ++i) {
        if (s->since_sync < kTimeoutWords) ++s->since_sync;
        if (s->since_burst < kTimeoutWords) ++s->since_burst;
        take(*s, static_cast<uint16_t>(frames[i]), callback, context);
        // A burst still arriving is not silence: TrueHD bursts are longer than the timeout.
        if (s->state == State::Payload) continue;
        if (s->since_burst >= kTimeoutWords) s->kind = LLC_BITSTREAM_NONE;
        if (s->since_sync >= kTimeoutWords) s->suspect = false;
    }
}

extern "C" llc_bitstream_kind llc_iec61937_current(const llc_iec61937_scanner *s) {
    return s ? s->kind : LLC_BITSTREAM_NONE;
}

extern "C" bool llc_iec61937_suspect(const llc_iec61937_scanner *s) { return s && s->suspect; }
