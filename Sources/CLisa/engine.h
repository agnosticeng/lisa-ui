// The functions the app calls, found at run time in the engines' libraries. Their types come from lisa.h and lisa-image.h.
// On iOS, which loads no downloaded library, both are linked into the app (LisaText.xcframework, LisaImage.xcframework).
#pragma once
#include <TargetConditionals.h>
#include <dlfcn.h>
#include <string.h>
#include "lisa.h"
#include "lisa-image.h"

#define LISA_API(X) X(load) X(error) X(info) X(ctx) X(session) X(free) X(len) X(sample) X(tokenize) X(piece) X(eog) \
    X(append) X(decode) X(reply) X(image) X(image_free) \
    X(calls_for)

#define X(name) __typeof__(lisa_##name) *name;
typedef struct {
    LISA_API(X)
    __typeof__(lisa_unload) *unload; // NULL before lisa-text v0.0.11, which keeps its model until the app quits
} lisa_api;
#undef X

typedef struct {
    __typeof__(lisa_draw_load) *load;
    __typeof__(lisa_draw) *draw;
    __typeof__(lisa_draw_png) *png;
    __typeof__(lisa_draw_error) *error;
    __typeof__(lisa_draw_edit) *edit; // these two: NULL in v0.0.5, which draws from text only
    __typeof__(lisa_draw_fit) *fit;
    __typeof__(lisa_draw_unload) *unload; // NULL before lisa-image v0.0.10, which keeps its model until the app quits
} lisa_draw_api;

#define LISA_FIND(field, symbol) if (!(api->field = (__typeof__(api->field))dlsym(library, symbol))) return dlerror();

// The value a call gives a parameter, or NULL.
static inline const char *lisa_argument(const lisa_call *call, const char *name) {
    for (int i = 0; i < call->n; i++) if (!strcmp(call->key[i], name)) return call->val[i];
    return NULL;
}

// Fills api from the library at path, which stays loaded. Returns NULL, or what went wrong.
static inline const char *lisa_open(const char *path, lisa_api *api) {
#if TARGET_OS_IPHONE
    (void)path;
#define X(name) api->name = lisa_##name;
    LISA_API(X)
#undef X
    api->unload = lisa_unload;
    return NULL;
#endif
    void *library = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    if (!library) return dlerror();
#define X(name) LISA_FIND(name, "lisa_" #name)
    LISA_API(X)
#undef X
    api->unload = (__typeof__(api->unload))dlsym(library, "lisa_unload");
    return NULL;
}

// The same for the library that draws.
static inline const char *lisa_draw_open(const char *path, lisa_draw_api *api) {
#if TARGET_OS_IPHONE
    (void)path;
    api->load = lisa_draw_load; api->draw = lisa_draw; api->png = lisa_draw_png; api->error = lisa_draw_error;
    api->edit = lisa_draw_edit; api->fit = lisa_draw_fit; api->unload = lisa_draw_unload;
    return NULL;
#endif
    void *library = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    if (!library) return dlerror();
    LISA_FIND(load, "lisa_draw_load")
    LISA_FIND(draw, "lisa_draw")
    LISA_FIND(png, "lisa_draw_png")
    LISA_FIND(error, "lisa_draw_error")
    api->edit = (__typeof__(api->edit))dlsym(library, "lisa_draw_edit");
    api->fit = (__typeof__(api->fit))dlsym(library, "lisa_draw_fit");
    api->unload = (__typeof__(api->unload))dlsym(library, "lisa_draw_unload");
    return NULL;
}
