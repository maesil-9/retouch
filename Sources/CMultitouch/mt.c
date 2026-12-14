#include "CMultitouch.h"
#include <dlfcn.h>
#include <stdatomic.h>
#include <stdio.h>
#include <string.h>

_Static_assert(sizeof(cmt_touch) == 96, "MTTouch layout must be 96 bytes");

typedef int (*mt_contact_cb)(cmt_device, cmt_touch *, int, double, int);

static CFMutableArrayRef (*p_create_list)(void);
static void (*p_register)(cmt_device, mt_contact_cb);
static void (*p_unregister)(cmt_device, mt_contact_cb);
static int (*p_start)(cmt_device, int);
static int (*p_stop)(cmt_device);
static bool (*p_is_running)(cmt_device);
static int (*p_family)(cmt_device, int *);
static int (*p_device_id)(cmt_device, uint64_t *);
static bool (*p_builtin)(cmt_device);
static int (*p_surface)(cmt_device, int *, int *);
static int (*p_sensor)(cmt_device, int *, int *);
static io_service_t (*p_service)(cmt_device);

static _Atomic(cmt_frame_handler) g_handler;
static char g_error[512];
static char g_missing[512];
static int g_loaded = 0;
static int32_t g_result = -1;

static int shim(cmt_device device, cmt_touch *touches, int count, double timestamp, int frame) {
    cmt_frame_handler h = atomic_load(&g_handler);
    if (h) h(device, touches, count, timestamp, frame);
    return 0;
}

static void note_missing(char *buf, const char *name) {
    size_t used = strlen(buf);
    snprintf(buf + used, 512 - used, "%s%s", used ? "," : "", name);
}

#define REQUIRED(var, name) do { *(void **)(&var) = dlsym(h, name); if (!var) note_missing(g_error, name); } while (0)
#define OPTIONAL(var, name) do { *(void **)(&var) = dlsym(h, name); if (!var) note_missing(g_missing, name); } while (0)

int32_t cmt_load(void) {
    if (g_loaded) return g_result;
    g_loaded = 1;
    void *h = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW);
    if (!h) {
        snprintf(g_error, sizeof g_error, "dlopen: %s", dlerror());
        return g_result = 1;
    }
    REQUIRED(p_create_list, "MTDeviceCreateList");
    REQUIRED(p_register, "MTRegisterContactFrameCallback");
    REQUIRED(p_start, "MTDeviceStart");
    REQUIRED(p_stop, "MTDeviceStop");
    OPTIONAL(p_unregister, "MTUnregisterContactFrameCallback");
    OPTIONAL(p_is_running, "MTDeviceIsRunning");
    OPTIONAL(p_family, "MTDeviceGetFamilyID");
    OPTIONAL(p_device_id, "MTDeviceGetDeviceID");
    OPTIONAL(p_builtin, "MTDeviceIsBuiltIn");
    OPTIONAL(p_surface, "MTDeviceGetSensorSurfaceDimensions");
    OPTIONAL(p_sensor, "MTDeviceGetSensorDimensions");
    OPTIONAL(p_service, "MTDeviceGetService");
    if (g_error[0]) {
        char tmp[512];
        snprintf(tmp, sizeof tmp, "missing required: %s", g_error);
        memcpy(g_error, tmp, sizeof g_error);
        return g_result = 2;
    }
    return g_result = 0;
}

const char *cmt_load_error(void) { return g_error; }
const char *cmt_missing_optional(void) { return g_missing; }
size_t cmt_touch_size(void) { return sizeof(cmt_touch); }

CFArrayRef cmt_copy_device_list(void) {
    if (cmt_load() != 0) return NULL;
    return p_create_list();
}

void cmt_set_handler(cmt_frame_handler handler) { atomic_store(&g_handler, handler); }

int32_t cmt_start(cmt_device device) {
    if (cmt_load() != 0 || !device) return -1;
    p_register(device, shim);
    return p_start(device, 0);
}

int32_t cmt_stop(cmt_device device) {
    if (cmt_load() != 0 || !device) return -1;
    int r = p_stop(device);
    if (p_unregister) p_unregister(device, shim);
    return r;
}

bool cmt_is_running(cmt_device device) { return p_is_running && device ? p_is_running(device) : false; }

int32_t cmt_family_id(cmt_device device) {
    int v = -1;
    if (p_family && device) p_family(device, &v);
    return v;
}

uint64_t cmt_device_id(cmt_device device) {
    uint64_t v = 0;
    if (p_device_id && device) p_device_id(device, &v);
    return v;
}

bool cmt_is_builtin(cmt_device device) { return p_builtin && device ? p_builtin(device) : false; }

void cmt_surface(cmt_device device, int32_t *width, int32_t *height) {
    int w = 0, hh = 0;
    if (p_surface && device) p_surface(device, &w, &hh);
    *width = w; *height = hh;
}

void cmt_sensor_dims(cmt_device device, int32_t *rows, int32_t *cols) {
    int r = 0, c = 0;
    if (p_sensor && device) p_sensor(device, &r, &c);
    *rows = r; *cols = c;
}

io_service_t cmt_service(cmt_device device) { return p_service && device ? p_service(device) : 0; }
