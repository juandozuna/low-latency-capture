// Minimal ABI declarations taken from the public NDI headers (Processing.NDI.structs.h, .Find.h, .Recv.h).
// Those header files carry the MIT licence below. It covers the headers only, not the NDI SDK or library.
//
// Copyright (C) 2023-2026 Vizrt NDI AB. All rights reserved.
//
// Permission is hereby granted, free of charge, to any person obtaining a copy of this software and
// associated documentation files(the "Software"), to deal in the Software without restriction, including
// without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and / or sell
// copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the
// following conditions :
//
// The above copyright notice and this permission notice shall be included in all copies or substantial
// portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT
// LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO
// EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER
// IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR
// THE USE OR OTHER DEALINGS IN THE SOFTWARE.
#pragma once
#include <stdbool.h>
#include <stdint.h>

typedef struct {
    const char *p_ndi_name;
    const char *p_url_address;
} ndi_source_t;

typedef struct {
    int xres, yres;
    uint32_t FourCC;
    int frame_rate_N, frame_rate_D;
    float picture_aspect_ratio;
    int frame_format_type;
    int64_t timecode;
    uint8_t *p_data;
    int line_stride_in_bytes;
    const char *p_metadata;
    int64_t timestamp;
} ndi_video_frame_v2_t;

typedef struct {
    int sample_rate, no_channels, no_samples;
    int64_t timecode;
    uint32_t FourCC;
    uint8_t *p_data;
    int channel_stride_in_bytes;
    const char *p_metadata;
    int64_t timestamp;
} ndi_audio_frame_v3_t;

typedef struct {
    bool show_local_sources;
    const char *p_groups;
    const char *p_extra_ips;
} ndi_find_create_t;

typedef struct {
    ndi_source_t source_to_connect_to;
    int color_format;
    int bandwidth;
    bool allow_video_fields;
    const char *p_ndi_recv_name;
} ndi_recv_create_v3_t;

typedef struct {
    int video_frames, audio_frames, metadata_frames;
} ndi_recv_queue_t;

enum {
    ndi_frame_type_none = 0,
    ndi_frame_type_video = 1,
    ndi_frame_type_audio = 2,
    ndi_frame_type_error = 4,
    ndi_frame_type_status_change = 100,
};
enum { ndi_recv_bandwidth_highest = 100, ndi_recv_color_format_fastest = 100 };

_Static_assert(sizeof(ndi_video_frame_v2_t) == 72, "NDI video frame layout");
_Static_assert(sizeof(ndi_audio_frame_v3_t) == 64, "NDI audio frame layout");
_Static_assert(sizeof(ndi_recv_create_v3_t) == 40, "NDI receiver settings layout");
