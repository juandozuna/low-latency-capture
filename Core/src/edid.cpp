#include "llc_core.h"

#include <algorithm>
#include <cmath>
#include <cstring>

namespace {

constexpr size_t kBlock = LLC_EDID_BLOCK_SIZE;
constexpr uint8_t kHeader[8] = {0x00, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x00};

// ------------------------------------------------------------ Timings

struct Timing {
    uint16_t width, height;
    uint8_t refresh, vic;
    uint32_t clock_khz;
    uint16_t hfp, hsync, hbp, vfp, vsync, vbp;
    bool hpositive, vpositive;
};

// CTA-861 timings, plus CVT reduced blanking for 1440p60 which has no VIC.
constexpr Timing kTimings[] = {
    {640, 480, 60, 1, 25175, 16, 96, 48, 10, 2, 33, false, false},
    {1280, 720, 50, 19, 74250, 440, 40, 220, 5, 5, 20, true, true},
    {1280, 720, 60, 4, 74250, 110, 40, 220, 5, 5, 20, true, true},
    {1920, 1080, 24, 32, 74250, 638, 44, 148, 4, 5, 36, true, true},
    {1920, 1080, 30, 34, 74250, 88, 44, 148, 4, 5, 36, true, true},
    {1920, 1080, 50, 31, 148500, 528, 44, 148, 4, 5, 36, true, true},
    {1920, 1080, 60, 16, 148500, 88, 44, 148, 4, 5, 36, true, true},
    {1920, 1080, 100, 64, 297000, 528, 44, 148, 4, 5, 36, true, true},
    {1920, 1080, 120, 63, 297000, 88, 44, 148, 4, 5, 36, true, true},
    {2560, 1440, 60, 0, 241500, 48, 32, 80, 3, 5, 33, true, false},
    {3840, 2160, 30, 95, 297000, 176, 88, 296, 8, 10, 72, true, true},
    {3840, 2160, 60, 97, 594000, 176, 88, 296, 8, 10, 72, true, true},
};

struct VicMode {
    uint8_t vic;
    uint16_t width, height;
    uint16_t refresh;
    bool interlaced;
};

constexpr VicMode kVics[] = {
    {1, 640, 480, 60, false},     {2, 720, 480, 60, false},     {3, 720, 480, 60, false},
    {4, 1280, 720, 60, false},    {5, 1920, 1080, 60, true},    {6, 1440, 480, 60, true},
    {7, 1440, 480, 60, true},     {8, 1440, 240, 60, false},    {9, 1440, 240, 60, false},
    {10, 2880, 480, 60, true},    {11, 2880, 480, 60, true},    {12, 2880, 240, 60, false},
    {13, 2880, 240, 60, false},   {14, 1440, 480, 60, false},   {15, 1440, 480, 60, false},
    {16, 1920, 1080, 60, false},  {17, 720, 576, 50, false},    {18, 720, 576, 50, false},
    {19, 1280, 720, 50, false},   {20, 1920, 1080, 50, true},   {21, 1440, 576, 50, true},
    {22, 1440, 576, 50, true},    {23, 1440, 288, 50, false},   {24, 1440, 288, 50, false},
    {25, 2880, 576, 50, true},    {26, 2880, 576, 50, true},    {27, 2880, 288, 50, false},
    {28, 2880, 288, 50, false},   {29, 1440, 576, 50, false},   {30, 1440, 576, 50, false},
    {31, 1920, 1080, 50, false},  {32, 1920, 1080, 24, false},  {33, 1920, 1080, 25, false},
    {34, 1920, 1080, 30, false},  {35, 2880, 480, 60, false},   {36, 2880, 480, 60, false},
    {37, 2880, 576, 50, false},   {38, 2880, 576, 50, false},   {39, 1920, 1080, 50, true},
    {40, 1920, 1080, 100, true},  {41, 1280, 720, 100, false},  {42, 720, 576, 100, false},
    {43, 720, 576, 100, false},   {44, 1440, 576, 100, true},   {45, 1440, 576, 100, true},
    {46, 1920, 1080, 120, true},  {47, 1280, 720, 120, false},  {48, 720, 480, 120, false},
    {49, 720, 480, 120, false},   {50, 1440, 480, 120, true},   {51, 1440, 480, 120, true},
    {52, 720, 576, 200, false},   {53, 720, 576, 200, false},   {54, 1440, 576, 200, true},
    {55, 1440, 576, 200, true},   {56, 720, 480, 240, false},   {57, 720, 480, 240, false},
    {58, 1440, 480, 240, true},   {59, 1440, 480, 240, true},   {60, 1280, 720, 24, false},
    {61, 1280, 720, 25, false},   {62, 1280, 720, 30, false},   {63, 1920, 1080, 120, false},
    {64, 1920, 1080, 100, false}, {65, 1280, 720, 24, false},   {66, 1280, 720, 25, false},
    {67, 1280, 720, 30, false},   {68, 1280, 720, 50, false},   {69, 1280, 720, 60, false},
    {70, 1280, 720, 100, false},  {71, 1280, 720, 120, false},  {72, 1920, 1080, 24, false},
    {73, 1920, 1080, 25, false},  {74, 1920, 1080, 30, false},  {75, 1920, 1080, 50, false},
    {76, 1920, 1080, 60, false},  {77, 1920, 1080, 100, false}, {78, 1920, 1080, 120, false},
    {79, 1680, 720, 24, false},   {80, 1680, 720, 25, false},   {81, 1680, 720, 30, false},
    {82, 1680, 720, 50, false},   {83, 1680, 720, 60, false},   {84, 1680, 720, 100, false},
    {85, 1680, 720, 120, false},  {86, 2560, 1080, 24, false},  {87, 2560, 1080, 25, false},
    {88, 2560, 1080, 30, false},  {89, 2560, 1080, 50, false},  {90, 2560, 1080, 60, false},
    {91, 2560, 1080, 100, false}, {92, 2560, 1080, 120, false}, {93, 3840, 2160, 24, false},
    {94, 3840, 2160, 25, false},  {95, 3840, 2160, 30, false},  {96, 3840, 2160, 50, false},
    {97, 3840, 2160, 60, false},  {98, 4096, 2160, 24, false},  {99, 4096, 2160, 25, false},
    {100, 4096, 2160, 30, false}, {101, 4096, 2160, 50, false}, {102, 4096, 2160, 60, false},
    {103, 3840, 2160, 24, false}, {104, 3840, 2160, 25, false}, {105, 3840, 2160, 30, false},
    {106, 3840, 2160, 50, false}, {107, 3840, 2160, 60, false},
};

// ------------------------------------------------------------ Detailed timing descriptors

struct Detailed {
    uint32_t clock_khz;
    unsigned hactive, hblank, vactive, vblank, hoffset, hsync, voffset, vsync;
    bool interlaced;
};

// `d` points at 18 readable bytes.
Detailed decode_dtd(const uint8_t *d) {
    return {
        static_cast<uint32_t>(d[0] | d[1] << 8) * 10,
        static_cast<unsigned>(d[2] | (d[4] & 0xf0) << 4),
        static_cast<unsigned>(d[3] | (d[4] & 0x0f) << 8),
        static_cast<unsigned>(d[5] | (d[7] & 0xf0) << 4),
        static_cast<unsigned>(d[6] | (d[7] & 0x0f) << 8),
        static_cast<unsigned>(d[8] | (d[11] & 0xc0) << 2),
        static_cast<unsigned>(d[9] | (d[11] & 0x30) << 4),
        static_cast<unsigned>(d[10] >> 4 | (d[11] & 0x0c) << 2),
        static_cast<unsigned>((d[10] & 0x0f) | (d[11] & 0x03) << 4),
        (d[17] & 0x80) != 0,
    };
}

bool dtd_is_sane(const Detailed &t) {
    return t.clock_khz && t.hactive && t.vactive && t.hblank && t.vblank &&
           t.hoffset + t.hsync <= t.hblank && t.voffset + t.vsync <= t.vblank;
}

// ------------------------------------------------------------ Validation

struct Issues {
    llc_edid_issue *items;
    size_t capacity;
    size_t count = 0;
    bool truncated = false;

    void add(llc_edid_issue_code code, size_t offset, bool fatal) {
        const llc_edid_issue issue = {code, static_cast<uint32_t>(offset), fatal};
        if (count < capacity) {
            items[count++] = issue;
            return;
        }
        truncated = true;
        if (!fatal) return;
        // A full list must still show that a write is blocked.
        for (size_t i = count; i-- > 0;) {
            if (!items[i].fatal) {
                items[i] = issue;
                return;
            }
        }
    }
};

void check_extension(const uint8_t *block, size_t base, Issues &issues) {
    if (block[0] != 0x02) return; // only CTA-861 extensions are inspected
    const size_t d = block[2];
    if (d != 0 && (d < 4 || d > 127)) {
        issues.add(LLC_EDID_ISSUE_BAD_DATA_BLOCK, base + 2, true);
        return;
    }
    if (d == 0) return;
    if (block[1] >= 3) {
        for (size_t i = 4; i < d;) {
            const size_t next = i + 1 + (block[i] & 0x1f);
            if (next > d) {
                issues.add(LLC_EDID_ISSUE_BAD_DATA_BLOCK, base + i, true);
                break;
            }
            i = next;
        }
    }
    for (size_t i = d; i + 18 <= 127 && (block[i] | block[i + 1]); i += 18) {
        if (!dtd_is_sane(decode_dtd(block + i))) issues.add(LLC_EDID_ISSUE_BAD_DTD, base + i, true);
    }
}

// ------------------------------------------------------------ Parsing

void add_mode(llc_edid_info &info, const llc_video_mode &mode) {
    for (size_t i = 0; i < info.mode_count; ++i) {
        llc_video_mode &m = info.modes[i];
        if (m.width == mode.width && m.height == mode.height && m.interlaced == mode.interlaced &&
            std::lround(m.refresh_hz) == std::lround(mode.refresh_hz)) {
            if (!m.vic) m.vic = mode.vic;
            if (!m.pixel_clock_khz) m.pixel_clock_khz = mode.pixel_clock_khz;
            return;
        }
    }
    if (info.mode_count < LLC_EDID_MAX_MODES) info.modes[info.mode_count++] = mode;
}

void add_dtd(llc_edid_info &info, const uint8_t *d, bool preferred) {
    const Detailed t = decode_dtd(d);
    if (!dtd_is_sane(t)) return;
    const double htotal = t.hactive + t.hblank;
    const double vtotal = t.vactive + t.vblank;
    llc_video_mode mode = {};
    mode.width = static_cast<uint16_t>(t.hactive);
    mode.height = static_cast<uint16_t>(t.interlaced ? t.vactive * 2 : t.vactive);
    mode.refresh_hz = t.clock_khz * 1000.0 / (htotal * (t.interlaced ? vtotal + 0.5 : vtotal));
    mode.pixel_clock_khz = t.clock_khz;
    mode.interlaced = t.interlaced;
    mode.preferred = preferred;
    add_mode(info, mode);
}

void add_simple(llc_edid_info &info, unsigned width, unsigned height, unsigned refresh, bool interlaced = false) {
    llc_video_mode mode = {};
    mode.width = static_cast<uint16_t>(width);
    mode.height = static_cast<uint16_t>(height);
    mode.refresh_hz = refresh;
    mode.interlaced = interlaced;
    add_mode(info, mode);
}

void add_svd(llc_edid_info &info, uint8_t svd) {
    const uint8_t vic = (svd >= 129 && svd <= 192) ? svd & 0x7f : svd;
    for (const VicMode &v : kVics) {
        if (v.vic != vic) continue;
        llc_video_mode mode = {};
        mode.width = v.width;
        mode.height = v.height;
        mode.refresh_hz = v.refresh;
        mode.vic = vic;
        mode.interlaced = v.interlaced;
        for (const Timing &t : kTimings) {
            if (t.vic == vic) mode.pixel_clock_khz = t.clock_khz;
        }
        add_mode(info, mode);
        return;
    }
}

void add_established(llc_edid_info &info, const uint8_t *base) {
    struct E { uint16_t w, h; uint8_t hz; bool interlaced; };
    static constexpr E table[17] = {
        {720, 400, 70, false},  {720, 400, 88, false},  {640, 480, 60, false},   {640, 480, 67, false},
        {640, 480, 72, false},  {640, 480, 75, false},  {800, 600, 56, false},   {800, 600, 60, false},
        {800, 600, 72, false},  {800, 600, 75, false},  {832, 624, 75, false},   {1024, 768, 87, true},
        {1024, 768, 60, false}, {1024, 768, 70, false}, {1024, 768, 75, false},  {1280, 1024, 75, false},
        {1152, 870, 75, false},
    };
    const uint32_t bits = static_cast<uint32_t>(base[35]) << 16 | base[36] << 8 | base[37];
    for (unsigned i = 0; i < 17; ++i) {
        if (bits & (0x800000u >> i)) add_simple(info, table[i].w, table[i].h, table[i].hz, table[i].interlaced);
    }
}

void add_standard(llc_edid_info &info, const uint8_t *base) {
    const bool old = base[18] == 1 && base[19] < 3; // before 1.3, aspect 00 meant 1:1
    for (size_t i = 38; i < 54; i += 2) {
        const uint8_t a = base[i], b = base[i + 1];
        if (a == 0 || (a == 1 && b == 1)) continue;
        const unsigned width = (a + 31u) * 8;
        unsigned height = 0;
        switch (b >> 6) {
        case 0: height = old ? width : width * 10 / 16; break;
        case 1: height = width * 3 / 4; break;
        case 2: height = width * 4 / 5; break;
        default: height = width * 9 / 16; break;
        }
        add_simple(info, width, height, (b & 0x3f) + 60u);
    }
}

void parse_data_block(llc_edid_info &info, unsigned tag, const uint8_t *p, size_t length) {
    switch (tag) {
    case 1:
        for (size_t i = 0; i + 3 <= length && info.audio_count < LLC_EDID_MAX_AUDIO; i += 3) {
            llc_audio_descriptor &a = info.audio[info.audio_count++];
            a.format = (p[i] >> 3) & 0x0f;
            a.max_channels = (p[i] & 0x07) + 1;
            a.rate_mask = p[i + 1] & 0x7f;
            a.detail = p[i + 2];
        }
        break;
    case 2:
        for (size_t i = 0; i < length; ++i) add_svd(info, p[i]);
        break;
    case 3:
        if (length >= 3 && p[0] == 0x03 && p[1] == 0x0c && p[2] == 0x00) info.has_hdmi_vsdb = true;
        break;
    case 4:
        if (length >= 1) info.speaker_allocation = p[0];
        break;
    case 7: // extended tag 6: HDR static metadata, EOTF bit 2 is SMPTE ST 2084
        if (length >= 2 && p[0] == 6 && (p[1] & 0x04)) info.supports_hdr10 = true;
        break;
    default:
        break;
    }
}

void parse_extension(llc_edid_info &info, const uint8_t *block) {
    if (block[0] != 0x02) return;
    const size_t d = block[2];
    if (d < 4 || d > 127) return;
    if (block[1] >= 3) {
        for (size_t i = 4; i < d;) {
            const size_t length = block[i] & 0x1f;
            if (i + 1 + length > d) break;
            parse_data_block(info, block[i] >> 5, block + i + 1, length);
            i += 1 + length;
        }
    }
    for (size_t i = d; i + 18 <= 127 && (block[i] | block[i + 1]); i += 18) add_dtd(info, block + i, false);
}

// ------------------------------------------------------------ Building

const Timing *find_timing(const llc_video_mode &mode) {
    if (mode.interlaced || !std::isfinite(mode.refresh_hz)) return nullptr;
    for (const Timing &t : kTimings) {
        if (t.width == mode.width && t.height == mode.height && std::fabs(mode.refresh_hz - t.refresh) < 0.5) return &t;
    }
    return nullptr;
}

const Timing *timing_for_vic(uint8_t vic) {
    for (const Timing &t : kTimings) {
        if (t.vic == vic) return &t;
    }
    return nullptr;
}

void encode_dtd(uint8_t *d, const Timing &t) {
    const unsigned clock = t.clock_khz / 10;
    const unsigned hblank = t.hfp + t.hsync + t.hbp;
    const unsigned vblank = t.vfp + t.vsync + t.vbp;
    constexpr unsigned width_mm = 530, height_mm = 300;
    d[0] = clock & 0xff;
    d[1] = clock >> 8;
    d[2] = t.width & 0xff;
    d[3] = hblank & 0xff;
    d[4] = (t.width >> 8) << 4 | hblank >> 8;
    d[5] = t.height & 0xff;
    d[6] = vblank & 0xff;
    d[7] = (t.height >> 8) << 4 | vblank >> 8;
    d[8] = t.hfp & 0xff;
    d[9] = t.hsync & 0xff;
    d[10] = (t.vfp & 0x0f) << 4 | (t.vsync & 0x0f);
    d[11] = (t.hfp >> 8) << 6 | (t.hsync >> 8) << 4 | (t.vfp >> 4) << 2 | t.vsync >> 4;
    d[12] = width_mm & 0xff;
    d[13] = height_mm & 0xff;
    d[14] = (width_mm >> 8) << 4 | height_mm >> 8;
    d[17] = 0x18 | (t.vpositive ? 0x04 : 0) | (t.hpositive ? 0x02 : 0);
}

void set_checksum(uint8_t *block) {
    unsigned sum = 0;
    for (size_t i = 0; i < kBlock - 1; ++i) sum += block[i];
    block[kBlock - 1] = static_cast<uint8_t>(0u - sum);
}

// Appends CTA data blocks, keeping the checksum byte free.
struct BlockWriter {
    uint8_t *block;
    size_t at = 4;
    bool overflow = false;

    void add(unsigned tag, const uint8_t *payload, size_t length) {
        if (length > 31 || at + 1 + length > kBlock - 1) {
            overflow = true;
            return;
        }
        block[at++] = static_cast<uint8_t>(tag << 5 | length);
        std::memcpy(block + at, payload, length);
        at += length;
    }
};

} // namespace

extern "C" llc_status llc_edid_validate(const uint8_t *data, size_t size, llc_edid_issue *issues, size_t capacity,
                                        size_t *count) {
    if (!data || !count || (!issues && capacity)) return LLC_ERR_INVALID_ARGUMENT;
    Issues out{issues, capacity};
    if (size < kBlock || size % kBlock != 0 || size > LLC_EDID_MAX_SIZE) {
        out.add(LLC_EDID_ISSUE_BAD_LENGTH, 0, true);
    }
    if (size >= kBlock) {
        if (std::memcmp(data, kHeader, sizeof kHeader) != 0) out.add(LLC_EDID_ISSUE_BAD_HEADER, 0, true);
        const size_t present = std::min<size_t>(size, LLC_EDID_MAX_SIZE) / kBlock;
        const size_t declared = size_t{data[126]} + 1;
        if (declared > present) out.add(LLC_EDID_ISSUE_MISSING_EXTENSION, 126, true);
        if (declared < present) out.add(LLC_EDID_ISSUE_BAD_LENGTH, declared * kBlock, true);
        for (size_t b = 0; b < present; ++b) {
            unsigned sum = 0;
            for (size_t i = 0; i < kBlock; ++i) sum += data[b * kBlock + i];
            if (sum & 0xff) out.add(LLC_EDID_ISSUE_BAD_CHECKSUM, b * kBlock + 127, true);
        }
        for (size_t at = 54; at <= 108; at += 18) {
            if ((data[at] | data[at + 1]) && !dtd_is_sane(decode_dtd(data + at))) {
                out.add(LLC_EDID_ISSUE_BAD_DTD, at, true);
            }
        }
        if (!(data[54] | data[55])) out.add(LLC_EDID_ISSUE_NO_PREFERRED_MODE, 54, false);
        for (size_t b = 1; b < std::min(present, declared); ++b) check_extension(data + b * kBlock, b * kBlock, out);
    }
    *count = out.count;
    return out.truncated ? LLC_ERR_BUFFER_TOO_SMALL : LLC_OK;
}

extern "C" llc_status llc_edid_parse(const uint8_t *data, size_t size, llc_edid_info *out) {
    if (!data || !out) return LLC_ERR_INVALID_ARGUMENT;
    std::memset(out, 0, sizeof *out);
    if (size < kBlock || std::memcmp(data, kHeader, sizeof kHeader) != 0) return LLC_ERR_BAD_DATA;

    const unsigned id = data[8] << 8 | data[9];
    for (int i = 0; i < 3; ++i) {
        const unsigned letter = (id >> (10 - 5 * i)) & 0x1f;
        out->manufacturer[i] = (letter >= 1 && letter <= 26) ? static_cast<char>('A' + letter - 1) : '?';
    }
    out->product_code = static_cast<uint16_t>(data[10] | data[11] << 8);
    out->block_count = std::min({size / kBlock, size_t{data[126]} + 1, size_t{LLC_EDID_MAX_SIZE} / kBlock});

    for (size_t at = 54; at <= 108; at += 18) {
        const uint8_t *d = data + at;
        if (d[0] | d[1]) {
            add_dtd(*out, d, at == 54);
        } else if (d[3] == 0xfc) {
            size_t n = 0;
            while (n < 13 && d[5 + n] != 0x0a && d[5 + n] != 0) {
                const uint8_t c = d[5 + n];
                out->name[n] = (c >= 0x20 && c < 0x7f) ? static_cast<char>(c) : '?';
                ++n;
            }
            while (n && out->name[n - 1] == ' ') --n;
            out->name[n] = 0;
        }
    }
    add_standard(*out, data);
    add_established(*out, data);
    for (size_t b = 1; b < out->block_count; ++b) parse_extension(*out, data + b * kBlock);
    return LLC_OK;
}

extern "C" llc_status llc_edid_fix_checksums(uint8_t *data, size_t size) {
    if (!data || size == 0 || size % kBlock != 0) return LLC_ERR_INVALID_ARGUMENT;
    for (size_t at = 0; at < size; at += kBlock) set_checksum(data + at);
    return LLC_OK;
}

extern "C" llc_status llc_edid_build(const llc_edid_spec *spec, uint8_t *out, size_t capacity, size_t *size) {
    if (!spec || !out || !size) return LLC_ERR_INVALID_ARGUMENT;
    if (capacity < 2 * kBlock) return LLC_ERR_BUFFER_TOO_SMALL;
    if (spec->mode_count == 0 || spec->mode_count > LLC_EDID_MAX_MODES || spec->audio_count > LLC_EDID_MAX_AUDIO) {
        return LLC_ERR_INVALID_ARGUMENT;
    }
    size_t name_length = 0;
    for (; name_length < sizeof spec->name && spec->name[name_length]; ++name_length) {
        const unsigned char c = static_cast<unsigned char>(spec->name[name_length]);
        if (c < 0x20 || c >= 0x7f) return LLC_ERR_INVALID_ARGUMENT;
    }
    if (name_length > 13) return LLC_ERR_INVALID_ARGUMENT;

    uint8_t channels = 0;
    for (size_t i = 0; i < spec->audio_count; ++i) {
        const llc_audio_descriptor &a = spec->audio[i];
        if (a.format < 1 || a.format > 14 || a.max_channels < 1 || a.max_channels > 8 || a.rate_mask == 0 ||
            a.rate_mask > 0x7f) {
            return LLC_ERR_INVALID_ARGUMENT;
        }
        channels = std::max(channels, a.max_channels);
    }

    // Requested modes, then fallbacks. 1080p60 is a fallback only for sinks that go that high.
    const Timing *modes[LLC_EDID_MAX_MODES + 3];
    size_t mode_count = 0;
    auto add = [&](const Timing *t) {
        if (std::find(modes, modes + mode_count, t) == modes + mode_count) modes[mode_count++] = t;
    };
    for (size_t i = 0; i < spec->mode_count; ++i) {
        const Timing *t = find_timing(spec->modes[i]);
        if (!t) return LLC_ERR_UNSUPPORTED;
        add(t);
    }
    const Timing &preferred = *modes[0];
    if (preferred.height >= 1080) add(timing_for_vic(16));
    add(timing_for_vic(4));
    add(timing_for_vic(1));

    uint32_t max_clock = 0;
    unsigned max_refresh = 0, max_line_khz = 0;
    for (size_t i = 0; i < mode_count; ++i) {
        const Timing &t = *modes[i];
        const unsigned htotal = t.width + t.hfp + t.hsync + t.hbp;
        max_clock = std::max(max_clock, t.clock_khz);
        max_refresh = std::max<unsigned>(max_refresh, t.refresh);
        max_line_khz = std::max(max_line_khz, (t.clock_khz + htotal - 1) / htotal);
    }

    uint8_t edid[2 * kBlock] = {};
    uint8_t *base = edid;
    std::memcpy(base, kHeader, sizeof kHeader);
    constexpr unsigned maker = 12u << 10 | 12u << 5 | 3u; // "LLC"
    base[8] = maker >> 8;
    base[9] = maker & 0xff;
    base[10] = 1;    // product code
    base[17] = 36;   // 2026
    base[18] = 1;
    base[19] = 3;    // EDID 1.3, as HDMI expects
    base[20] = 0x80; // digital
    base[21] = 53;
    base[22] = 30;
    base[23] = 120;  // gamma 2.2
    base[24] = 0x0e; // RGB colour, sRGB, first descriptor is preferred
    constexpr uint8_t srgb[10] = {0xee, 0x91, 0xa3, 0x54, 0x4c, 0x99, 0x26, 0x0f, 0x50, 0x54};
    std::memcpy(base + 25, srgb, sizeof srgb);
    base[35] = 0x20; // 640x480p60
    std::memset(base + 38, 0x01, 16);
    base[38] = 0x81; // 1280x720p60
    base[39] = 0xc0;

    encode_dtd(base + 54, preferred);
    encode_dtd(base + 72, *timing_for_vic(preferred.height >= 1080 && preferred.vic != 16 ? 16 : 4));

    uint8_t *name = base + 90;
    name[3] = 0xfc;
    std::memset(name + 5, ' ', 13);
    const char *text = name_length ? spec->name : "Capture";
    const size_t text_length = name_length ? name_length : 7;
    std::memcpy(name + 5, text, text_length);
    if (text_length < 13) name[5 + text_length] = 0x0a;

    uint8_t *range = base + 108;
    range[3] = 0xfd;
    range[5] = 23;
    range[6] = static_cast<uint8_t>(max_refresh + 1);
    range[7] = 15;
    range[8] = static_cast<uint8_t>(max_line_khz + 1);
    range[9] = static_cast<uint8_t>((max_clock + 9999) / 10000);
    range[11] = 0x0a;
    std::memset(range + 12, ' ', 6);
    base[126] = 1;

    uint8_t *ext = edid + kBlock;
    ext[0] = 0x02;
    ext[1] = 0x03;
    ext[3] = 0x81 | (spec->audio_count ? 0x40 : 0); // shows the whole picture, one native DTD, basic audio
    BlockWriter writer{ext};

    uint8_t svds[31];
    size_t svd_count = 0;
    for (size_t i = 0; i < mode_count && svd_count < sizeof svds; ++i) {
        const uint8_t vic = modes[i]->vic;
        if (!vic) continue;
        svds[svd_count++] = (i == 0 && vic <= 64) ? vic | 0x80 : vic;
    }
    writer.add(2, svds, svd_count);

    if (spec->audio_count) {
        uint8_t sads[LLC_EDID_MAX_AUDIO * 3];
        for (size_t i = 0; i < spec->audio_count; ++i) {
            const llc_audio_descriptor &a = spec->audio[i];
            sads[i * 3] = static_cast<uint8_t>(a.format << 3 | (a.max_channels - 1));
            sads[i * 3 + 1] = a.rate_mask;
            sads[i * 3 + 2] = a.detail;
        }
        for (size_t at = 0; at < spec->audio_count * 3; at += 30) { // ten descriptors fit one block
            writer.add(1, sads + at, std::min<size_t>(30, spec->audio_count * 3 - at));
        }
        // FL/FR, then LFE, FC, RL/RR for 5.1, plus RLC/RRC for 7.1.
        const uint8_t speakers[3] = {static_cast<uint8_t>(channels > 6 ? 0x4f : channels > 2 ? 0x0f : 0x01), 0, 0};
        writer.add(4, speakers, sizeof speakers);
    }

    // HDMI VSDB: physical address 1.0.0.0 and the TMDS limit up to 340 MHz.
    const uint8_t hdmi[7] = {0x03, 0x0c, 0x00, 0x10, 0x00, 0x00,
                             static_cast<uint8_t>((std::min<uint32_t>(max_clock, 340000) + 4999) / 5000)};
    writer.add(3, hdmi, sizeof hdmi);
    if (max_clock > 600000) return LLC_ERR_UNSUPPORTED;
    if (max_clock > 340000) { // HDMI Forum VSDB with SCDC, needed above 340 MHz
        const uint8_t forum[7] = {0xd8, 0x5d, 0xc4, 0x01, 120, 0x80, 0x00}; // 600 MHz, the HDMI 2.0 ceiling
        writer.add(3, forum, sizeof forum);
    }
    // Video capability: every format is shown whole, and the source may choose the RGB range.
    const uint8_t capability[2] = {0x00, 0x4a};
    writer.add(7, capability, sizeof capability);
    if (writer.overflow) return LLC_ERR_UNSUPPORTED;
    ext[2] = static_cast<uint8_t>(writer.at);

    set_checksum(base);
    set_checksum(ext);
    std::memcpy(out, edid, sizeof edid);
    *size = sizeof edid;
    return LLC_OK;
}
