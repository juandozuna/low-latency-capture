// MS2109 and MS2130 image layouts follow probonopd/ms21xx-edid. See Core/THIRD_PARTY.md.
#include "llc_core.h"

#include <cstring>
#include <new>
#include <vector>

namespace {

enum class Chip { MS2109, MS2130 };

constexpr size_t kEepromSize = 2048;
constexpr size_t kCodeStart = 0x30;
constexpr size_t kEdidSize = 2 * LLC_EDID_BLOCK_SIZE;
constexpr uint8_t kEdidHeader[8] = {0x00, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x00};

struct Layout {
    size_t trailer;
    size_t edid;
};

uint16_t sum16(const uint8_t *data, size_t from, size_t to) {
    uint16_t sum = 0;
    for (size_t i = from; i < to; ++i) sum = static_cast<uint16_t>(sum + data[i]);
    return sum;
}

uint16_t be16(const uint8_t *p) { return static_cast<uint16_t>(p[0] << 8 | p[1]); }

void put_be16(uint8_t *p, uint16_t value) {
    p[0] = value >> 8;
    p[1] = value & 0xff;
}

uint16_t header_sum(Chip chip, const uint8_t *image) {
    // The MS2130 leaves its version bytes 0x0c..0x0f out of the sum.
    if (chip == Chip::MS2130) {
        return static_cast<uint16_t>(sum16(image, 2, 0x0c) + sum16(image, 0x10, 0x30));
    }
    return sum16(image, 2, 0x30);
}

// The only EDID shape understood: base block plus one CTA extension, both intact.
bool is_replaceable_edid(const uint8_t *edid) {
    return std::memcmp(edid, kEdidHeader, sizeof kEdidHeader) == 0 && edid[126] == 1 && edid[128] == 2 &&
           (sum16(edid, 0, 128) & 0xff) == 0 && (sum16(edid, 128, 256) & 0xff) == 0;
}

llc_status inspect(Chip chip, const uint8_t *image, size_t size, Layout &layout) {
    if (!image) return LLC_ERR_INVALID_ARGUMENT;
    if (chip == Chip::MS2109) {
        if (size != kEepromSize || image[0] != 0xa5 || image[1] != 0x5a) return LLC_ERR_UNSUPPORTED;
        // A smaller EEPROM reads back wrapped around; writing 2 KB would destroy its start.
        if (std::memcmp(image, image + kEepromSize / 2, kEepromSize / 2) == 0) return LLC_ERR_UNSUPPORTED;
    } else {
        if (size < kCodeStart + 4 || image[0] != 0x3c || image[1] != 0xc3) return LLC_ERR_UNSUPPORTED;
    }
    const size_t trailer = kCodeStart + be16(image + 2);
    if (trailer + 4 > size) return LLC_ERR_BAD_DATA;
    if (be16(image + trailer) != header_sum(chip, image) || be16(image + trailer + 2) != sum16(image, kCodeStart, trailer)) {
        return LLC_ERR_BAD_DATA;
    }
    size_t found = 0, at = 0;
    for (size_t i = kCodeStart; i + sizeof kEdidHeader <= trailer; ++i) {
        if (std::memcmp(image + i, kEdidHeader, sizeof kEdidHeader) == 0) {
            at = i;
            ++found;
        }
    }
    if (found != 1 || at + kEdidSize > trailer) return LLC_ERR_UNSUPPORTED;
    if ((sum16(image, at, at + 128) & 0xff) != 0) return LLC_ERR_BAD_DATA;
    if (image[at + 126] != 1 || image[at + 128] != 2) return LLC_ERR_UNSUPPORTED;
    if ((sum16(image, at + 128, at + 256) & 0xff) != 0) return LLC_ERR_BAD_DATA;
    layout = {trailer, at};
    return LLC_OK;
}

llc_status find(Chip chip, const uint8_t *image, size_t size, size_t *offset, size_t *edid_size) {
    if (!offset || !edid_size) return LLC_ERR_INVALID_ARGUMENT;
    Layout layout;
    const llc_status status = inspect(chip, image, size, layout);
    if (status != LLC_OK) return status;
    *offset = layout.edid;
    *edid_size = kEdidSize;
    return LLC_OK;
}

llc_status replace(Chip chip, uint8_t *image, size_t size, const uint8_t *edid, size_t edid_size) {
    if (!edid) return LLC_ERR_INVALID_ARGUMENT;
    Layout layout;
    llc_status status = inspect(chip, image, size, layout);
    if (status != LLC_OK) return status;
    if (edid_size != kEdidSize) return LLC_ERR_UNSUPPORTED;

    llc_edid_issue issues[LLC_EDID_MAX_ISSUES];
    size_t count = 0;
    status = llc_edid_validate(edid, edid_size, issues, LLC_EDID_MAX_ISSUES, &count);
    if (status != LLC_OK) return LLC_ERR_BAD_DATA;
    for (size_t i = 0; i < count; ++i) {
        if (issues[i].fatal) return LLC_ERR_BAD_DATA;
    }
    if (!is_replaceable_edid(edid)) return LLC_ERR_UNSUPPORTED;

    // Edit a copy so a refusal leaves the caller's image untouched.
    try {
        std::vector<uint8_t> out(image, image + size);
        std::memcpy(out.data() + layout.edid, edid, kEdidSize);
        put_be16(out.data() + layout.trailer, header_sum(chip, out.data()));
        put_be16(out.data() + layout.trailer + 2, sum16(out.data(), kCodeStart, layout.trailer));
        Layout check;
        status = inspect(chip, out.data(), out.size(), check);
        if (status != LLC_OK) return status;
        std::memcpy(image, out.data(), size);
    } catch (const std::bad_alloc &) {
        return LLC_ERR_BUFFER_TOO_SMALL;
    }
    return LLC_OK;
}

} // namespace

extern "C" llc_status llc_ms2109_validate(const uint8_t *image, size_t size) {
    Layout layout;
    return inspect(Chip::MS2109, image, size, layout);
}

extern "C" llc_status llc_ms2109_find_edid(const uint8_t *image, size_t size, size_t *offset, size_t *edid_size) {
    return find(Chip::MS2109, image, size, offset, edid_size);
}

extern "C" llc_status llc_ms2109_replace_edid(uint8_t *image, size_t size, const uint8_t *edid, size_t edid_size) {
    return replace(Chip::MS2109, image, size, edid, edid_size);
}

extern "C" llc_status llc_ms2130_validate(const uint8_t *image, size_t size) {
    Layout layout;
    return inspect(Chip::MS2130, image, size, layout);
}

extern "C" llc_status llc_ms2130_find_edid(const uint8_t *image, size_t size, size_t *offset, size_t *edid_size) {
    return find(Chip::MS2130, image, size, offset, edid_size);
}

extern "C" llc_status llc_ms2130_replace_edid(uint8_t *image, size_t size, const uint8_t *edid, size_t edid_size) {
    return replace(Chip::MS2130, image, size, edid, edid_size);
}
