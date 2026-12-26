// Run-time loader for the NDI library with a small C API of our own. No NDI types appear here.
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct cndi_library cndi_library;
typedef struct cndi_finder cndi_finder;
typedef struct cndi_receiver cndi_receiver;

#define CNDI_FOURCC_UYVY 0x59565955u
#define CNDI_FOURCC_UYVA 0x41565955u
#define CNDI_FOURCC_FLTP 0x70544c46u

// Tries the app's Frameworks folder, NDI_RUNTIME_DIR_V6, NDI_RUNTIME_DIR_V5, then /usr/local/lib.
// Returns NULL and fills `error` when nothing usable is found. A library is never unloaded.
cndi_library *cndi_open(char *error, size_t error_length);
// Same, but tries exactly these files.
cndi_library *cndi_open_paths(const char *const *paths, size_t count, char *error, size_t error_length);
const char *cndi_version(const cndi_library *library);

typedef struct {
    const char *name;    // "MACHINE (SOURCE)", UTF-8
    const char *address; // may be NULL
} cndi_source;

cndi_finder *cndi_finder_create(cndi_library *library);
void cndi_finder_destroy(cndi_finder *finder);
// Returns early when the list changes.
bool cndi_finder_wait(cndi_finder *finder, uint32_t timeout_ms);
// The array and its strings stay valid until the next call or destroy.
const cndi_source *cndi_finder_sources(cndi_finder *finder, uint32_t *count);

typedef enum {
    CNDI_FRAME_NONE = 0,
    CNDI_FRAME_VIDEO,
    CNDI_FRAME_AUDIO,
    CNDI_FRAME_STATUS_CHANGE,
    CNDI_FRAME_ERROR, // connection lost
    CNDI_FRAME_OTHER,
} cndi_frame_type;

typedef enum {
    CNDI_SCAN_INTERLEAVED = 0, // both fields woven into one frame
    CNDI_SCAN_PROGRESSIVE = 1,
    CNDI_SCAN_FIELD_0 = 2, // upper field alone
    CNDI_SCAN_FIELD_1 = 3, // lower field alone
} cndi_scan;

typedef struct {
    int32_t width, height;
    uint32_t fourcc;
    int32_t rate_numerator, rate_denominator;
    float picture_aspect; // 0 means square pixels
    int32_t scan;         // cndi_scan
    const uint8_t *data;
    int32_t stride;       // bytes, 0 means tightly packed
} cndi_video;

typedef struct {
    int32_t sample_rate, channels, samples; // samples per channel
    uint32_t fourcc;
    const uint8_t *data;    // planar float32 when fourcc is FLTP
    int32_t channel_stride; // bytes
} cndi_audio;

typedef struct {
    cndi_video video;
    cndi_audio audio;
    uint64_t opaque[10]; // the library's own frame, needed to free it
    int32_t type;        // cndi_frame_type
} cndi_frame;

// Highest bandwidth, fastest color format, fields allowed. NULL when the library refuses.
cndi_receiver *cndi_receiver_create(cndi_library *library, const char *source_name, const char *receiver_name);
void cndi_receiver_destroy(cndi_receiver *receiver);
cndi_frame_type cndi_receiver_capture(cndi_receiver *receiver, cndi_frame *frame, uint32_t timeout_ms);
// Releases a video or audio frame. Safe for other types.
void cndi_receiver_free(cndi_receiver *receiver, cndi_frame *frame);
int cndi_receiver_video_queue_depth(cndi_receiver *receiver);
int cndi_receiver_connections(cndi_receiver *receiver);
// The encoder's web page, or NULL. Release with cndi_receiver_free_string.
const char *cndi_receiver_web_control(cndi_receiver *receiver);
void cndi_receiver_free_string(cndi_receiver *receiver, const char *string);

#ifdef __cplusplus
}
#endif
