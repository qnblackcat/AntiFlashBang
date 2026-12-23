#import <UIKit/UIKit.h>
#include <notify.h>
#import <version.h>
#import "AFBPrefs.h"
#import "AFBLog.h"
#import "AFBPresent.h"

@interface SBApplication : NSObject
@property (nonatomic, readonly) NSString *bundleIdentifier;
@end

@interface UIApplication (AntiFlashBang)
- (SBApplication *)_accessibilityFrontMostApplication;   // SpringBoard only
@end

static float (*AFBGetCurrentBrightness)(void);
static void (*AFBSetBrightness)(float);
static __thread BOOL AFBOwnChange;   // our own call, not an app's request

@interface PKBacklightController : NSObject
- (void)_updateBacklightNits:(float)nits period:(double)period disableWhitePointShift:(BOOL)disable;
- (void)_updateBacklightNits:(float)nits period:(double)period;
@end

// "Tilt to brighten" for pass sheets: SpringBoard decides, the process that blocked the request applies it.
#define AFB_PASS_RAISE_NOTIFICATION    "com.qn.antiflashbang/passRaise"      // state 1: raise, 0: undo
#define AFB_PASS_RELEASED_NOTIFICATION "com.qn.antiflashbang/passReleased"

// A request that raises brightness this much above the current level counts as a "flashbang". No fixed target
// level, because some apps only go up to 0.7 (ShopeePay). Brightness swipes in video players can step by more
// than the default (Infuse: <= 0.13), but those apps aren't meant to be on the blocked list.
static float AFBMaxJump(void) {
    NSNumber *value = AFBPrefsLoad()[AFB_MAX_JUMP];
    return value ? value.floatValue : AFB_DEFAULT_MAX_JUMP;
}

static BOOL AFBIsEnabled(void) {
    NSNumber *value = AFBPrefsLoad()[AFB_ENABLED];
    return value ? value.boolValue : YES;
}

// Optional (off by default): a screen that is already bright, e.g. outdoors in daylight, may be raised further.
static BOOL AFBIsAlreadyBright(float current) {
    NSDictionary *prefs = AFBPrefsLoad();
    if (![prefs[AFB_ALLOW_BRIGHT] boolValue]) return NO;
    NSNumber *level = prefs[AFB_BRIGHT_LEVEL];
    return current > (level ? level.floatValue : AFB_DEFAULT_BRIGHT_LEVEL);
}

static BOOL AFBIsBlockedApp(NSString *bundleID) {
    if (!AFBIsEnabled()) return NO;
    id blocked = AFBPrefsLoad()[AFB_BLOCKED_APPS];
    return bundleID && [blocked isKindOfClass:NSArray.class] && [blocked containsObject:bundleID];
}

// SpringBoard only, main queue. An app may ask several times for the same QR screen: count those once.
static void AFBCountBlocked(NSString *app) {
    static NSMutableDictionary<NSString *, NSDate *> *lastBlocked;
    NSNumber *enabled = AFBPrefsLoad()[AFB_STATS];
    if (!app || (enabled && !enabled.boolValue)) return;   // on by default
    if (!lastBlocked) lastBlocked = [NSMutableDictionary new];
    NSDate *last = lastBlocked[app];
    lastBlocked[app] = [NSDate date];
    if (last && -last.timeIntervalSinceNow < 10) return;
    NSString *path = AFBStatsPath();
    NSMutableDictionary *stats = [NSMutableDictionary dictionaryWithContentsOfFile:path] ?: [NSMutableDictionary new];
    stats[app] = @([stats[app] integerValue] + 1);
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent
                            withIntermediateDirectories:YES attributes:nil error:NULL];
    if (![stats writeToFile:path atomically:YES]) AFBLog("couldn't write %@", path);
}

// What the brightness hook last blocked, for "tilt to brighten". The watch is over once the app sets something else.
static float AFBWantedBrightness, AFBBrightnessBefore;

static void AFBSetOwnBrightness(float value) {
    AFBOwnChange = YES;
    AFBSetBrightness(value);
    AFBOwnChange = NO;
}

static void AFBWatchBrightness(NSString *app) {
    AFBPresentStart(app, ^{
        AFBBrightnessBefore = AFBGetCurrentBrightness();
        AFBSetOwnBrightness(AFBWantedBrightness);
    }, ^{
        // leave it alone if the user or something else has changed it since
        if (fabsf(AFBGetCurrentBrightness() - AFBWantedBrightness) < 0.05f) AFBSetOwnBrightness(AFBBrightnessBefore);
    });
}

static void AFBSetPassRaised(BOOL raised) {
    static int token = NOTIFY_TOKEN_INVALID;
    if (token == NOTIFY_TOKEN_INVALID) notify_register_check(AFB_PASS_RAISE_NOTIFICATION, &token);
    notify_set_state(token, raised);
    notify_post(AFB_PASS_RAISE_NOTIFICATION);
}

// In PassbookUIService the pass UI is embedded by another app, and this process can't tell which one
// (_hostApplicationBundleIdentifier returns nil). So SpringBoard, which knows the frontmost app, publishes the
// answer to "block or not" as the state of a Darwin notification, which a sandboxed process can still read.
// With no frontmost app (lock screen, home screen) it counts as Wallet.
static int AFBStateToken(void) {
    static int token = NOTIFY_TOKEN_INVALID;
    if (token == NOTIFY_TOKEN_INVALID) notify_register_check("com.qn.antiflashbang/blockFrontApp", &token);
    return token;
}

static BOOL AFBShouldBlockPassKit(void) {
    if (AFBIsAlreadyBright(UIScreen.mainScreen.brightness)) return NO;
    NSString *bundleID = NSBundle.mainBundle.bundleIdentifier;
    if ([bundleID isEqualToString:@"com.apple.Passbook"]) return AFBIsBlockedApp(bundleID);
    if (!AFBIsEnabled()) return NO;   // takes effect at once, without waiting for an app switch
    uint64_t state = 0;
    notify_get_state(AFBStateToken(), &state);
    return state != 0;
}

// The pass process: remembers what it blocked so that it can apply it later.
static __weak PKBacklightController *AFBPassController;
static float AFBPassNits;
static double AFBPassPeriod;
static BOOL AFBPassRaised, AFBPassApplying;

static void AFBApplyPassNits(float nits) {
    PKBacklightController *controller = AFBPassController;
    AFBPassApplying = YES;
    if ([controller respondsToSelector:@selector(_updateBacklightNits:period:disableWhitePointShift:)]) {
        [controller _updateBacklightNits:nits period:AFBPassPeriod disableWhitePointShift:NO];
    } else {
        [controller _updateBacklightNits:nits period:AFBPassPeriod];
    }
    AFBPassApplying = NO;
}

// Every request from PassKit goes through here. Returns YES if it has to be forced to 0.
static BOOL AFBFilterPass(PKBacklightController *controller, float nits, double period) {
    if (nits <= 0) {   // releasing the backlight
        AFBPassNits = 0;
        AFBPassRaised = NO;
        notify_post(AFB_PASS_RELEASED_NOTIFICATION);
        return AFBShouldBlockPassKit();
    }
    if (AFBPassRaised || !AFBShouldBlockPassKit()) return NO;
    AFBPassController = controller;
    AFBPassNits = nits;
    AFBPassPeriod = period;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        int token;
        notify_register_dispatch(AFB_PASS_RAISE_NOTIFICATION, &token, dispatch_get_main_queue(), ^(int t) {
            uint64_t state = 0;
            notify_get_state(t, &state);
            if (AFBPassNits <= 0 || AFBPassRaised == (state != 0)) return;   // nothing blocked in this process
            AFBPassRaised = state != 0;
            AFBLog("shown -> pass nits %.1f", AFBPassRaised ? AFBPassNits : 0);
            AFBApplyPassNits(AFBPassRaised ? AFBPassNits : 0);
        });
    });
    notify_post(AFB_PASS_BLOCKED_NOTIFICATION);
    return YES;
}

// An app calling -[UIScreen setBrightness:] doesn't set the brightness itself: the value goes into its scene
// settings, and SpringBoard calls this function to apply it. Control Center, the hardware buttons and
// auto-brightness don't come through here.
%group SpringBoardBrightness
%hookf(void, BKSDisplayBrightnessSetWithImplicitTransaction, float value) {
    if (AFBOwnChange) {
        %orig;
        return;
    }
    float current = AFBGetCurrentBrightness();
    BOOL block = value - current > AFBMaxJump() && !AFBIsAlreadyBright(current);
    // Only the frontmost app can change the brightness, so that is the caller.
    NSString *app = block ? [UIApplication.sharedApplication _accessibilityFrontMostApplication].bundleIdentifier : nil;
    block = block && AFBIsBlockedApp(app);
    AFBLog("app brightness %.3f (current %.3f) %@ %@", value, current, block ? @"BLOCKED" : @"passed", app ?: @"");
    if (block) {
        dispatch_async(dispatch_get_main_queue(), ^{
            AFBWantedBrightness = value;
            AFBCountBlocked(app);
        });
        AFBWatchBrightness(app);
        return;
    }
    // the app (or the system, leaving it) set something else: the watch is over, and that value stands
    if (value < AFBWantedBrightness - 0.01f) AFBPresentStop(NO, @"brightness set");
    %orig;
}

// Tell PassbookUIService whether the frontmost app is blocked. Recomputed on every app switch, so a change to
// the list in Settings applies when you return to the app.
%hook SpringBoard
- (void)frontDisplayDidChange:(id)display {
    %orig;
    NSString *app = [display respondsToSelector:@selector(bundleIdentifier)] ? [display bundleIdentifier] : nil;
    BOOL block = AFBIsBlockedApp(app ?: @"com.apple.Passbook");
    notify_set_state(AFBStateToken(), block);
    AFBPresentFrontApp(app ?: @"com.apple.Passbook");
    AFBLog("front app %@ -> block passes %d", app, block);
}
%end
%end

// The "Add to Wallet" sheet takes another path: PassKit sets a minimum brightness (nits) through CoreBrightness.
// Force that minimum to 0 (off), which is what PassKit itself does to release it, only for the chosen apps.
%group PassKitBacklight
%hook PKBacklightController
- (void)_updateBacklightNits:(float)nits period:(double)period disableWhitePointShift:(BOOL)disable {
    BOOL block = !AFBPassApplying && AFBFilterPass(self, nits, period);
    AFBLog("PKBacklightController nits %.1f period %.2f whitePoint %d (current %.3f) -> %@", nits, period, disable, UIScreen.mainScreen.brightness, block ? @"forced 0" : @"passed");
    if (!block) {
        %orig;
        return;
    }
    %orig(0.0f, period, NO);
}
%end
%end

// Some iOS 14 releases (14.8) have no disableWhitePointShift: argument
%group PassKitBacklightIOS14
%hook PKBacklightController
- (void)_updateBacklightNits:(float)nits period:(double)period {
    BOOL block = !AFBPassApplying && AFBFilterPass(self, nits, period);
    AFBLog("PKBacklightController nits %.1f period %.2f (current %.3f) -> %@", nits, period, UIScreen.mainScreen.brightness, block ? @"forced 0" : @"passed");
    %orig(block ? 0.0f : nits, period);
}
%end
%end

%ctor {
    if ([NSProcessInfo.processInfo.processName isEqualToString:@"backboardd"]) return;   // see AFBPresent.x
    NSString *bundleID = NSBundle.mainBundle.bundleIdentifier;
    AFBLog("loaded in %@", bundleID);
    if (![bundleID isEqualToString:@"com.apple.springboard"]) {
        %init(PassKitBacklight);
        if (!IS_IOS_OR_NEWER(iOS_15_0)) %init(PassKitBacklightIOS14);
        return;
    }
    MSImageRef bks = MSGetImageByName("/System/Library/PrivateFrameworks/BackBoardServices.framework/BackBoardServices");
    void *set = bks ? MSFindSymbol(bks, "_BKSDisplayBrightnessSetWithImplicitTransaction") : NULL;
    void *get = bks ? MSFindSymbol(bks, "_BKSDisplayBrightnessGetCurrent") : NULL;
    AFBGetCurrentBrightness = (float (*)(void))get;
    AFBSetBrightness = (void (*)(float))set;
    int token;
    notify_register_dispatch(AFB_PASS_RELEASED_NOTIFICATION, &token, dispatch_get_main_queue(), ^(int t) {
        AFBPresentStop(NO, @"pass released");   // PassKit releases the backlight itself
    });
    notify_register_dispatch(AFB_PASS_BLOCKED_NOTIFICATION, &token, dispatch_get_main_queue(), ^(int t) {
        NSString *app = [UIApplication.sharedApplication _accessibilityFrontMostApplication].bundleIdentifier;
        AFBCountBlocked(app ?: @"com.apple.Passbook");
        AFBPresentStart(app ?: @"com.apple.Passbook", ^{ AFBSetPassRaised(YES); }, ^{ AFBSetPassRaised(NO); });
    });
    if (set && get) %init(SpringBoardBrightness, BKSDisplayBrightnessSetWithImplicitTransaction = set);
    else AFBLog("BackBoardServices symbols not found");
}
