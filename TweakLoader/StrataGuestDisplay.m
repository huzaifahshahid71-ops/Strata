//
//  StrataGuestDisplay.m
//  Fills an external display from an app that runs in Strata's own process, with all of its memory.
//
//  The app's scene reports the display's shape at its source (_referenceBounds), so that the screen, the scene, windows,
//  rotation and SwiftUI all agree on one size. The windows stay small and touchable on the iPhone, and a portal shows
//  the main one full screen on the display. iOS 27 or later; earlier systems mirror.
//
#import "StrataGuestDisplay.h"
#import "../LiveContainer/utils.h"
#include "../LiveContainerSwiftUI/Utilities/StrataPhoneCover.m"
#import "../LiveContainerSwiftUI/Utilities/StrataDisplayLayout.h"
#include <dlfcn.h>
#include <mach-o/getsect.h>

UIWindowScene *StrataGuestMainScene(void) {
    UIWindowScene *other = nil;
    for (UIWindowScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class] || [scene.session.role containsString:@"External"]) continue;
        if (scene.activationState == UISceneActivationStateForegroundActive) return scene;
        if (!other) other = scene;
    }
    return other;
}

// MARK: One size for the whole app

static CGRect (*StrataOriginalReferenceBounds)(id, SEL);
static UIEdgeInsets (*StrataOriginalInsets)(id, SEL, NSInteger, BOOL);
// A scene that is still being set up has no role yet; it could be the display's.
static BOOL StrataIsMainScene(UIScene *scene) { NSString *role = scene.session.role; return role && ![role containsString:@"External"]; }
/// The iPhone's own size, in the orientation the app is in.
static CGSize StrataPhoneSize(UIWindowScene *scene) {
    CGSize size = StrataOriginalReferenceBounds ? StrataOriginalReferenceBounds(scene, @selector(_referenceBounds)).size : scene.coordinateSpace.bounds.size;
    BOOL landscape = UIInterfaceOrientationIsLandscape(scene.effectiveGeometry.interfaceOrientation);
    return landscape == (size.width >= size.height) ? size : CGSizeMake(size.height, size.width);
}
// Always reported for portrait.
static CGRect StrataReferenceBounds(id self, SEL _cmd) {
    CGRect original = StrataOriginalReferenceBounds(self, _cmd);
    CGSize size = StrataGuestDisplaySize();
    return size.width > 1 && StrataIsMainScene(self) ? CGRectMake(0, 0, MIN(size.width, size.height), MAX(size.width, size.height)) : original;
}
// The scene's coordinateSpace, in the current orientation. Only the app and SwiftUI get the display's shape: UIKit
// passes this size on to iOS, which would make the display's own scene that small.
static uintptr_t StrataUIKitStart, StrataUIKitEnd;
static CGRect (*StrataOriginalSpaceBounds)(id, SEL);
__attribute__((noinline)) static CGRect StrataSpaceBounds(id self, SEL _cmd) {
    CGRect original = StrataOriginalSpaceBounds(self, _cmd);
    CGSize size = StrataGuestDisplaySize();
    uintptr_t caller = (uintptr_t)__builtin_extract_return_addr(__builtin_return_address(0));
    if (size.width <= 1 || (caller >= StrataUIKitStart && caller < StrataUIKitEnd)) return original;
    UIScene *scene = [self respondsToSelector:@selector(windowScene)] ? [self windowScene] : nil;
    if (!scene || !StrataIsMainScene(scene)) return original;
    CGFloat shorter = MIN(size.width, size.height), longer = MAX(size.width, size.height);
    return original.size.width >= original.size.height ? CGRectMake(0, 0, longer, shorter) : CGRectMake(0, 0, shorter, longer);
}
// A display has no camera cutout, home indicator or round corners.
static UIEdgeInsets StrataInsets(id self, SEL _cmd, NSInteger orientation, BOOL hidden) {
    return StrataGuestDisplaySize().width > 1 && StrataIsMainScene(self) ? UIEdgeInsetsZero : StrataOriginalInsets(self, _cmd, orientation, hidden);
}
static BOOL StrataHookScene(void) {
    SEL bounds = @selector(_referenceBounds), insets = @selector(_safeAreaInsetsForInterfaceOrientation:statusBarHidden:);
    Method method = class_getInstanceMethod(UIWindowScene.class, bounds), other = class_getInstanceMethod(UIWindowScene.class, insets);
    Class space = NSClassFromString(@"_UIWindowSceneCoordinateSpace");
    Method third = class_getInstanceMethod(space, @selector(bounds));
    if (!method || !other || !third || ![space instancesRespondToSelector:@selector(windowScene)]) return NO;
    Dl_info info; unsigned long length = 0;
    if (!dladdr((void *)method_getImplementation(third), &info) || !info.dli_fbase) return NO;
    uint8_t *text = getsegmentdata((const struct mach_header_64 *)info.dli_fbase, "__TEXT", &length);
    if (!text || !length) return NO;
    StrataUIKitStart = (uintptr_t)text; StrataUIKitEnd = StrataUIKitStart + length;
    StrataOriginalSpaceBounds = (void *)method_setImplementation(third, (IMP)StrataSpaceBounds);
    StrataOriginalReferenceBounds = (void *)method_getImplementation(method);
    StrataOriginalInsets = (void *)method_getImplementation(other);
    class_replaceMethod(UIWindowScene.class, bounds, (IMP)StrataReferenceBounds, method_getTypeEncoding(method));
    class_replaceMethod(UIWindowScene.class, insets, (IMP)StrataInsets, method_getTypeEncoding(other));
    return YES;
}

@interface UIWindowScene(StrataGuestDisplay)
- (CGRect)_referenceBounds;
- (UIEdgeInsets)_safeAreaInsetsForInterfaceOrientation:(NSInteger)orientation statusBarHidden:(BOOL)hidden;
- (void)_computeTraitCollectionAndCoordinateSpaceForcingDelegateCallback:(BOOL)force withAction:(id)action;
@end
@interface UIWindow(StrataGuestDisplay)
- (void)_sceneBoundsDidChange;
- (void)_sceneSettingsSafeAreaInsetsDidChange;
@end

@interface StrataGuestDisplayHolder : UIViewController
@end
@implementation StrataGuestDisplayHolder
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return UIInterfaceOrientationMaskAll; }
@end

API_AVAILABLE(ios(27.0))
@interface StrataGuestDisplay : NSObject
@property(nonatomic) UIWindow *holder, *window;
@property(nonatomic) UISceneAccessoryRegistration *registration;
@property(nonatomic) UIView *stage, *portal;
@property(nonatomic, weak) UIWindow *mirrored;
@property(nonatomic, weak) UIWindowScene *scene;
@property(nonatomic) NSTimer *timer;
@property(nonatomic) BOOL idleTimer, portraitOnly, phoneOff;
@property(nonatomic) int zoom;
@property(nonatomic) NSString *resolution;
@property(nonatomic) CGSize stageSize, displaySize;
@property(nonatomic) NSHashTable<UIWindow *> *placed;
/// What the app is told: the expected size while it starts, then the real one.
/// Its pixels per point, so that both together are the display's own pixels.
@property(nonatomic) CGFloat scale;
@property(nonatomic) CGSize size;
+ (instancetype)shared;
@end

API_AVAILABLE(ios(27.0))
@interface StrataGuestDisplayScene : UIResponder <UIWindowSceneDelegate>
@end

@implementation StrataGuestDisplay
+ (instancetype)shared { static StrataGuestDisplay *shared; static dispatch_once_t once; dispatch_once(&once, ^{ shared = [self new]; shared.placed = [NSHashTable weakObjectsHashTable]; }); return shared; }

- (void)registerDisplay {
    UIWindowScene *main = StrataGuestMainScene();
    if (self.registration || !main) return;
    // Its own tiny window: iOS withdraws the display when something covers the view controller that asked for it.
    self.holder = [[UIWindow alloc] initWithWindowScene:main];
    self.holder.frame = CGRectMake(0, 0, 1, 1);
    self.holder.windowLevel = UIWindowLevelNormal + 1; self.holder.userInteractionEnabled = NO; self.holder.backgroundColor = UIColor.clearColor;
    StrataGuestDisplayHolder *controller = [StrataGuestDisplayHolder new];
    controller.view.backgroundColor = UIColor.clearColor;
    self.holder.rootViewController = controller; self.holder.hidden = NO;
    UISceneConfiguration *configuration = [UISceneConfiguration new];
    configuration.delegateClass = StrataGuestDisplayScene.class;
    self.registration = [controller registerSceneAccessory:[UISceneAccessory externalNonInteractiveSceneAccessoryWithConfiguration:configuration]];
    // The display was expected but isn't there any more: give the app the iPhone's screen back.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 6 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ if (!self.window) [self forgetSize]; });
}
/// Makes the app lay itself out for the current size. Not called while the size stays the same.
- (void)sizeChanged {
    UIWindowScene *scene = StrataGuestMainScene();
    if ([scene respondsToSelector:@selector(_computeTraitCollectionAndCoordinateSpaceForcingDelegateCallback:withAction:)])
        [scene _computeTraitCollectionAndCoordinateSpaceForcingDelegateCallback:YES withAction:nil];
    for (UIWindow *window in scene.windows) {
        if (window == self.holder || [window isKindOfClass:StrataPhoneCoverWindow.class]) continue;
        StrataDrawWindow(window, self.scale);
        BOOL full = [self.placed containsObject:window] || !CGAffineTransformIsIdentity(window.transform) || CGPointEqualToPoint(window.frame.origin, CGPointZero);
        if ([window respondsToSelector:@selector(_sceneBoundsDidChange)]) [window _sceneBoundsDidChange];
        if ([window respondsToSelector:@selector(_sceneSettingsSafeAreaInsetsDidChange)]) [window _sceneSettingsSafeAreaInsetsDidChange];
        if (full && window.bounds.size.width >= 200) {
            window.transform = CGAffineTransformIdentity; window.frame = (CGRect){CGPointZero, scene.coordinateSpace.bounds.size};
            [window setNeedsLayout];
        }
    }
}
- (void)forgetSize {
    if (CGSizeEqualToSize(self.size, CGSizeZero)) return;
    self.size = CGSizeZero; self.scale = 0; self.mirrored = nil;
    [NSUserDefaults.lcSharedDefaults removeObjectForKey:@"StrataGuestScreen"];
    [self sizeChanged];
    [self.placed removeAllObjects];
}

- (void)connect:(UIWindowScene *)scene {
    if (self.window) return;
    self.scene = scene;
    StrataUseBestMode(scene.screen, self.resolution);
    __weak typeof(self) weakGuest = self;
    StrataPhoneCover.shared.changed = ^(BOOL covering) { [weakGuest hideSource:covering]; };
    UIViewController *controller = [UIViewController new];
    controller.view.backgroundColor = UIColor.blackColor;
    self.window = [[UIWindow alloc] initWithWindowScene:scene];
    self.window.backgroundColor = UIColor.blackColor;
    self.window.rootViewController = controller; self.window.hidden = NO;
    // Straight in the window, not in the root view: with some games (Unreal Engine) the picture was cut off as wide as the
    // display is high, as if the root view had a portrait shape.
    self.stage = [UIView new]; [self.window addSubview:self.stage];
    self.idleTimer = UIApplication.sharedApplication.idleTimerDisabled; UIApplication.sharedApplication.idleTimerDisabled = YES;
    if (!self.portraitOnly) {
        [StrataGuestMainScene() requestGeometryUpdateWithPreferences:[[UIWindowSceneGeometryPreferencesIOS alloc] initWithInterfaceOrientations:UIInterfaceOrientationMaskLandscape] errorHandler:^(NSError *error) {}];
    }
    [self update];
    // Games replace their window and iOS resets its size on rotation.
    __weak typeof(self) weakSelf = self;
    self.timer = [NSTimer timerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *timer) { [weakSelf update]; }];
    [NSRunLoop.mainRunLoop addTimer:self.timer forMode:NSRunLoopCommonModes];
}
- (void)disconnect {
    [StrataPhoneCover.shared stop];
    [self.timer invalidate]; self.timer = nil;
    [self.portal removeFromSuperview]; self.portal = nil;
    if (self.window) UIApplication.sharedApplication.idleTimerDisabled = self.idleTimer;
    self.window.hidden = YES; self.window = nil;
    [self forgetSize];
}

/// The window the app draws in: its key window, else the frontmost one that fills the screen.
- (UIWindow *)findWindow {
    UIWindowScene *scene = StrataGuestMainScene(); UIWindow *found = nil;
    for (UIWindow *window in scene.windows) {
        if (window.hidden || window.windowLevel != UIWindowLevelNormal || window == self.holder || window.bounds.size.width < 200) continue;
        if (window.isKeyWindow) return window;
        found = window;
    }
    return found;
}
- (void)update {
    UIWindow *source = [self findWindow];
    if (!source || !self.window) return;
    if (self.phoneOff) [StrataPhoneCover.shared followScene:source.windowScene source:source];
    // iOS gives the display's scene the app's shape at first, so the size comes from the screen itself.
    CGRect screen = self.window.windowScene.screen.bounds;
    if (!CGAffineTransformIsIdentity(self.window.transform)) self.window.transform = CGAffineTransformIdentity;
    if (!CGRectEqualToRect(self.window.frame, screen)) self.window.frame = screen;
    if (self.window.subviews.lastObject != self.stage) [self.window bringSubviewToFront:self.stage];
    CGSize phone = StrataPhoneSize(source.windowScene), display = screen.size;
    if (phone.width < 1 || display.width < 1 || display.height < 1) return;
    StrataPhoneCover.shared.phone = phone;
    CGSize size = CGSizeZero; CGFloat pixelScale = 0;
    if (phone.width >= phone.height) {
        StrataDisplayLayout layout = StrataLayoutForDisplay(StrataPixels(self.window.windowScene.screen), UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad, self.zoom, StrataLinesFor(self.window.windowScene.screen, self.resolution));
        size = layout.size; pixelScale = layout.scale;
    }
    if (!CGSizeEqualToSize(size, self.size) || fabs(pixelScale - self.scale) > 0.001) { self.size = size; self.scale = pixelScale; [self sizeChanged]; }
    if (size.width < 1) size = phone;
    // Every full-screen window of the app, so that its alerts and overlays line up. Nothing is touched when it's in place.
    CGFloat scale = MIN(phone.width / size.width, phone.height / size.height);
    CGPoint center = CGPointMake(phone.width / 2, phone.height / 2); CGAffineTransform transform = CGAffineTransformMakeScale(scale, scale);
    for (UIWindow *window in source.windowScene.windows) {
        if (window == self.holder || window.hidden || [window isKindOfClass:StrataPhoneCoverWindow.class]) continue;
        CGSize now = window.bounds.size;
        if (window != source && (fabs(now.width - size.width) > 1 || fabs(now.height - size.height) > 1)) continue;
        if (fabs(now.width - size.width) > 0.5 || fabs(now.height - size.height) > 0.5) window.bounds = (CGRect){CGPointZero, size};
        if (fabs(window.transform.a - scale) > 0.0005 || window.transform.b != 0) window.transform = transform;
        if (fabs(window.center.x - center.x) > 0.5 || fabs(window.center.y - center.y) > 0.5) window.center = center;
        [self.placed addObject:window];
        StrataDrawWindow(window, self.scale);
    }
    if (self.mirrored != source || !self.portal) {
        [self.portal removeFromSuperview]; self.mirrored = source; self.portal = [self portalOf:source];
        if (self.portal) [self.stage addSubview:self.portal];
        [self hideSource:StrataPhoneCover.shared.covering];
        self.stageSize = CGSizeZero;
    }
    [self reportFrom:source];
    if (CGSizeEqualToSize(self.stageSize, size) && CGSizeEqualToSize(self.displaySize, display) && CGSizeEqualToSize(self.portal.bounds.size, size)) return;
    self.stageSize = size; self.displaySize = display;
    CGFloat fit = MIN(display.width / size.width, display.height / size.height);
    self.stage.transform = CGAffineTransformIdentity; self.stage.bounds = (CGRect){CGPointZero, size};
    self.portal.frame = self.stage.bounds;
    self.stage.transform = CGAffineTransformMakeScale(fit, fit);
    self.stage.center = CGPointMake(display.width / 2, display.height / 2);
}
/// The measurements of the last app on a display, in Strata's Documents: sizes only, written when they change.
- (void)reportFrom:(UIWindow *)source {
    UIWindowScene *scene = self.window.windowScene;
    NSMutableString *text = [NSMutableString stringWithFormat:@"%@\nDisplay %@ pixels %@, scene %@, turned %ld, window %@, root %@\nPicture %@ of %@, portal %@\nApp told %@ at %.4f, scene %@, turned %ld\n",
        NSBundle.mainBundle.bundleIdentifier, NSStringFromCGRect(scene.screen.bounds), NSStringFromCGSize(StrataPixels(scene.screen)), NSStringFromCGRect(scene.coordinateSpace.bounds), (long)scene.effectiveGeometry.interfaceOrientation,
        NSStringFromCGRect(self.window.frame), NSStringFromCGRect(self.window.rootViewController.view.frame), NSStringFromCGRect(self.stage.frame), NSStringFromCGRect(self.stage.bounds), NSStringFromCGRect(self.portal.frame),
        NSStringFromCGSize(self.size), self.scale, NSStringFromCGRect(source.windowScene.coordinateSpace.bounds), (long)source.windowScene.effectiveGeometry.interfaceOrientation];
    UIView *view = source;
    for (int depth = 0; view && depth < 8; depth++) {
        [text appendFormat:@"  %@ %@ of %@%@\n", view.class, NSStringFromCGRect(view.frame), NSStringFromCGRect(view.bounds), view.clipsToBounds ? @" clips" : @""];
        UIView *next = nil; // the largest view inside
        for (UIView *inner in view.subviews) if (!inner.hidden && inner.bounds.size.width * inner.bounds.size.height >= next.bounds.size.width * next.bounds.size.height) next = inner;
        view = next;
    }
    static NSString *last; const char *home = getenv("LC_HOME_PATH");
    if (!home || [text isEqualToString:last]) return;
    last = text;
    [text writeToFile:[@(home) stringByAppendingPathComponent:@"Documents/External Display.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
}
/// While the iPhone's screen is black, the picture is drawn for the display only.
- (void)hideSource:(BOOL)hide {
    if ([self.portal respondsToSelector:NSSelectorFromString(@"setHidesSourceView:")]) [self.portal setValue:@(hide) forKey:@"hidesSourceView"];
}
- (UIView *)portalOf:(UIView *)source {
    UIView *view = [[NSClassFromString(@"_UIPortalView") alloc] initWithFrame:source.bounds];
    NSDictionary *values = @{@"sourceView": source, @"matchesPosition": @NO, @"matchesTransform": @NO, @"matchesAlpha": @NO, @"hidesSourceView": @NO, @"allowsBackdropGroups": @YES};
    [values enumerateKeysAndObjectsUsingBlock:^(NSString *key, id value, BOOL *stop) {
        NSString *setter = [NSString stringWithFormat:@"set%@%@:", [key substringToIndex:1].uppercaseString, [key substringFromIndex:1]];
        if ([view respondsToSelector:NSSelectorFromString(setter)]) [view setValue:value forKey:key];
    }];
    if ([view.layer respondsToSelector:NSSelectorFromString(@"setCrossDisplay:")]) [view.layer setValue:@YES forKey:@"crossDisplay"];
    view.userInteractionEnabled = NO;
    return view;
}
@end

@implementation StrataGuestDisplayScene
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options {
    if ([scene isKindOfClass:UIWindowScene.class]) [StrataGuestDisplay.shared connect:(UIWindowScene *)scene];
}
@end

CGSize StrataGuestDisplaySize(void) {
    if (@available(iOS 27.0, *)) return StrataGuestDisplay.shared.size;
    return CGSizeZero;
}

CGFloat StrataGuestDisplayScale(void) {
    if (@available(iOS 27.0, *)) return StrataGuestDisplay.shared.size.width > 1 ? StrataGuestDisplay.shared.scale : 0;
    return 0;
}

BOOL StrataGuestDisplayInstall(void) {
    if (@available(iOS 27.0, *)) {
        NSUserDefaults *defaults = NSUserDefaults.lcSharedDefaults;
        id enabled = [defaults objectForKey:@"StrataExternalDisplay"];
        // The standard way: the app takes Strata's place, with all of the memory, and looks after the display itself.
        // Beside Strata is a choice; Strata looks after the display then.
        if ([defaults boolForKey:@"StrataExternalBeside"] || (enabled && ![enabled boolValue]) || !NSClassFromString(@"_UIPortalView") || !StrataHookScene()) return NO;
        StrataGuestDisplay *display = StrataGuestDisplay.shared;
        id off = [defaults objectForKey:@"StrataPhoneScreenOff"]; display.phoneOff = !off || [off boolValue];
        NSString *zoom = [defaults stringForKey:@"StrataExternalZoom"];
        display.zoom = [zoom isEqualToString:@"larger"] ? 0 : [zoom isEqualToString:@"more"] ? 2 : 1;
        display.resolution = [defaults stringForKey:@"StrataExternalResolution"];
        NSArray *orientations = [NSBundle.mainBundle objectForInfoDictionaryKey:@"UISupportedInterfaceOrientations"];
        display.portraitOnly = orientations.count && ![[orientations componentsJoinedByString:@" "] containsString:@"Landscape"];
        NSArray *size = [defaults arrayForKey:@"StrataGuestScreen"];
        if (!display.portraitOnly && size.count == 3 && [size[0] doubleValue] >= 200 && [size[1] doubleValue] >= 200) { display.size = CGSizeMake([size[0] doubleValue], [size[1] doubleValue]); display.scale = [size[2] doubleValue]; }
        // Apps that iOS treats as made for an earlier version are given the display without asking for it.
        // A game that shows something there itself keeps it.
        [NSNotificationCenter.defaultCenter addObserverForName:UISceneWillConnectNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            UIWindowScene *scene = note.object;
            if (![scene isKindOfClass:UIWindowScene.class] || ![scene.session.role containsString:@"External"]) return;
            dispatch_async(dispatch_get_main_queue(), ^{ if (!display.window && !scene.windows.count) [display connect:scene]; });
        }];
        [NSNotificationCenter.defaultCenter addObserverForName:UISceneDidDisconnectNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            if (display.window && note.object == display.scene) [display disconnect];
        }];
        // Once the app has its own window.
        __block id token = [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            [display registerDisplay];
            if (display.registration && token) { [NSNotificationCenter.defaultCenter removeObserver:token]; token = nil; }
        }];
        return YES;
    }
    return NO;
}
