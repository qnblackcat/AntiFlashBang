// "Tilt to brighten" (off by default): after a request is blocked, watch for up to 3 minutes for the phone being turned
// towards someone else's scanner: rotated more than 45° from how it was held at the request AND Face ID no longer
// sees a face. Only then is the brightness the app wanted applied; turning back below 25° undoes it, and so does
// Face ID seeing the user again with the phone tilted about as before (they may hold it differently by then, or
// have turned around, so that the 25° are never reached). The posture at that moment then becomes the new reference.
// Locking the phone ends the watch.
//
// SpringBoard side: reads the motion sensor and decides.
// backboardd side: takes one face sample each time it is asked (BiometricKit on the AttentionAwareness sampler's
// Face ID device, as in ScreenDistancePill's Daemon16.xm) and answers through a notify state. It touches no files,
// so its sandbox doesn't matter.

#import <CoreMotion/CoreMotion.h>
#include <dlfcn.h>
#include <notify.h>
#import <objc/runtime.h>
#import "AFBPresent.h"
#import "AFBPrefs.h"
#import "AFBLog.h"

#define AFB_FACE_REQUEST "com.qn.antiflashbang/faceRequest"
#define AFB_FACE_RESULT  "com.qn.antiflashbang/faceResult"
#define AFB_WATCH_DURATION 180.0   // long enough to queue with the code already open
#define AFB_SAMPLE_DEGREES 30.0   // ask Face ID early, so the answer is there by the time it passes 45°
#define AFB_RAISE_DEGREES 45.0
#define AFB_RESTORE_DEGREES 25.0
#define AFB_SEEN_TO_RESTORE 2     // consecutive samples: the face is sometimes still seen while the phone is moving away
// A quick flick is deliberate: from the "turned back" angle to past 60° this fast raises at once, without asking Face ID
#define AFB_FLICK_FROM_DEGREES AFB_RESTORE_DEGREES
#define AFB_FLICK_TO_DEGREES 60.0
#define AFB_FLICK_SECONDS 0.6
#define AFB_SAMPLE_TIMEOUT 1.0   // with nobody in view the operation runs until this

// notify state: status in the low byte
typedef NS_ENUM(uint64_t, AFBFaceStatus) {
    AFBFaceNone = 1,      // sampled, no face
    AFBFaceSeen = 2,
    AFBFaceUnknown = 3,   // no Face ID device, sensor busy...: never a reason to raise
};

#pragma mark - SpringBoard

static CMMotionManager *motionManager;
static CMAttitude *startAttitude;
static NSString *watchedApp;            // nil: not watching
static dispatch_block_t raiseBlock, restoreBlock;
static BOOL raised, sampling;
static BOOL faceGone;   // latest sample since passing 30° saw no face
static double degrees;
static double tilt;                // like degrees, but from gravity only: turning around doesn't count
static CMAcceleration startGravity;
static int seenWhileRaised;
static NSTimeInterval lastLevelAt;   // last reading below AFB_FLICK_FROM_DEGREES
static NSUInteger watchGeneration;

static void AFBStopWatching(BOOL restore, NSString *reason) {
    if (!watchedApp) return;
    AFBLog("watch end (%@), raised %d", reason, raised);
    if (raised && restore) restoreBlock();
    [motionManager stopDeviceMotionUpdates];
    watchedApp = nil;
    startAttitude = nil;
    raiseBlock = restoreBlock = nil;
    raised = sampling = faceGone = NO;
    degrees = tilt = 0;   // a late face answer must not be judged by the last watch's angles
}

static void AFBRaiseIfShown(void) {
    if (raised || !faceGone || degrees <= AFB_RAISE_DEGREES) return;
    AFBLog("shown (%.0f deg, no face) -> raise", degrees);
    raised = YES;
    faceGone = NO;
    seenWhileRaised = 0;
    raiseBlock();
}

static void AFBMotionUpdate(CMDeviceMotion *motion) {
    if (!watchedApp) return;
    CMAcceleration g = motion.gravity;
    if (!startAttitude) {   // "the user is looking at it"
        startAttitude = motion.attitude;
        startGravity = g;
    }
    double dot = g.x * startGravity.x + g.y * startGravity.y + g.z * startGravity.z;
    tilt = acos(MAX(-1.0, MIN(1.0, dot))) * 180 / M_PI;
    CMAttitude *delta = [motion.attitude copy];
    [delta multiplyByInverseOfAttitude:startAttitude];
    degrees = 2 * acos(MIN(1.0, fabs(delta.quaternion.w))) * 180 / M_PI;
    if (degrees < AFB_FLICK_FROM_DEGREES) lastLevelAt = motion.timestamp;
    if (raised) {
        if (degrees >= AFB_RESTORE_DEGREES) {
            if (tilt < AFB_RAISE_DEGREES && !sampling) {
                sampling = YES;
                notify_post(AFB_FACE_REQUEST);
            }
            return;
        }
        AFBLog("turned back (%.0f deg) -> restore", degrees);
        raised = NO;
        restoreBlock();
    } else if (degrees > AFB_FLICK_TO_DEGREES && motion.timestamp - lastLevelAt < AFB_FLICK_SECONDS) {
        AFBLog("flicked (%.0f deg in %.1fs) -> raise", degrees, motion.timestamp - lastLevelAt);
        raised = YES;
        faceGone = NO;
        seenWhileRaised = 0;
        raiseBlock();
    } else if (degrees <= AFB_SAMPLE_DEGREES) {
        faceGone = NO;   // back to looking at it: an old answer doesn't count
    } else {
        AFBRaiseIfShown();
        if (!raised && !sampling) {
            sampling = YES;
            notify_post(AFB_FACE_REQUEST);
        }
    }
}

static void AFBFaceResult(AFBFaceStatus status) {
    sampling = NO;
    if (!watchedApp) return;
    AFBLog("rotated %.0f deg, tilt %.0f deg, face status %llu, raised %d", degrees, tilt, status, raised);
    if (raised) {
        seenWhileRaised = status == AFBFaceSeen && tilt < AFB_RAISE_DEGREES ? seenWhileRaised + 1 : 0;
        if (seenWhileRaised < AFB_SEEN_TO_RESTORE) return;
        AFBLog("looking again -> restore");
        raised = NO;
        seenWhileRaised = 0;
        restoreBlock();
        startAttitude = nil;   // the user is looking at it again, however the phone is held now
        return;
    }
    faceGone = status == AFBFaceNone && degrees > AFB_SAMPLE_DEGREES;
    AFBRaiseIfShown();
}

// (Re)starts the 3 minutes
static void AFBExpireLater(void) {
    NSUInteger generation = ++watchGeneration;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(AFB_WATCH_DURATION * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (generation == watchGeneration) AFBStopWatching(YES, @"3 min elapsed");
    });
}

void AFBPresentStart(NSString *app, dispatch_block_t raise, dispatch_block_t restore) {
    NSNumber *enabled = AFBPrefsLoad()[AFB_RAISE_WHEN_SHOWN];
    if (!enabled.boolValue || !app) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([watchedApp isEqualToString:app]) {   // asked again: keep the original posture, but more time
            AFBExpireLater();
            return;
        }
        AFBStopWatching(YES, @"another app");
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            motionManager = [CMMotionManager new];
            motionManager.deviceMotionUpdateInterval = 0.1;
            int token;
            notify_register_dispatch(AFB_FACE_RESULT, &token, dispatch_get_main_queue(), ^(int t) {
                uint64_t state = 0;
                notify_get_state(t, &state);
                AFBFaceResult(state);
            });
            // a locked phone in a pocket is turned away with no face in sight
            notify_register_dispatch("com.apple.springboard.hasBlankedScreen", &token, dispatch_get_main_queue(), ^(int t) {
                uint64_t blanked = 0;
                notify_get_state(t, &blanked);
                if (blanked) AFBStopWatching(YES, @"screen off");
            });
        });
        if (!motionManager.deviceMotionAvailable) return;
        watchedApp = [app copy];
        raiseBlock = raise;
        restoreBlock = restore;
        AFBExpireLater();
        AFBLog("watch start: %@", app);
        [motionManager startDeviceMotionUpdatesToQueue:NSOperationQueue.mainQueue withHandler:^(CMDeviceMotion *motion, NSError *error) {
            if (motion) AFBMotionUpdate(motion);
        }];
    });
}

void AFBPresentStop(BOOL restore, NSString *reason) {
    dispatch_async(dispatch_get_main_queue(), ^{ AFBStopWatching(restore, reason); });
}

void AFBPresentFrontApp(NSString *app) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (![watchedApp isEqualToString:app]) AFBStopWatching(YES, @"app switched");
    });
}

#pragma mark - backboardd

@interface BKFaceDetectStateInfo : NSObject
@property (nonatomic, retain) NSNumber *distance;
@property (nonatomic, readonly) bool faceDetected;
@end

@interface BKFaceDetectOperation : NSObject
@property (nonatomic, assign) id delegate;
@property (nonatomic) double timeout;
- (instancetype)initWithDevice:(id)device;
- (void)startBioOperation:(bool)arg1 reply:(void (^)(intptr_t, intptr_t))reply;
@end

@interface AWPearlAttentionSampler : NSObject
@end

static __weak AWPearlAttentionSampler *pearlSampler;

static void AFBReplyFace(AFBFaceStatus status) {
    static int token = NOTIFY_TOKEN_INVALID;
    if (token == NOTIFY_TOKEN_INVALID) notify_register_check(AFB_FACE_RESULT, &token);
    notify_set_state(token, status);
    notify_post(AFB_FACE_RESULT);
}

@interface AFBFaceSample : NSObject
@property (nonatomic, strong) BKFaceDetectOperation *operation;
@property (nonatomic, strong) BKFaceDetectStateInfo *info;
@end

static AFBFaceSample *currentSample;

@implementation AFBFaceSample

- (void)operation:(id)operation faceDetectStateChanged:(BKFaceDetectStateInfo *)info {
    self.info = info;   // the last state before the operation finishes counts
}

- (void)operation:(id)operation finishedWithReason:(long long)reason {
    dispatch_async(dispatch_get_main_queue(), ^{ [self finish]; });
}

- (void)finish {
    if (currentSample != self) return;
    currentSample = nil;
    BKFaceDetectStateInfo *info = self.info;
    AFBReplyFace(!info ? AFBFaceUnknown : info.faceDetected ? AFBFaceSeen : AFBFaceNone);
}

@end

static void AFBTakeSample(void) {
    if (currentSample) return;   // its own reply is on the way
    AWPearlAttentionSampler *sampler = pearlSampler;
    id device = nil;
    @try {
        device = [sampler valueForKey:@"_pearlDevice"];
    } @catch (NSException *exception) {}
    Class operationClass = objc_getClass("BKFaceDetectOperation");
    if (!device || !operationClass) {
        AFBReplyFace(AFBFaceUnknown);
        return;
    }
    AFBFaceSample *sample = [AFBFaceSample new];
    sample.operation = [[operationClass alloc] initWithDevice:device];
    sample.operation.delegate = sample;
    sample.operation.timeout = AFB_SAMPLE_TIMEOUT;
    currentSample = sample;
    __weak AFBFaceSample *weakSample = sample;   // the operation keeps the reply block: no cycle
    [sample.operation startBioOperation:YES reply:^(intptr_t success, intptr_t error) {
        if (success) return;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSample finish]; });
    }];
    // safety net on top of the operation's own timeout
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((AFB_SAMPLE_TIMEOUT + 3) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [sample finish];
    });
}

%group Backboardd
%hook AWPearlAttentionSampler
- (id)init {
    id sampler = %orig;
    pearlSampler = sampler;
    return sampler;
}
%end
%end

%ctor {
    if (![NSProcessInfo.processInfo.processName isEqualToString:@"backboardd"]) return;
    // backboardd loads these lazily
    dlopen("/System/Library/PrivateFrameworks/AttentionAwareness.framework/AttentionAwareness", RTLD_NOW);
    dlopen("/System/Library/PrivateFrameworks/BiometricKit.framework/BiometricKit", RTLD_NOW);
    if (!objc_getClass("AWPearlAttentionSampler") || !objc_getClass("BKFaceDetectOperation")) return;
    %init(Backboardd);
    int token;
    notify_register_dispatch(AFB_FACE_REQUEST, &token, dispatch_get_main_queue(), ^(int t) {
        AFBTakeSample();
    });
}
