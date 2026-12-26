#include "cndi.h"
#include "ndi_abi.h"

#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// Function names and signatures match the exported C API in the public headers.
#define NDI_SYMBOLS(X) \
    X(bool, initialize, (void)) \
    X(const char *, version, (void)) \
    X(void *, find_create_v2, (const ndi_find_create_t *)) \
    X(void, find_destroy, (void *)) \
    X(bool, find_wait_for_sources, (void *, uint32_t)) \
    X(const ndi_source_t *, find_get_current_sources, (void *, uint32_t *)) \
    X(void *, recv_create_v3, (const ndi_recv_create_v3_t *)) \
    X(void, recv_destroy, (void *)) \
    X(int, recv_capture_v3, (void *, ndi_video_frame_v2_t *, ndi_audio_frame_v3_t *, void *, uint32_t)) \
    X(void, recv_free_video_v2, (void *, const ndi_video_frame_v2_t *)) \
    X(void, recv_free_audio_v3, (void *, const ndi_audio_frame_v3_t *)) \
    X(void, recv_free_string, (void *, const char *)) \
    X(const char *, recv_get_web_control, (void *)) \
    X(void, recv_get_queue, (void *, ndi_recv_queue_t *)) \
    X(int, recv_get_no_connections, (void *))

struct cndi_library {
#define FIELD(result, name, args) result (*name) args;
    NDI_SYMBOLS(FIELD)
#undef FIELD
};

struct cndi_finder {
    cndi_library *library;
    void *instance;
};

struct cndi_receiver {
    cndi_library *library;
    void *instance;
};

_Static_assert(sizeof(cndi_source) == sizeof(ndi_source_t), "source layout");
_Static_assert(sizeof(((cndi_frame *)0)->opaque) >= sizeof(ndi_video_frame_v2_t), "video frame storage");
_Static_assert(sizeof(((cndi_frame *)0)->opaque) >= sizeof(ndi_audio_frame_v3_t), "audio frame storage");

static cndi_library *load(const char *path, char *error, size_t error_length) {
    void *handle = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    if (!handle) {
        // Keep the reason for a file that exists but will not load (signature, architecture).
        const char *reason = dlerror();
        if (reason && (error[0] == '\0' || !strstr(reason, "no such file"))) snprintf(error, error_length, "%s", reason);
        return NULL;
    }
    cndi_library *library = calloc(1, sizeof *library);
    if (!library) {
        snprintf(error, error_length, "out of memory");
        dlclose(handle);
        return NULL;
    }
    const char *missing = NULL;
#define LOAD(result, name, args) \
    *(void **)&library->name = dlsym(handle, "NDIlib_" #name); \
    if (!library->name) missing = "NDIlib_" #name;
    NDI_SYMBOLS(LOAD)
#undef LOAD
    if (missing) {
        snprintf(error, error_length, "%s lacks %s", path, missing);
    } else if (!library->initialize()) {
        snprintf(error, error_length, "the NDI library cannot run on this CPU");
    } else {
        return library;
    }
    free(library);
    dlclose(handle);
    return NULL;
}

cndi_library *cndi_open_paths(const char *const *paths, size_t count, char *error, size_t error_length) {
    char scratch[512] = "";
    if (!error || error_length == 0) {
        error = scratch;
        error_length = sizeof scratch;
    }
    error[0] = '\0';
    for (size_t i = 0; i < count; i++) {
        cndi_library *library = load(paths[i], error, error_length);
        if (library) return library;
    }
    if (error[0] == '\0') snprintf(error, error_length, "libndi.dylib not found");
    return NULL;
}

cndi_library *cndi_open(char *error, size_t error_length) {
    const char *paths[4];
    size_t count = 0;
    paths[count++] = "@executable_path/../Frameworks/libndi.dylib";

    char runtime[2][1024];
    const char *variables[2] = {"NDI_RUNTIME_DIR_V6", "NDI_RUNTIME_DIR_V5"};
    for (int i = 0; i < 2; i++) {
        const char *directory = getenv(variables[i]);
        if (!directory || !directory[0]) continue;
        int length = snprintf(runtime[i], sizeof runtime[i], "%s/libndi.dylib", directory);
        if (length > 0 && (size_t)length < sizeof runtime[i]) paths[count++] = runtime[i];
    }
    paths[count++] = "/usr/local/lib/libndi.dylib";
    return cndi_open_paths(paths, count, error, error_length);
}

const char *cndi_version(const cndi_library *library) { return library->version(); }

cndi_finder *cndi_finder_create(cndi_library *library) {
    ndi_find_create_t settings = {.show_local_sources = true};
    cndi_finder *finder = malloc(sizeof *finder);
    if (!finder) return NULL;
    finder->library = library;
    finder->instance = library->find_create_v2(&settings);
    if (!finder->instance) {
        free(finder);
        return NULL;
    }
    return finder;
}

void cndi_finder_destroy(cndi_finder *finder) {
    finder->library->find_destroy(finder->instance);
    free(finder);
}

bool cndi_finder_wait(cndi_finder *finder, uint32_t timeout_ms) {
    return finder->library->find_wait_for_sources(finder->instance, timeout_ms);
}

const cndi_source *cndi_finder_sources(cndi_finder *finder, uint32_t *count) {
    return (const cndi_source *)finder->library->find_get_current_sources(finder->instance, count);
}

cndi_receiver *cndi_receiver_create(cndi_library *library, const char *source_name, const char *receiver_name) {
    ndi_recv_create_v3_t settings = {
        .source_to_connect_to = {.p_ndi_name = source_name},
        .color_format = ndi_recv_color_format_fastest,
        .bandwidth = ndi_recv_bandwidth_highest,
        .allow_video_fields = true,
        .p_ndi_recv_name = receiver_name,
    };
    cndi_receiver *receiver = malloc(sizeof *receiver);
    if (!receiver) return NULL;
    receiver->library = library;
    receiver->instance = library->recv_create_v3(&settings);
    if (!receiver->instance) {
        free(receiver);
        return NULL;
    }
    return receiver;
}

void cndi_receiver_destroy(cndi_receiver *receiver) {
    receiver->library->recv_destroy(receiver->instance);
    free(receiver);
}

cndi_frame_type cndi_receiver_capture(cndi_receiver *receiver, cndi_frame *frame, uint32_t timeout_ms) {
    ndi_video_frame_v2_t video = {0};
    ndi_audio_frame_v3_t audio = {0};
    memset(frame, 0, sizeof *frame);
    int type = receiver->library->recv_capture_v3(receiver->instance, &video, &audio, NULL, timeout_ms);
    switch (type) {
    case ndi_frame_type_none:
        frame->type = CNDI_FRAME_NONE;
        break;
    case ndi_frame_type_video:
        frame->type = CNDI_FRAME_VIDEO;
        memcpy(frame->opaque, &video, sizeof video);
        frame->video = (cndi_video){
            .width = video.xres, .height = video.yres, .fourcc = video.FourCC,
            .rate_numerator = video.frame_rate_N, .rate_denominator = video.frame_rate_D,
            .picture_aspect = video.picture_aspect_ratio, .scan = video.frame_format_type,
            .data = video.p_data, .stride = video.line_stride_in_bytes,
        };
        break;
    case ndi_frame_type_audio:
        frame->type = CNDI_FRAME_AUDIO;
        memcpy(frame->opaque, &audio, sizeof audio);
        frame->audio = (cndi_audio){
            .sample_rate = audio.sample_rate, .channels = audio.no_channels, .samples = audio.no_samples,
            .fourcc = audio.FourCC, .data = audio.p_data, .channel_stride = audio.channel_stride_in_bytes,
        };
        break;
    case ndi_frame_type_status_change:
        frame->type = CNDI_FRAME_STATUS_CHANGE;
        break;
    case ndi_frame_type_error:
        frame->type = CNDI_FRAME_ERROR;
        break;
    default:
        frame->type = CNDI_FRAME_OTHER;
        break;
    }
    return (cndi_frame_type)frame->type;
}

void cndi_receiver_free(cndi_receiver *receiver, cndi_frame *frame) {
    if (frame->type == CNDI_FRAME_VIDEO) {
        ndi_video_frame_v2_t video;
        memcpy(&video, frame->opaque, sizeof video);
        receiver->library->recv_free_video_v2(receiver->instance, &video);
    } else if (frame->type == CNDI_FRAME_AUDIO) {
        ndi_audio_frame_v3_t audio;
        memcpy(&audio, frame->opaque, sizeof audio);
        receiver->library->recv_free_audio_v3(receiver->instance, &audio);
    }
    memset(frame, 0, sizeof *frame);
}

int cndi_receiver_video_queue_depth(cndi_receiver *receiver) {
    ndi_recv_queue_t queue = {0};
    receiver->library->recv_get_queue(receiver->instance, &queue);
    return queue.video_frames;
}

int cndi_receiver_connections(cndi_receiver *receiver) {
    return receiver->library->recv_get_no_connections(receiver->instance);
}

const char *cndi_receiver_web_control(cndi_receiver *receiver) {
    return receiver->library->recv_get_web_control(receiver->instance);
}

void cndi_receiver_free_string(cndi_receiver *receiver, const char *string) {
    receiver->library->recv_free_string(receiver->instance, string);
}
