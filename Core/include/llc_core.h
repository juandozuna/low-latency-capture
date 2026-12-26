// Portable core, C ABI. Shared by macOS now and Windows later.
// Rules: no exceptions cross this boundary, no allocation in functions marked RT (real-time safe).
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    LLC_OK = 0,
    LLC_ERR_INVALID_ARGUMENT = 1,
    LLC_ERR_BUFFER_TOO_SMALL = 2,
    LLC_ERR_BAD_DATA = 3,
    LLC_ERR_UNSUPPORTED = 4,
} llc_status;

// ---------------------------------------------------------------- EDID
#define LLC_EDID_BLOCK_SIZE 128
#define LLC_EDID_MAX_SIZE 512
#define LLC_EDID_MAX_MODES 64
#define LLC_EDID_MAX_AUDIO 16
#define LLC_EDID_MAX_ISSUES 32

typedef struct {
    uint16_t width, height;
    double refresh_hz;
    uint32_t pixel_clock_khz; // 0 when only a VIC is known
    uint8_t vic;              // CTA-861 VIC, 0 when none
    bool interlaced;
    bool preferred;
} llc_video_mode;

// CTA-861 audio format codes used by this app.
typedef enum {
    LLC_AUDIO_LPCM = 1,
    LLC_AUDIO_AC3 = 2,
    LLC_AUDIO_DTS = 7,
    LLC_AUDIO_EAC3 = 10,
    LLC_AUDIO_DTS_HD = 11,
    LLC_AUDIO_TRUEHD = 12,
} llc_audio_format;

typedef struct {
    uint8_t format;       // llc_audio_format
    uint8_t max_channels; // 1...8
    uint8_t rate_mask;    // CTA-861 SAD byte 2: bit0 32k, bit1 44.1k, bit2 48k, bit3 88.2k, bit4 96k, bit5 176.4k, bit6 192k
    uint8_t detail;       // CTA-861 SAD byte 3 as is
} llc_audio_descriptor;

typedef struct {
    char manufacturer[4];
    uint16_t product_code;
    char name[14];
    size_t block_count;
    size_t mode_count;
    llc_video_mode modes[LLC_EDID_MAX_MODES];
    size_t audio_count;
    llc_audio_descriptor audio[LLC_EDID_MAX_AUDIO];
    uint8_t speaker_allocation;
    bool has_hdmi_vsdb;
    bool supports_hdr10;
} llc_edid_info;

typedef enum {
    LLC_EDID_ISSUE_BAD_LENGTH = 1,
    LLC_EDID_ISSUE_BAD_HEADER = 2,
    LLC_EDID_ISSUE_BAD_CHECKSUM = 3,
    LLC_EDID_ISSUE_MISSING_EXTENSION = 4,
    LLC_EDID_ISSUE_BAD_DTD = 5,
    LLC_EDID_ISSUE_BAD_DATA_BLOCK = 6,
    LLC_EDID_ISSUE_NO_PREFERRED_MODE = 7,
} llc_edid_issue_code;

typedef struct {
    int32_t code;       // llc_edid_issue_code
    uint32_t offset;    // byte offset the issue refers to
    bool fatal;         // fatal issues must block a write
} llc_edid_issue;

// What the EDID should advertise. The builder adds safe fallback modes (720p60, 640x480p60) itself.
typedef struct {
    char name[14];
    size_t mode_count;
    llc_video_mode modes[LLC_EDID_MAX_MODES]; // first one is preferred
    size_t audio_count;
    llc_audio_descriptor audio[LLC_EDID_MAX_AUDIO];
} llc_edid_spec;

llc_status llc_edid_validate(const uint8_t *data, size_t size, llc_edid_issue *issues, size_t capacity, size_t *count);
llc_status llc_edid_parse(const uint8_t *data, size_t size, llc_edid_info *out);
llc_status llc_edid_build(const llc_edid_spec *spec, uint8_t *out, size_t capacity, size_t *size);
llc_status llc_edid_fix_checksums(uint8_t *data, size_t size);

// ---------------------------------------------------------------- IEC 61937 (Dolby/DTS inside a PCM stream)
typedef enum {
    LLC_BITSTREAM_NONE = 0,
    LLC_BITSTREAM_AC3 = 1,
    LLC_BITSTREAM_EAC3 = 2,
    LLC_BITSTREAM_DTS = 3,
    LLC_BITSTREAM_TRUEHD = 4,
    LLC_BITSTREAM_OTHER = 5,
} llc_bitstream_kind;

typedef struct llc_iec61937_scanner llc_iec61937_scanner;
// Payload is byte-swapped to normal big-endian elementary stream order. Valid only during the callback.
typedef void (*llc_burst_callback)(void *context, llc_bitstream_kind kind, const uint8_t *payload, size_t size);

llc_iec61937_scanner *llc_iec61937_create(void);
void llc_iec61937_destroy(llc_iec61937_scanner *);
void llc_iec61937_reset(llc_iec61937_scanner *);
// RT. Interleaved 16-bit stereo frames, bit-exact from the card. Bursts may span calls.
void llc_iec61937_push(llc_iec61937_scanner *, const int16_t *frames, size_t frame_count, llc_burst_callback, void *context);
// RT. Stays on the last kind until about 250 ms (at 48 kHz) pass with no valid burst, then returns NONE.
llc_bitstream_kind llc_iec61937_current(const llc_iec61937_scanner *);
// RT. True from the first sync word on, so the caller can mute before a full burst is confirmed.
bool llc_iec61937_suspect(const llc_iec61937_scanner *);

// ---------------------------------------------------------------- Audio ring (single producer, single consumer, lock-free)
typedef struct llc_ring llc_ring;
llc_ring *llc_ring_create(uint32_t channels, uint32_t capacity_frames);
void llc_ring_destroy(llc_ring *);
uint32_t llc_ring_write(llc_ring *, const float *interleaved, uint32_t frames); // RT, returns frames written
uint32_t llc_ring_read(llc_ring *, float *interleaved, uint32_t frames);        // RT, returns frames read
uint32_t llc_ring_fill(const llc_ring *);                                       // RT
void llc_ring_drop(llc_ring *, uint32_t frames);                                // RT, consumer side only

// ---------------------------------------------------------------- Clock drift
// PI controller. Two devices never share a clock, so the reader resamples by `ratio` to hold the target fill.
typedef struct {
    double target_fill_frames;
    double integral;
    double smoothed_fill;
    double ratio;     // input frames consumed per output frame, clamped to 0.995...1.005
    bool primed;
} llc_drift;
void llc_drift_init(llc_drift *, double target_fill_frames);
double llc_drift_update(llc_drift *, double fill_frames, double elapsed_seconds); // RT, returns ratio

// ---------------------------------------------------------------- MacroSilicon images
// MS2109: 2 KB EEPROM. magic A5 5A, big-endian code length at 0x02, code at 0x30, EDID (256 bytes) normally at 0x182,
// trailer after the code: BE16 sum of 0x02..0x2F, then BE16 sum of the code area.
llc_status llc_ms2109_validate(const uint8_t *image, size_t size);
llc_status llc_ms2109_find_edid(const uint8_t *image, size_t size, size_t *offset, size_t *edid_size);
// Replaces the EDID and recomputes checksums. Must change no byte outside the EDID and the trailer.
llc_status llc_ms2109_replace_edid(uint8_t *image, size_t size, const uint8_t *edid, size_t edid_size);
// MS2130: whole firmware in SPI flash. Refuse (LLC_ERR_UNSUPPORTED) any layout that is not fully understood.
llc_status llc_ms2130_validate(const uint8_t *image, size_t size);
llc_status llc_ms2130_find_edid(const uint8_t *image, size_t size, size_t *offset, size_t *edid_size);
llc_status llc_ms2130_replace_edid(uint8_t *image, size_t size, const uint8_t *edid, size_t edid_size);

#ifdef __cplusplus
}
#endif
