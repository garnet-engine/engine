// Garnet's Android NativeActivity host.
//
// `garnet build --target android` links this file with the NDK's
// android_native_app_glue, Boehm GC and the cross-compiled Crystal object
// into lib/arm64-v8a/libmain.so. The glue runs `android_main` on its own app
// thread; this host extracts the packaged game files, then calls Crystal's
// `main` on that thread. Crystal's `Garnet::App::Android` driver calls back
// into `garnet_android_main`, which owns the event loop: activity lifecycle,
// the EGL window surface and touch and key input. All Crystal callbacks run
// on the app thread, which is also the GL thread.
//
// The process exits when the activity is destroyed (Back, or `finish`), so a
// later launch always starts a fresh Crystal runtime.

#include <EGL/egl.h>
#include <GLES3/gl3.h>
#include <android/asset_manager.h>
#include <android/configuration.h>
#include <android/input.h>
#include <android/log.h>
#include <android/native_activity.h>
#include <android/sensor.h>
#include <errno.h>
#include <jni.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#include "android_native_app_glue.h"

#define TAG "garnet"
#define LOG(...) __android_log_print(ANDROID_LOG_INFO, TAG, __VA_ARGS__)
#define LOG_ERROR(...) __android_log_print(ANDROID_LOG_ERROR, TAG, __VA_ARGS__)

// The index of packaged game files `garnet build` writes into assets/.
#define ASSET_INDEX "garnet-assets.txt"
// Written next to the extracted files once extraction succeeds.
#define ASSET_STAMP ".garnet-assets"

// Garnet::HostEvent values.
enum { Resume = 0, Suspend, SurfaceAvailable, SurfaceLost, MemoryPressure, AudioInterrupted, AudioRestored, Close };

// Garnet::Input::TouchPhase values.
enum { TouchBegin = 0, TouchMove, TouchEnd, TouchCancel };

// Callbacks for garnet_android_main.
typedef struct {
    void (*lifecycle)(int32_t event);
    // Drawable size in pixels. The host swaps buffers after it returns.
    void (*frame)(int32_t width, int32_t height);
    // Pointer id, TouchPhase, position in pixels, tool type (AMOTION_EVENT_TOOL_TYPE_*),
    // pressure (0..1), tilt (radians) and orientation (radians).
    void (*touch)(uint64_t id, int32_t phase, float x, float y, int32_t tool_type, float pressure, float tilt, float orientation);
    // Android key code, pressed (1) or released (0), AMETA_* state, and AInputEvent source/device id.
    // Returns whether the game handled the key.
    bool (*key)(int32_t code, int32_t pressed, int32_t meta, int32_t source, int32_t device_id);
    // Analog joystick axes for gamepad *device_id*: lx, ly, rx, ry, lt, rt, hat_x, hat_y.
    void (*gamepad_axes)(int32_t device_id, float lx, float ly, float rx, float ry, float lt, float rt, float hat_x, float hat_y);
    // Gravity vector in units of g (x right, y up, z out of screen in portrait).
    void (*motion)(float gx, float gy, float gz);
} GarnetAndroidCallbacks;

extern int main(int argc, char **argv);

static struct android_app *app;
static const GarnetAndroidCallbacks *callbacks;
static char files_dir[1024];
static EGLDisplay display = EGL_NO_DISPLAY;
static EGLConfig config;
static EGLContext context = EGL_NO_CONTEXT;
static EGLSurface surface = EGL_NO_SURFACE;
static ASensorManager *sensor_manager = NULL;
static const ASensor *gravity_sensor = NULL;
static ASensorEventQueue *sensor_queue = NULL;
static bool resumed;
static bool closed;
static int32_t swap_interval = 1;

static void pump(void);

// ---- standard output and error to logcat ----

static int log_pipe[2];

static void *log_thread(void *unused) {
    (void)unused;
    char buffer[1024];
    size_t used = 0;
    for (;;) {
        ssize_t count = read(log_pipe[0], buffer + used, sizeof(buffer) - 1 - used);
        if (count <= 0) break;
        used += (size_t)count;
        buffer[used] = '\0';
        char *start = buffer;
        char *newline;
        while ((newline = strchr(start, '\n'))) {
            *newline = '\0';
            __android_log_write(ANDROID_LOG_INFO, TAG, start);
            start = newline + 1;
        }
        used = strlen(start);
        if (used == sizeof(buffer) - 1) {
            __android_log_write(ANDROID_LOG_INFO, TAG, start);
            used = 0;
        } else {
            memmove(buffer, start, used);
        }
    }
    return NULL;
}

static void redirect_output(void) {
    if (pipe(log_pipe) != 0) return;
    setvbuf(stdout, NULL, _IOLBF, 0);
    setvbuf(stderr, NULL, _IONBF, 0);
    dup2(log_pipe[1], STDOUT_FILENO);
    dup2(log_pipe[1], STDERR_FILENO);
    pthread_t thread;
    if (pthread_create(&thread, NULL, log_thread, NULL) == 0) pthread_detach(thread);
}

// ---- packaged game files ----

static bool make_parents(char *path) {
    for (char *slash = strchr(path + 1, '/'); slash; slash = strchr(slash + 1, '/')) {
        *slash = '\0';
        int failed = mkdir(path, 0700) != 0 && errno != EEXIST;
        *slash = '/';
        if (failed) return false;
    }
    return true;
}

static bool extract_asset(AAssetManager *manager, const char *name) {
    char destination[2048];
    snprintf(destination, sizeof(destination), "%s/%s", files_dir, name);
    if (!make_parents(destination)) return false;
    AAsset *asset = AAssetManager_open(manager, name, AASSET_MODE_STREAMING);
    if (!asset) return false;
    char partial[2100];
    snprintf(partial, sizeof(partial), "%s.partial", destination);
    FILE *out = fopen(partial, "wb");
    bool ok = out != NULL;
    char chunk[65536];
    int count;
    while (ok && (count = AAsset_read(asset, chunk, sizeof(chunk))) > 0) {
        ok = fwrite(chunk, 1, (size_t)count, out) == (size_t)count;
    }
    if (out) ok = fclose(out) == 0 && ok;
    AAsset_close(asset);
    return ok && rename(partial, destination) == 0;
}

static char *read_asset(AAssetManager *manager, const char *name, size_t *size) {
    AAsset *asset = AAssetManager_open(manager, name, AASSET_MODE_BUFFER);
    if (!asset) return NULL;
    off_t length = AAsset_getLength(asset);
    char *data = malloc((size_t)length + 1);
    if (data) {
        memcpy(data, AAsset_getBuffer(asset), (size_t)length);
        data[length] = '\0';
        *size = (size_t)length;
    }
    AAsset_close(asset);
    return data;
}

static bool stamp_matches(const char *index, size_t size) {
    char path[1100];
    snprintf(path, sizeof(path), "%s/" ASSET_STAMP, files_dir);
    FILE *file = fopen(path, "rb");
    if (!file) return false;
    char *stamp = malloc(size + 1);
    size_t read = stamp ? fread(stamp, 1, size + 1, file) : 0;
    fclose(file);
    bool same = stamp && read == size && memcmp(stamp, index, size) == 0;
    free(stamp);
    return same;
}

// Copies every file the index lists from the APK's assets/ into internal
// storage, unless the stamp shows this exact index was extracted already.
// The index starts with a build id line, so each new build re-extracts.
static void extract_assets(AAssetManager *manager) {
    size_t size = 0;
    char *index = read_asset(manager, ASSET_INDEX, &size);
    if (!index) {
        LOG("no %s in the APK; nothing to extract", ASSET_INDEX);
        return;
    }
    if (stamp_matches(index, size)) {
        free(index);
        return;
    }
    char *copy = strdup(index);
    int extracted = 0;
    bool ok = copy != NULL;
    char *saved = NULL;
    for (char *line = copy ? strtok_r(copy, "\n", &saved) : NULL; line; line = strtok_r(NULL, "\n", &saved)) {
        if (line[0] == '#' || line[0] == '\0') continue;
        pump();
        if (extract_asset(manager, line)) {
            extracted++;
        } else {
            LOG_ERROR("could not extract %s", line);
            ok = false;
        }
    }
    free(copy);
    if (ok) {
        char path[1100];
        snprintf(path, sizeof(path), "%s/" ASSET_STAMP, files_dir);
        FILE *file = fopen(path, "wb");
        if (file) {
            fwrite(index, 1, size, file);
            fclose(file);
        }
    }
    LOG("extracted %d game files to %s", extracted, files_dir);
    free(index);
}

// ---- EGL ----

static bool ensure_context(void) {
    if (context != EGL_NO_CONTEXT) return true;
    display = eglGetDisplay(EGL_DEFAULT_DISPLAY);
    if (display == EGL_NO_DISPLAY || !eglInitialize(display, NULL, NULL)) {
        LOG_ERROR("eglInitialize failed (0x%x)", eglGetError());
        return false;
    }
    const EGLint attributes[] = {EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT, EGL_SURFACE_TYPE, EGL_WINDOW_BIT,
                                 EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8,
                                 EGL_DEPTH_SIZE, 24, EGL_STENCIL_SIZE, 8, EGL_NONE};
    EGLint count = 0;
    if (!eglChooseConfig(display, attributes, &config, 1, &count) || count == 0) {
        LOG_ERROR("no EGL config for GLES 3 with an RGBA8 window");
        return false;
    }
    const EGLint context_attributes[] = {EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE};
    context = eglCreateContext(display, config, EGL_NO_CONTEXT, context_attributes);
    if (context == EGL_NO_CONTEXT) {
        LOG_ERROR("eglCreateContext failed (0x%x)", eglGetError());
        return false;
    }
    return true;
}

static void create_surface(void) {
    if (!app->window || !ensure_context()) return;
    surface = eglCreateWindowSurface(display, config, app->window, NULL);
    if (surface == EGL_NO_SURFACE) {
        LOG_ERROR("eglCreateWindowSurface failed (0x%x)", eglGetError());
        return;
    }
    if (!eglMakeCurrent(display, surface, surface, context)) {
        LOG_ERROR("eglMakeCurrent failed (0x%x)", eglGetError());
        return;
    }
    eglSwapInterval(display, swap_interval);
    LOG("GL %s, %s", glGetString(GL_VERSION), glGetString(GL_RENDERER));
    callbacks->lifecycle(SurfaceAvailable);
}

static void destroy_surface(void) {
    if (surface == EGL_NO_SURFACE) return;
    if (callbacks) callbacks->lifecycle(SurfaceLost);
    // The context stays current without a surface (GLES 3 requires
    // EGL_KHR_surfaceless_context), so GPU resources survive a pause.
    eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, context);
    eglDestroySurface(display, surface);
    surface = EGL_NO_SURFACE;
}

static void destroy_context(void) {
    if (display == EGL_NO_DISPLAY) return;
    eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    if (surface != EGL_NO_SURFACE) eglDestroySurface(display, surface);
    if (context != EGL_NO_CONTEXT) eglDestroyContext(display, context);
    eglTerminate(display);
    surface = EGL_NO_SURFACE;
    context = EGL_NO_CONTEXT;
    display = EGL_NO_DISPLAY;
}

// ---- events ----

// Commands that arrive before Crystal reaches `garnet_android_main` only
// update `resumed`; that function then replays the current state.
static void handle_command(struct android_app *application, int32_t command) {
    (void)application;
    switch (command) {
    case APP_CMD_INIT_WINDOW:
        if (callbacks) create_surface();
        break;
    case APP_CMD_TERM_WINDOW: destroy_surface(); break;
    case APP_CMD_RESUME:
        resumed = true;
        enable_sensors(true);
        if (callbacks) callbacks->lifecycle(Resume);
        break;
    case APP_CMD_PAUSE:
        resumed = false;
        enable_sensors(false);
        if (callbacks) callbacks->lifecycle(Suspend);
        break;
    case APP_CMD_LOW_MEMORY:
        if (callbacks) callbacks->lifecycle(MemoryPressure);
        break;
    default: break;
    }
}

// Handles every pending command and input event without waiting. The
// activity's UI thread blocks on each lifecycle command until the app
// thread handles it, so long work on the app thread pumps between steps.
static void pump(void) {
    struct android_poll_source *source = NULL;
    int events;
    while (ALooper_pollOnce(0, NULL, &events, (void **)&source) >= 0) {
        if (source) source->process(app, source);
        source = NULL;
    }
}

static void setup_sensors(void) {
    if (sensor_queue || !app || !app->looper) return;
    sensor_manager = ASensorManager_getInstanceForPackage(NULL);
    if (!sensor_manager) return;
    gravity_sensor = ASensorManager_getDefaultSensor(sensor_manager, ASENSOR_TYPE_GRAVITY);
    if (!gravity_sensor) gravity_sensor = ASensorManager_getDefaultSensor(sensor_manager, ASENSOR_TYPE_ACCELEROMETER);
    if (!gravity_sensor) return;
    sensor_queue = ASensorManager_createEventQueue(sensor_manager, app->looper, LOOPER_ID_USER, NULL, NULL);
}

static void enable_sensors(bool on) {
    if (!sensor_queue || !gravity_sensor) return;
    if (on) {
        ASensorEventQueue_enableSensor(sensor_queue, gravity_sensor);
        ASensorEventQueue_setEventRate(sensor_queue, gravity_sensor, 16667);
    } else {
        ASensorEventQueue_disableSensor(sensor_queue, gravity_sensor);
    }
}

static void poll_sensors(void) {
    if (!sensor_queue || !callbacks || !callbacks->motion) return;
    ASensorEvent event;
    const float inv_g = 1.0f / ASENSOR_STANDARD_GRAVITY;
    while (ASensorEventQueue_getEvents(sensor_queue, &event, 1) > 0) {
        // Android reports gravity pointing up (+9.8 on Y when upright); negate so
        // gravity points down like CoreMotion (Input::Tilt convention).
        callbacks->motion(-event.acceleration.x * inv_g, -event.acceleration.y * inv_g, -event.acceleration.z * inv_g);
    }
}

static void destroy_sensors(void) {
    if (sensor_queue && sensor_manager) {
        enable_sensors(false);
        ASensorManager_destroyEventQueue(sensor_manager, sensor_queue);
        sensor_queue = NULL;
    }
}

static void touch_pointer(const AInputEvent *event, size_t index, int32_t phase) {
    int32_t tool = AMotionEvent_getToolType(event, index);
    float pressure = AMotionEvent_getPressure(event, index);
    float tilt = AMotionEvent_getAxisValue(event, AMOTION_EVENT_AXIS_TILT, index);
    float orientation = AMotionEvent_getOrientation(event, index);
    callbacks->touch((uint64_t)AMotionEvent_getPointerId(event, index), phase, AMotionEvent_getX(event, index),
                     AMotionEvent_getY(event, index), tool, pressure, tilt, orientation);
}

static int32_t handle_joystick_motion(const AInputEvent *event) {
    if (!callbacks->gamepad_axes) return 0;
    int32_t device_id = AInputEvent_getDeviceId(event);
    float lx = AMotionEvent_getAxisValue(event, AMOTION_EVENT_AXIS_X, 0);
    float ly = AMotionEvent_getAxisValue(event, AMOTION_EVENT_AXIS_Y, 0);
    float rx = AMotionEvent_getAxisValue(event, AMOTION_EVENT_AXIS_Z, 0);
    float ry = AMotionEvent_getAxisValue(event, AMOTION_EVENT_AXIS_RZ, 0);
    float lt = AMotionEvent_getAxisValue(event, AMOTION_EVENT_AXIS_LTRIGGER, 0);
    float brake = AMotionEvent_getAxisValue(event, AMOTION_EVENT_AXIS_BRAKE, 0);
    if (brake > lt) lt = brake;
    float rt = AMotionEvent_getAxisValue(event, AMOTION_EVENT_AXIS_RTRIGGER, 0);
    float gas = AMotionEvent_getAxisValue(event, AMOTION_EVENT_AXIS_GAS, 0);
    if (gas > rt) rt = gas;
    float hat_x = AMotionEvent_getAxisValue(event, AMOTION_EVENT_AXIS_HAT_X, 0);
    float hat_y = AMotionEvent_getAxisValue(event, AMOTION_EVENT_AXIS_HAT_Y, 0);
    callbacks->gamepad_axes(device_id, lx, ly, rx, ry, lt, rt, hat_x, hat_y);
    return 1;
}

static int32_t handle_motion(const AInputEvent *event) {
    int32_t action = AMotionEvent_getAction(event);
    int32_t masked = action & AMOTION_EVENT_ACTION_MASK;
    size_t index = (size_t)((action & AMOTION_EVENT_ACTION_POINTER_INDEX_MASK) >> AMOTION_EVENT_ACTION_POINTER_INDEX_SHIFT);
    size_t count = AMotionEvent_getPointerCount(event);
    switch (masked) {
    case AMOTION_EVENT_ACTION_DOWN:
    case AMOTION_EVENT_ACTION_POINTER_DOWN: touch_pointer(event, index, TouchBegin); break;
    case AMOTION_EVENT_ACTION_UP:
    case AMOTION_EVENT_ACTION_POINTER_UP: touch_pointer(event, index, TouchEnd); break;
    case AMOTION_EVENT_ACTION_MOVE:
        for (size_t pointer = 0; pointer < count; pointer++) touch_pointer(event, pointer, TouchMove);
        break;
    case AMOTION_EVENT_ACTION_CANCEL:
        for (size_t pointer = 0; pointer < count; pointer++) touch_pointer(event, pointer, TouchCancel);
        break;
    default: return 0;
    }
    return 1;
}

static int32_t handle_input(struct android_app *application, AInputEvent *event) {
    (void)application;
    if (!callbacks) return 0;
    int32_t source = AInputEvent_getSource(event);
    switch (AInputEvent_getType(event)) {
    case AINPUT_EVENT_TYPE_MOTION:
        if (source & AINPUT_SOURCE_CLASS_JOYSTICK) return handle_joystick_motion(event);
        if (source & AINPUT_SOURCE_CLASS_POINTER) return handle_motion(event);
        return 0;
    case AINPUT_EVENT_TYPE_KEY: {
        int32_t action = AKeyEvent_getAction(event);
        if (action != AKEY_EVENT_ACTION_DOWN && action != AKEY_EVENT_ACTION_UP) return 0;
        // Back keeps its system meaning (finish the activity) unless the game handles it.
        return callbacks->key(AKeyEvent_getKeyCode(event), action == AKEY_EVENT_ACTION_DOWN,
                              AKeyEvent_getMetaState(event), source, AInputEvent_getDeviceId(event)) ? 1 : 0;
    }
    default: return 0;
    }
}

// ---- entry points ----

// Runs the activity's event loop until it is destroyed or the game calls
// `garnet_android_finish`, calling *table* on this (the app) thread.
int32_t garnet_android_main(const GarnetAndroidCallbacks *table) {
    pump();
    callbacks = table;
    setup_sensors();
    if (resumed) {
        enable_sensors(true);
        callbacks->lifecycle(Resume);
    }
    if (app->window) create_surface();
    while (!app->destroyRequested && !closed) {
        bool active = resumed && surface != EGL_NO_SURFACE;
        struct android_poll_source *source = NULL;
        int events;
        int ident = ALooper_pollOnce(active ? 0 : -1, NULL, &events, (void **)&source);
        while (ident >= 0 || ident == ALOOPER_POLL_CALLBACK) {
            if (source) source->process(app, source);
            if (ident == LOOPER_ID_USER) poll_sensors();
            if (app->destroyRequested) break;
            source = NULL;
            ident = ALooper_pollOnce(0, NULL, &events, (void **)&source);
        }
        if (app->destroyRequested || closed) break;
        if (resumed && surface != EGL_NO_SURFACE) {
            poll_sensors();
            EGLint width = 0, height = 0;
            eglQuerySurface(display, surface, EGL_WIDTH, &width);
            eglQuerySurface(display, surface, EGL_HEIGHT, &height);
            callbacks->frame(width, height);
            if (surface != EGL_NO_SURFACE && !eglSwapBuffers(display, surface)) {
                EGLint error = eglGetError();
                LOG_ERROR("eglSwapBuffers failed (0x%x)", error);
                if (error == EGL_CONTEXT_LOST) closed = true;
            }
        }
    }
    destroy_sensors();
    callbacks->lifecycle(Close);
    destroy_context();
    return 0;
}

// Ends the event loop after the current frame and finishes the activity.
void garnet_android_finish(void) {
    closed = true;
    ANativeActivity_finish(app->activity);
}

// The directory the packaged game files were extracted to.
const char *garnet_android_files_dir(void) { return files_dir; }

// Display density relative to 160 dpi (1.0 on mdpi, 2.625 on a Pixel 7).
float garnet_android_display_scale(void) {
    int32_t density = AConfiguration_getDensity(app->config);
    if (density <= 0 || density == ACONFIGURATION_DENSITY_ANY || density == ACONFIGURATION_DENSITY_NONE) return 1.0f;
    return (float)density / (float)ACONFIGURATION_DENSITY_MEDIUM;
}

// Sets the swap interval: 1 waits for vertical blank, 0 does not.
void garnet_android_swap_interval(int32_t interval) {
    swap_interval = interval;
    if (display != EGL_NO_DISPLAY && surface != EGL_NO_SURFACE) eglSwapInterval(display, interval);
}

// The Android API level of the device.
int32_t garnet_android_sdk_version(void) { return app->activity->sdkVersion; }

// garnet_android_request_permission results.
enum { PermissionGranted = 1, PermissionRequested = 0, PermissionUndeclared = -1, PermissionFailed = -2 };

// Clears a pending Java exception. Returns whether there was one.
static bool jni_failed(JNIEnv *env) {
    if (!(*env)->ExceptionCheck(env)) return false;
    (*env)->ExceptionClear(env);
    return true;
}

// Whether the app's manifest declares *permission* (`<uses-permission>`):
// PackageManager.getPackageInfo(name, GET_PERMISSIONS).requestedPermissions.
static int32_t declares_permission(JNIEnv *env, jobject activity, jstring wanted) {
    jclass context = (*env)->GetObjectClass(env, activity);
    jmethodID get_manager = (*env)->GetMethodID(env, context, "getPackageManager", "()Landroid/content/pm/PackageManager;");
    jmethodID get_name = (*env)->GetMethodID(env, context, "getPackageName", "()Ljava/lang/String;");
    if (jni_failed(env) || !get_manager || !get_name) return PermissionFailed;
    jobject manager = (*env)->CallObjectMethod(env, activity, get_manager);
    jobject name = (*env)->CallObjectMethod(env, activity, get_name);
    if (jni_failed(env) || !manager || !name) return PermissionFailed;
    jclass manager_class = (*env)->GetObjectClass(env, manager);
    jmethodID get_info = (*env)->GetMethodID(env, manager_class, "getPackageInfo",
                                             "(Ljava/lang/String;I)Landroid/content/pm/PackageInfo;");
    if (jni_failed(env) || !get_info) return PermissionFailed;
    // PackageManager.GET_PERMISSIONS
    jobject info = (*env)->CallObjectMethod(env, manager, get_info, name, (jint)4096);
    if (jni_failed(env) || !info) return PermissionFailed;
    jclass info_class = (*env)->GetObjectClass(env, info);
    jfieldID field = (*env)->GetFieldID(env, info_class, "requestedPermissions", "[Ljava/lang/String;");
    if (jni_failed(env) || !field) return PermissionFailed;
    jobjectArray requested = (jobjectArray)(*env)->GetObjectField(env, info, field);
    if (!requested) return PermissionUndeclared;
    jclass string_class = (*env)->FindClass(env, "java/lang/String");
    jmethodID equals = (*env)->GetMethodID(env, string_class, "equals", "(Ljava/lang/Object;)Z");
    if (jni_failed(env) || !equals) return PermissionFailed;
    jsize count = (*env)->GetArrayLength(env, requested);
    for (jsize index = 0; index < count; index++) {
        jobject entry = (*env)->GetObjectArrayElement(env, requested, index);
        bool same = entry && (*env)->CallBooleanMethod(env, wanted, equals, entry);
        if (entry) (*env)->DeleteLocalRef(env, entry);
        if (jni_failed(env)) return PermissionFailed;
        if (same) return PermissionGranted;
    }
    return PermissionUndeclared;
}

// Asks for the runtime (dangerous) permission *permission*, such as
// "android.permission.RECORD_AUDIO", when the manifest declares it and it
// isn't granted yet; the system then shows its prompt over the activity.
// Returns 1 when granted (always below API 23, where install grants it), 0
// when it was requested, -1 when the manifest doesn't declare it and -2
// when a JNI call failed. Runs on the app thread.
int32_t garnet_android_request_permission(const char *permission) {
    JavaVM *vm = app->activity->vm;
    JNIEnv *env = NULL;
    bool attached = false;
    if ((*vm)->GetEnv(vm, (void **)&env, JNI_VERSION_1_6) != JNI_OK) {
        if ((*vm)->AttachCurrentThread(vm, &env, NULL) != JNI_OK) return PermissionFailed;
        attached = true;
    }
    int32_t result = PermissionFailed;
    (*env)->PushLocalFrame(env, 32);
    jobject activity = app->activity->clazz;
    jstring wanted = (*env)->NewStringUTF(env, permission);
    if (wanted && !jni_failed(env)) {
        result = declares_permission(env, activity, wanted);
        if (result == PermissionGranted && app->activity->sdkVersion >= 23) {
            jclass context = (*env)->GetObjectClass(env, activity);
            jmethodID check = (*env)->GetMethodID(env, context, "checkSelfPermission", "(Ljava/lang/String;)I");
            jmethodID request = (*env)->GetMethodID(env, context, "requestPermissions", "([Ljava/lang/String;I)V");
            if (jni_failed(env) || !check || !request) {
                result = PermissionFailed;
            } else if ((*env)->CallIntMethod(env, activity, check, wanted) != 0 /* PERMISSION_GRANTED */) {
                if (jni_failed(env)) {
                    result = PermissionFailed;
                } else {
                    jobjectArray names = (*env)->NewObjectArray(env, 1, (*env)->FindClass(env, "java/lang/String"), wanted);
                    (*env)->CallVoidMethod(env, activity, request, names, (jint)1);
                    result = jni_failed(env) ? PermissionFailed : PermissionRequested;
                }
            }
        }
    }
    (*env)->PopLocalFrame(env, NULL);
    if (attached) (*vm)->DetachCurrentThread(vm);
    return result;
}

void android_main(struct android_app *application) {
    app = application;
    app->onAppCmd = handle_command;
    app->onInputEvent = handle_input;
    redirect_output();
    const char *internal = app->activity->internalDataPath;
    snprintf(files_dir, sizeof(files_dir), "%s/game", internal ? internal : "/data/local/tmp");
    char probe[1100];
    snprintf(probe, sizeof(probe), "%s/", files_dir);
    make_parents(probe);
    extract_assets(app->activity->assetManager);
    pump();
    // The project's "permissions": {"microphone": …} makes `garnet build`
    // declare RECORD_AUDIO; a declared dangerous permission must also be
    // requested at runtime (API 23+) before capture can open the microphone.
    int32_t microphone = garnet_android_request_permission("android.permission.RECORD_AUDIO");
    if (microphone == PermissionRequested) LOG("requested RECORD_AUDIO");
    if (microphone == PermissionFailed) LOG_ERROR("could not request RECORD_AUDIO");
    setenv("GARNET_PROJECT", files_dir, 1);
    setenv("HOME", internal ? internal : files_dir, 1);
    if (chdir(files_dir) != 0) LOG_ERROR("chdir %s failed", files_dir);
    char program[] = "garnet";
    char *argv[] = {program, NULL};
    int status = main(1, argv);
    LOG("game exited with status %d", status);
    fflush(stdout);
    fflush(stderr);
    // Crystal's runtime runs once per process: end it with the activity.
    ANativeActivity_finish(app->activity);
    _exit(status);
}
