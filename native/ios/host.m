#include <mach/mach.h>
#import <AVFAudio/AVFAudio.h>
#import <CoreHaptics/CoreHaptics.h>
#import <CoreMotion/CoreMotion.h>
#include <dlfcn.h>
#import <GameController/GameController.h>
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#import <UIKit/UIKit.h>
#include <stdbool.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/sysctl.h>

// Caps Boehm's parallel marker threads below the core count so the render
// and audio threads keep a core during a collection (docs/gc.md). bdwgc reads
// GC_MARKERS once, in GC_init, which Crystal's main runs before any Crystal
// code, so this must happen in a constructor. An explicit GC_MARKERS wins.
__attribute__((constructor)) static void garnet_ios_cap_gc_markers(void) {
    if (getenv("GC_MARKERS") != NULL) return;
    int cores = 0;
    size_t size = sizeof(cores);
    if (sysctlbyname("hw.physicalcpu", &cores, &size, NULL, 0) != 0 || cores <= 0) cores = 2;
    // Leave the render and audio threads a core each; at least one marker
    // (4 on a 6-core iPhone).
    int markers = cores - 2;
    if (markers < 1) markers = 1;
    char value[8];
    snprintf(value, sizeof(value), "%d", markers);
    setenv("GC_MARKERS", value, 0);
}

// Values match Garnet::HostEvent and Garnet::IOS::TouchPhase.
enum { Resume, Suspend, SurfaceAvailable, SurfaceLost, MemoryPressure, AudioInterrupted, AudioRestored, Close };
enum { TouchBegin, TouchMove, TouchEnd, TouchCancel };
static void (*lifecycle)(int32_t);
static void (*frame)(int32_t, int32_t, void *, void *);
static void (*touch)(uint64_t, int32_t, float, float);
static void (*controller)(int32_t, bool, uint32_t, float, float);
// Full standard-gamepad callback: buttons use Garnet::Input::GamepadButton bits
// and axes follow Garnet::Input::GamepadSample (stick Y down, triggers -1..1).
static void (*gamepad)(int32_t, bool, uint16_t, const float *);
static void (*motion)(float, float, float);
// Apple Pencil samples: touch id, phase, position, force (0 to 1), altitude
// and azimuth in radians. Without it Pencil touches go to the touch callback.
static void (*pen)(uint64_t, int32_t, float, float, float, float, float);
static __weak UIView *currentSurface;
static atomic_bool audioActivationPending;
static bool motionRequested;

// Callbacks for garnet_ios_main. Any entry may be NULL except lifecycle and frame.
typedef struct {
    void (*lifecycle)(int32_t);
    void (*frame)(int32_t, int32_t, void *, void *);
    void (*touch)(uint64_t, int32_t, float, float);
    void (*gamepad)(int32_t, bool, uint16_t, const float *);
    void (*motion)(float, float, float);
    void (*pen)(uint64_t, int32_t, float, float, float, float, float);
} GarnetIOSCallbacks;

// Requests gravity samples through the motion callback while the app is active.
// CoreMotion loads on demand so apps that never ask need not link it.
void garnet_ios_enable_motion(bool enabled) { motionRequested = enabled; }

// Matches Garnet::IOS::Native::MotionSample. Sampled once per frame before the frame callback.
typedef struct {
    float gravity[3];
    float user_acceleration[3];
    float rotation_rate[3];
    float attitude[4]; // quaternion x, y, z, w
    float roll, pitch, yaw;
    int32_t orientation; // UIInterfaceOrientation
    double timestamp;
} GarnetMotion;
static CMMotionManager *motionManager;
static GarnetMotion motionSample;
static bool motionValid;
static int32_t interfaceOrientation;

UIView *garnet_ios_surface(void) { return currentSurface; }
float garnet_ios_display_scale(void) { return (float)MAX(currentSurface.layer.contentsScale, 1); }
void garnet_ios_request_audio_activation(void) {
    if (atomic_exchange(&audioActivationPending, true)) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL active = [AVAudioSession.sharedInstance setActive:YES error:NULL];
        dispatch_async(dispatch_get_main_queue(), ^{
            atomic_store(&audioActivationPending, false);
            if (active && UIApplication.sharedApplication.applicationState == UIApplicationStateActive) lifecycle(AudioRestored);
        });
    });
}

bool garnet_ios_motion_start(double interval) {
    if (!motionManager) motionManager = [CMMotionManager new];
    if (!motionManager.deviceMotionAvailable) return false;
    motionManager.deviceMotionUpdateInterval = interval > 0 ? interval : 1.0 / 60.0;
    if (!motionManager.deviceMotionActive) [motionManager startDeviceMotionUpdates];
    return true;
}

void garnet_ios_motion_stop(void) {
    [motionManager stopDeviceMotionUpdates];
    motionValid = false;
}

bool garnet_ios_motion(GarnetMotion *out) {
    if (!motionValid) return false;
    *out = motionSample;
    return true;
}

int32_t garnet_ios_interface_orientation(void) { return interfaceOrientation; }

// The app's physical memory footprint in bytes: the figure iOS compares with
// its per-app limit before terminating an app for memory.
uint64_t garnet_ios_memory_footprint(void) {
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) != KERN_SUCCESS) return 0;
    return info.phys_footprint;
}

// Games steered by tilt or a controller get no touches, so the system would
// otherwise dim and lock the screen mid-play. Call from the main thread.
void garnet_ios_keep_awake(bool awake) {
    UIApplication.sharedApplication.idleTimerDisabled = awake;
}

void garnet_ios_safe_area(float *insets) {
    UIEdgeInsets edges = currentSurface ? currentSurface.safeAreaInsets : UIEdgeInsetsZero;
    insets[0] = (float)edges.top;
    insets[1] = (float)edges.left;
    insets[2] = (float)edges.bottom;
    insets[3] = (float)edges.right;
}

static void sampleMotion(UIWindowScene *scene) {
    interfaceOrientation = (int32_t)scene.interfaceOrientation;
    CMDeviceMotion *motion = motionManager.deviceMotionActive ? motionManager.deviceMotion : nil;
    if (!motion) {
        motionValid = false;
        return;
    }
    CMAcceleration g = motion.gravity, a = motion.userAcceleration;
    CMRotationRate r = motion.rotationRate;
    CMQuaternion q = motion.attitude.quaternion;
    motionSample = (GarnetMotion){
        {(float)g.x, (float)g.y, (float)g.z}, {(float)a.x, (float)a.y, (float)a.z}, {(float)r.x, (float)r.y, (float)r.z},
        {(float)q.x, (float)q.y, (float)q.z, (float)q.w},
        (float)motion.attitude.roll, (float)motion.attitude.pitch, (float)motion.attitude.yaw,
        interfaceOrientation, motion.timestamp};
    motionValid = true;
}

// Full-screen games: hide the status bar and home indicator, and let edge
// swipes reach the game before the system takes them.
@interface GarnetViewController : UIViewController
@end

@implementation GarnetViewController
- (BOOL)prefersStatusBarHidden { return YES; }
- (BOOL)prefersHomeIndicatorAutoHidden { return YES; }
- (UIRectEdge)preferredScreenEdgesDeferringSystemGestures { return UIRectEdgeAll; }
@end

@interface GarnetSurface : UIView
@end

@implementation GarnetSurface
+ (Class)layerClass { return CAMetalLayer.class; }

- (void)layoutSubviews {
    [super layoutSubviews];
    CAMetalLayer *layer = (CAMetalLayer *)self.layer;
    CGFloat scale = MAX(self.traitCollection.displayScale, 1);
    layer.contentsScale = scale;
    layer.drawableSize = CGSizeMake(round(self.bounds.size.width * scale), round(self.bounds.size.height * scale));
}

- (void)forwardTouches:(NSSet<UITouch *> *)touches event:(UIEvent *)event phase:(int32_t)phase {
    for (UITouch *item in touches) {
        uint64_t identifier = (uint64_t)(uintptr_t)(__bridge void *)item;
        if (pen && item.type == UITouchTypePencil) {
            // Coalesced samples keep the Pencil's full 240 Hz stroke between frames.
            NSArray<UITouch *> *samples = phase == TouchMove ? [event coalescedTouchesForTouch:item] : nil;
            for (UITouch *sample in samples.count ? samples : @[item]) {
                CGPoint point = [sample locationInView:self];
                CGFloat maximum = sample.maximumPossibleForce;
                bool lifted = phase == TouchEnd || phase == TouchCancel;
                float force = lifted ? 0 : maximum > 0 ? (float)(sample.force / maximum) : 1;
                pen(identifier, phase, (float)point.x, (float)point.y, force, (float)sample.altitudeAngle,
                    (float)[sample azimuthAngleInView:self]);
            }
        } else if (touch) {
            CGPoint point = [item locationInView:self];
            touch(identifier, phase, (float)point.x, (float)point.y);
        }
    }
}

- (void)touchesBegan:(NSSet<UITouch *> *)items withEvent:(UIEvent *)event { [self forwardTouches:items event:event phase:TouchBegin]; }
- (void)touchesMoved:(NSSet<UITouch *> *)items withEvent:(UIEvent *)event { [self forwardTouches:items event:event phase:TouchMove]; }
- (void)touchesEnded:(NSSet<UITouch *> *)items withEvent:(UIEvent *)event { [self forwardTouches:items event:event phase:TouchEnd]; }
- (void)touchesCancelled:(NSSet<UITouch *> *)items withEvent:(UIEvent *)event { [self forwardTouches:items event:event phase:TouchCancel]; }
@end


// Bits match Garnet::Input::HapticFeatures.
enum { HapticRumble = 1, HapticTriggerRumble = 2 };

// CoreHaptics loads on demand so apps that never rumble need not link it.
static NSString *hapticConstant(const char *name) {
    static void *library;
    if (!library) library = dlopen("/System/Library/Frameworks/CoreHaptics.framework/CoreHaptics", RTLD_LAZY);
    NSString *__unsafe_unretained *address = library ? (NSString *__unsafe_unretained *)dlsym(library, name) : NULL;
    return address ? *address : nil;
}

// A pattern of one continuous event of the given intensity and sharpness (0 to 1).
static CHHapticPattern *hapticPattern(float intensity, float sharpness, double seconds) API_AVAILABLE(ios(13.0)) {
    NSString *intensityID = hapticConstant("CHHapticEventParameterIDHapticIntensity");
    NSString *sharpnessID = hapticConstant("CHHapticEventParameterIDHapticSharpness");
    NSString *continuous = hapticConstant("CHHapticEventTypeHapticContinuous");
    Class parameterClass = NSClassFromString(@"CHHapticEventParameter"), eventClass = NSClassFromString(@"CHHapticEvent");
    Class patternClass = NSClassFromString(@"CHHapticPattern");
    if (!intensityID || !sharpnessID || !continuous || !parameterClass || !eventClass || !patternClass) return nil;
    NSArray *parameters = @[[[parameterClass alloc] initWithParameterID:intensityID value:MIN(MAX(intensity, 0), 1)],
        [[parameterClass alloc] initWithParameterID:sharpnessID value:MIN(MAX(sharpness, 0), 1)]];
    CHHapticEvent *event = [[eventClass alloc] initWithEventType:continuous parameters:parameters relativeTime:0 duration:seconds];
    return [[patternClass alloc] initWithEvents:@[event] parameters:@[] error:NULL];
}

// Rumble for one controller through GameController haptics. Controllers with
// handle motors (Xbox, DualShock, DualSense) play the low-frequency strength
// on the left handle and the high-frequency one on the right; others play the
// stronger on their default locality. Xbox trigger motors are separate.
API_AVAILABLE(ios(14.0))
@interface GarnetPadHaptics : NSObject
@property(nonatomic, readonly) int32_t features;
- (instancetype)initWithController:(GCController *)controller;
- (void)playLow:(float)low high:(float)high left:(float)left right:(float)right seconds:(double)seconds;
- (void)stop;
@end

@implementation GarnetPadHaptics {
    NSMutableDictionary<NSString *, CHHapticEngine *> *_engines;
    NSMutableArray<id<CHHapticPatternPlayer>> *_players;
}

- (instancetype)initWithController:(GCController *)controller {
    if (!(self = [super init])) return nil;
    _engines = [NSMutableDictionary new];
    _players = [NSMutableArray new];
    GCDeviceHaptics *haptics = controller.haptics;
    if (!haptics || !hapticConstant("CHHapticEventTypeHapticContinuous")) return self;
    NSSet<GCHapticsLocality> *localities = haptics.supportedLocalities;
    if ([localities containsObject:GCHapticsLocalityLeftHandle] && [localities containsObject:GCHapticsLocalityRightHandle]) {
        [self addEngine:haptics key:@"low" locality:GCHapticsLocalityLeftHandle];
        [self addEngine:haptics key:@"high" locality:GCHapticsLocalityRightHandle];
    } else {
        [self addEngine:haptics key:@"body" locality:GCHapticsLocalityDefault];
    }
    if ([localities containsObject:GCHapticsLocalityLeftTrigger] && [localities containsObject:GCHapticsLocalityRightTrigger]) {
        [self addEngine:haptics key:@"left_trigger" locality:GCHapticsLocalityLeftTrigger];
        [self addEngine:haptics key:@"right_trigger" locality:GCHapticsLocalityRightTrigger];
    }
    if (_engines[@"low"] || _engines[@"body"]) _features |= HapticRumble;
    if (_engines[@"left_trigger"] && _engines[@"right_trigger"]) _features |= HapticTriggerRumble;
    return self;
}

- (void)addEngine:(GCDeviceHaptics *)haptics key:(NSString *)key locality:(GCHapticsLocality)locality {
    CHHapticEngine *engine = [haptics createEngineWithLocality:locality];
    if (!engine) return;
    // The system stops engines when the app backgrounds; restart on reset.
    __weak CHHapticEngine *weakEngine = engine;
    engine.resetHandler = ^{ [weakEngine startAndReturnError:NULL]; };
    if ([engine startAndReturnError:NULL]) _engines[key] = engine;
}

- (void)start:(NSString *)key intensity:(float)intensity sharpness:(float)sharpness seconds:(double)seconds {
    CHHapticEngine *engine = _engines[key];
    if (!engine || intensity <= 0) return;
    CHHapticPattern *pattern = hapticPattern(intensity, sharpness, seconds);
    id<CHHapticPatternPlayer> player = pattern ? [engine createPlayerWithPattern:pattern error:NULL] : nil;
    if (!player) return;
    if (![player startAtTime:0 error:NULL]) {
        // A stopped engine (after a suspend) starts again on demand.
        if (![engine startAndReturnError:NULL] || ![player startAtTime:0 error:NULL]) return;
    }
    [_players addObject:player];
}

- (void)playLow:(float)low high:(float)high left:(float)left right:(float)right seconds:(double)seconds {
    [self stop];
    if (seconds <= 0) return;
    if (_engines[@"body"]) {
        [self start:@"body" intensity:MAX(low, high) sharpness:high > low ? 0.8f : 0.3f seconds:seconds];
    } else {
        [self start:@"low" intensity:low sharpness:0.3f seconds:seconds];
        [self start:@"high" intensity:high sharpness:0.8f seconds:seconds];
    }
    [self start:@"left_trigger" intensity:left sharpness:0.5f seconds:seconds];
    [self start:@"right_trigger" intensity:right sharpness:0.5f seconds:seconds];
}

- (void)stop {
    for (id<CHHapticPatternPlayer> player in _players) [player stopAtTime:0 error:NULL];
    [_players removeAllObjects];
}

- (void)dealloc {
    [self stop];
    for (CHHapticEngine *engine in _engines.allValues) [engine stopWithCompletionHandler:nil];
}
@end

@interface GarnetIOSScene : UIResponder <UIWindowSceneDelegate>
@property(nonatomic, strong) UIWindow *window;
@property(nonatomic, strong) GarnetSurface *surface;
@property(nonatomic, strong) CADisplayLink *displayLink;
@property(nonatomic, strong) NSMapTable<GCController *, NSNumber *> *controllers;
@property(nonatomic) int32_t nextController;
@property(nonatomic) BOOL drawableAvailable;
@property(nonatomic, strong) CMMotionManager *motionManager;
// GarnetPadHaptics by controller id, made on first use.
@property(nonatomic, strong) NSMutableDictionary<NSNumber *, id> *haptics;
@end

// The connected scene, for the rumble functions Crystal calls.
static __weak GarnetIOSScene *currentScene;

@implementation GarnetIOSScene
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options {
    if (![scene isKindOfClass:UIWindowScene.class]) return;
    self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    self.surface = [GarnetSurface new];
    currentSurface = self.surface;
    self.surface.multipleTouchEnabled = YES;
    CAMetalLayer *layer = (CAMetalLayer *)self.surface.layer;
    layer.device = MTLCreateSystemDefaultDevice();
    // Garnet render targets hold linear colour; an sRGB drawable encodes it on presentation.
    layer.pixelFormat = MTLPixelFormatBGRA8Unorm_sRGB;
    CGColorSpaceRef colorSpace = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    layer.colorspace = colorSpace;
    CGColorSpaceRelease(colorSpace);
    layer.framebufferOnly = YES;
    UIViewController *root = [GarnetViewController new];
    root.view = self.surface;
    self.window.rootViewController = root;
    [self.window makeKeyAndVisible];
    self.controllers = [NSMapTable strongToStrongObjectsMapTable];
    self.haptics = [NSMutableDictionary new];
    currentScene = self;
    self.displayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(drawFrame)];
    self.displayLink.paused = YES;
    [self.displayLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(audioSessionChanged:)
        name:AVAudioSessionInterruptionNotification object:AVAudioSession.sharedInstance];
}

- (void)setSurfaceAvailable:(BOOL)available {
    if (self.drawableAvailable != available) {
        self.drawableAvailable = available;
        lifecycle(available ? SurfaceAvailable : SurfaceLost);
    }
}

- (void)sceneDidBecomeActive:(UIScene *)scene {
    lifecycle(Resume);
    [self startMotion];
    self.displayLink.paused = NO;
}

- (void)startMotion {
    if (!motionRequested || !motion || self.motionManager) return;
    dlopen("/System/Library/Frameworks/CoreMotion.framework/CoreMotion", RTLD_LAZY);
    Class managerClass = NSClassFromString(@"CMMotionManager");
    if (!managerClass) return;
    CMMotionManager *manager = [managerClass new];
    if (!manager.deviceMotionAvailable) return;
    manager.deviceMotionUpdateInterval = 1.0 / 60.0;
    [manager startDeviceMotionUpdates];
    self.motionManager = manager;
}

- (void)stopMotion {
    [self.motionManager stopDeviceMotionUpdates];
    self.motionManager = nil;
}

- (void)sceneWillResignActive:(UIScene *)scene {
    [self stopMotion];
    self.displayLink.paused = YES;
    lifecycle(Suspend);
    [self setSurfaceAvailable:NO];
}

- (void)sceneDidDisconnect:(UIScene *)scene {
    [self.displayLink invalidate];
    self.displayLink = nil;
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [self setSurfaceAvailable:NO];
    lifecycle(Close);
    [self.haptics removeAllObjects];
    currentSurface = nil;
}

- (id)padHaptics:(int32_t)identifier {
    if (@available(iOS 14.0, *)) {
        id existing = self.haptics[@(identifier)];
        if (existing) return existing;
        for (GCController *item in self.controllers.keyEnumerator) {
            if ([self.controllers objectForKey:item].intValue != identifier) continue;
            GarnetPadHaptics *created = [[GarnetPadHaptics alloc] initWithController:item];
            self.haptics[@(identifier)] = created;
            return created;
        }
    }
    return nil;
}

- (void)audioSessionChanged:(NSNotification *)notification {
    NSUInteger type = [notification.userInfo[AVAudioSessionInterruptionTypeKey] unsignedIntegerValue];
    NSUInteger options = [notification.userInfo[AVAudioSessionInterruptionOptionKey] unsignedIntegerValue];
    if (type == AVAudioSessionInterruptionTypeBegan) {
        dispatch_async(dispatch_get_main_queue(), ^{ lifecycle(AudioInterrupted); });
    } else if (options & AVAudioSessionInterruptionOptionShouldResume) {
        dispatch_async(dispatch_get_main_queue(), ^{ lifecycle(AudioRestored); });
    }
}

- (void)pollControllers {
    NSArray<GCController *> *active = GCController.controllers;
    for (GCController *item in self.controllers.keyEnumerator.allObjects) {
        if (![active containsObject:item]) {
            int32_t identifier = [self.controllers objectForKey:item].intValue;
            if (controller) controller(identifier, false, 0, 0, 0);
            if (gamepad) gamepad(identifier, false, 0, NULL);
            [self.haptics removeObjectForKey:@(identifier)];
            [self.controllers removeObjectForKey:item];
        }
    }
    for (GCController *item in active) {
        GCExtendedGamepad *pad = item.extendedGamepad;
        if (!pad) continue;
        NSNumber *identifier = [self.controllers objectForKey:item];
        if (!identifier) {
            self.nextController += 1;
            identifier = @(self.nextController);
            [self.controllers setObject:identifier forKey:item];
        }
        NSArray<GCControllerButtonInput *> *buttons = @[pad.buttonA, pad.buttonB, pad.buttonX, pad.buttonY,
            pad.dpad.up, pad.dpad.down, pad.dpad.left, pad.dpad.right, pad.leftShoulder, pad.rightShoulder];
        uint32_t bits = 0;
        for (NSUInteger i = 0; i < buttons.count; i++) if (buttons[i].pressed) bits |= UINT32_C(1) << i;
        if (controller) controller(identifier.intValue, true, bits, pad.leftThumbstick.xAxis.value, pad.leftThumbstick.yAxis.value);
        if (gamepad) {
            // Order matches Garnet::Input::GamepadButton.
            GCControllerButtonInput *standard[] = {pad.buttonA, pad.buttonB, pad.buttonX, pad.buttonY,
                pad.leftShoulder, pad.rightShoulder, pad.buttonOptions, pad.buttonMenu, pad.buttonHome,
                pad.leftThumbstickButton, pad.rightThumbstickButton, pad.dpad.up, pad.dpad.right, pad.dpad.down, pad.dpad.left};
            uint16_t mask = 0;
            for (int i = 0; i < 15; i++) if (standard[i] && standard[i].pressed) mask |= (uint16_t)(1u << i);
            float axes[6] = {pad.leftThumbstick.xAxis.value, -pad.leftThumbstick.yAxis.value,
                pad.rightThumbstick.xAxis.value, -pad.rightThumbstick.yAxis.value,
                pad.leftTrigger.value * 2 - 1, pad.rightTrigger.value * 2 - 1};
            gamepad(identifier.intValue, true, mask, axes);
        }
    }
}

- (void)drawFrame {
    CAMetalLayer *layer = (CAMetalLayer *)self.surface.layer;
    [self pollControllers];
    if (self.motionManager && self.motionManager.deviceMotion) {
        CMAcceleration g = self.motionManager.deviceMotion.gravity;
        motion((float)g.x, (float)g.y, (float)g.z);
    }
    id<CAMetalDrawable> drawable = layer.drawableSize.width > 0 && layer.drawableSize.height > 0 ? [layer nextDrawable] : nil;
    [self setSurfaceAvailable:drawable != nil];
    if (!drawable) return;
    sampleMotion(self.window.windowScene);
    id<MTLTexture> texture = drawable.texture;
    frame((int32_t)texture.width, (int32_t)texture.height, (__bridge void *)drawable, (__bridge void *)texture);
}
@end

@interface GarnetIOSApp : UIResponder <UIApplicationDelegate>
@end

@implementation GarnetIOSApp
- (UISceneConfiguration *)application:(UIApplication *)application configurationForConnectingSceneSession:(UISceneSession *)session
    options:(UISceneConnectionOptions *)options {
    UISceneConfiguration *configuration = [[UISceneConfiguration alloc] initWithName:nil sessionRole:session.role];
    configuration.delegateClass = GarnetIOSScene.class;
    return configuration;
}
- (void)applicationDidReceiveMemoryWarning:(UIApplication *)application { lifecycle(MemoryPressure); }
@end

static int32_t garnet_ios_start(void) {
    @autoreleasepool {
        char name[] = "Garnet";
        char *argv[] = {name, NULL};
        return UIApplicationMain(1, argv, nil, NSStringFromClass(GarnetIOSApp.class));
    }
}

// Garnet::Input::HapticFeatures bits for a controller id from the gamepad callback.
int32_t garnet_ios_haptic_features(int32_t identifier) {
    if (@available(iOS 14.0, *)) {
        GarnetPadHaptics *pad = [currentScene padHaptics:identifier];
        return pad ? pad.features : 0;
    }
    return 0;
}

// Plays rumble strengths (0 to 1) on a controller for *seconds*, replacing
// what it played before; zero seconds stops it.
void garnet_ios_rumble(int32_t identifier, float low, float high, float left, float right, double seconds) {
    if (@available(iOS 14.0, *)) {
        GarnetPadHaptics *pad = [currentScene padHaptics:identifier];
        [pad playLow:low high:high left:left right:right seconds:seconds];
    }
}

// Legacy entry point: ten-button controller callback with the left stick.
int32_t garnet_ios_run(void (*eventFn)(int32_t), void (*frameFn)(int32_t, int32_t, void *, void *),
    void (*touchFn)(uint64_t, int32_t, float, float), void (*controllerFn)(int32_t, bool, uint32_t, float, float)) {
    lifecycle = eventFn;
    frame = frameFn;
    touch = touchFn;
    controller = controllerFn;
    return garnet_ios_start();
}

// Generic entry point used by Garnet::App::IOS. Runs UIApplicationMain.
int32_t garnet_ios_main(const GarnetIOSCallbacks *callbacks) {
    lifecycle = callbacks->lifecycle;
    frame = callbacks->frame;
    touch = callbacks->touch;
    gamepad = callbacks->gamepad;
    motion = callbacks->motion;
    pen = callbacks->pen;
    return garnet_ios_start();
}
