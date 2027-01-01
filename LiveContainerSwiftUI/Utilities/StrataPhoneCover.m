#import "StrataPhoneCover.h"
#import <UIKit/UIGestureRecognizerSubclass.h>
#import <objc/runtime.h>
@import QuartzCore;

static NSString *const StrataTouchNotice = @"com.strata.display.touched";
static const NSTimeInterval StrataCoverFirst = 1.5, StrataCoverIdle = 10;

CGSize StrataPixels(UIScreen *screen) {
    CGSize size = screen.nativeBounds.size;
    return size.width > 1 && size.height > 1 ? size : CGSizeMake(screen.bounds.size.width * screen.scale, screen.bounds.size.height * screen.scale);
}
static BOOL StrataIsAirPlay(UIScreen *screen) {
    id identity = [screen respondsToSelector:NSSelectorFromString(@"displayIdentity")] ? [screen valueForKey:@"displayIdentity"] : nil;
    return [identity respondsToSelector:NSSelectorFromString(@"isAirPlayDisplay")] && [[identity valueForKey:@"isAirPlayDisplay"] boolValue];
}
CGFloat StrataShareFor(NSString *choice) {
    // "native" and "fullhd" are from 5.0.
    if ([choice isEqualToString:@"native"]) return 1;
    double percent = choice.doubleValue;
    return percent >= 20 && percent <= 100 ? percent / 100 : 0;
}
// A mode of another shape would leave black bars.
static BOOL StrataSameShape(CGSize a, CGSize b) { return a.height < 1 || b.height < 1 || fabs(a.width / a.height - b.width / b.height) <= 0.02; }
static CGFloat StrataLineCount(CGSize size) { return MIN(size.width, size.height); }
CGSize StrataFullPixels(UIScreen *screen) {
    CGSize full = StrataPixels(screen), usual = (screen.preferredMode ?: screen.currentMode).size;
    if (screen == UIScreen.mainScreen) return full;
    for (UIScreenMode *mode in screen.availableModes) if (StrataSameShape(mode.size, usual) && StrataLineCount(mode.size) > StrataLineCount(full)) full = mode.size;
    return full;
}
CGFloat StrataLinesFor(UIScreen *screen, NSString *choice) {
    CGFloat share = StrataShareFor(choice);
    CGSize size = share > 0 ? StrataFullPixels(screen) : StrataPixels(screen);
    if (share > 0) return round(StrataLineCount(size) * share);
    if (!StrataIsAirPlay(screen) || size.width < 1 || size.height < 1) return 0;
    return round(sqrt(3200000 * MIN(size.width, size.height) / MAX(size.width, size.height)));
}
void StrataUseBestMode(UIScreen *screen, NSString *choice) {
    if (screen == UIScreen.mainScreen) return;
    CGSize usual = (screen.preferredMode ?: screen.currentMode).size;
    // Chosen: the smallest mode that still shows every pixel drawn. Automatic: the largest, or over AirPlay the largest that isn't too much.
    BOOL chosen = StrataShareFor(choice) > 0; CGFloat lines = StrataLinesFor(screen, choice);
    UIScreenMode *best = nil;
    for (UIScreenMode *mode in screen.availableModes) {
        CGFloat now = StrataLineCount(mode.size), before = StrataLineCount(best.size);
        if (!StrataSameShape(mode.size, usual) || (chosen ? now < lines : lines > 0 && now > lines)) continue;
        if (!best || (chosen ? now < before : now > before) || (now == before && mode == screen.preferredMode)) best = mode;
    }
    if (best && !CGSizeEqualToSize(best.size, screen.currentMode.size)) screen.currentMode = best;
    if (screen.overscanCompensation != UIScreenOverscanCompensationNone) screen.overscanCompensation = UIScreenOverscanCompensationNone;
}

// Views already there keep the scale they were made with. What a game draws itself is left to the game.
static void StrataRescale(CALayer *layer, CGFloat from, CGFloat to) {
    if (![layer isKindOfClass:CAMetalLayer.class] && ![NSStringFromClass(layer.class) isEqualToString:@"CAEAGLLayer"] && fabs(layer.contentsScale - from) < 0.001) {
        layer.contentsScale = to;
        if (layer.delegate) [layer setNeedsDisplay];
    }
    for (CALayer *inner in layer.sublayers.copy) StrataRescale(inner, from, to);
}
void StrataDrawWindow(UIWindow *window, CGFloat scale) {
    if (@available(iOS 17.0, *)) {
        static char key;
        CGFloat before = [objc_getAssociatedObject(window, &key) doubleValue];
        if (fabs(before - scale) < 0.001) return;
        CGFloat from = window.traitCollection.displayScale;
        objc_setAssociatedObject(window, &key, @(scale), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (scale > 0) window.traitOverrides.displayScale = scale; else [window.traitOverrides removeTrait:UITraitDisplayScale.class];
        CGFloat to = scale > 0 ? scale : window.screen.scale;
        if (fabs(from - to) > 0.001) StrataRescale(window.layer, from, to);
    }
}

@implementation StrataTouchObserver
+ (void)observeAllWindows {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void (^add)(UIWindow *) = ^(UIWindow *window) {
            if (![window isKindOfClass:UIWindow.class] || [window isKindOfClass:StrataPhoneCoverWindow.class]) return;
            for (UIGestureRecognizer *known in window.gestureRecognizers) if ([known isKindOfClass:StrataTouchObserver.class]) return;
            StrataTouchObserver *observer = [[StrataTouchObserver alloc] initWithTarget:nil action:nil];
            observer.cancelsTouchesInView = NO; observer.delaysTouchesBegan = NO; observer.delaysTouchesEnded = NO;
            [window addGestureRecognizer:observer];
        };
        [NSNotificationCenter.defaultCenter addObserverForName:UIWindowDidBecomeVisibleNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) { add(note.object); }];
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) if ([scene isKindOfClass:UIWindowScene.class]) for (UIWindow *window in ((UIWindowScene *)scene).windows) add(window);
    });
}
- (void)used {
    static CFTimeInterval last;
    CFTimeInterval now = CACurrentMediaTime();
    if (now - last < 2) return;
    last = now;
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), (__bridge CFStringRef)StrataTouchNotice, NULL, NULL, YES);
}
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event { [self used]; }
- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event { [self used]; }
- (void)finish:(UIEvent *)event {
    [self used];
    for (UITouch *touch in [event touchesForGestureRecognizer:self]) if (touch.phase != UITouchPhaseEnded && touch.phase != UITouchPhaseCancelled) return;
    self.state = UIGestureRecognizerStateFailed;
}
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event { [self finish:event]; }
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event { [self finish:event]; }
- (BOOL)canPreventGestureRecognizer:(UIGestureRecognizer *)other { return NO; }
- (BOOL)canBePreventedByGestureRecognizer:(UIGestureRecognizer *)other { return NO; }
@end

@interface StrataPhoneCover ()
@property(nonatomic, nullable) StrataPhoneCoverWindow *window;
@property(nonatomic) UILabel *label;
@property(nonatomic) UIButton *show;
@property(nonatomic) CFTimeInterval lit;
@property(nonatomic) BOOL steering;
@property(nonatomic, weak) UIWindow *source;
@property(nonatomic, weak) UIWindowScene *scene;
@property(nonatomic) CFTimeInterval due;
@property(nonatomic) BOOL explained, typing;
@property(nonatomic, nullable) NSTimer *timer;
- (void)used;
- (void)wake;
@end

@interface StrataPhoneCoverController : UIViewController
@end
@implementation StrataPhoneCoverController
// The topmost window decides about rotation, so it passes on what the app itself wants.
- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    UIViewController *top = StrataPhoneCover.shared.source.rootViewController;
    while (top.presentedViewController && !top.presentedViewController.isBeingDismissed) top = top.presentedViewController;
    return top ? top.supportedInterfaceOrientations : UIInterfaceOrientationMaskAll;
}
- (BOOL)prefersStatusBarHidden { return YES; }
- (BOOL)prefersHomeIndicatorAutoHidden { return YES; }
@end

@implementation StrataPhoneCoverWindow
- (BOOL)canBecomeKeyWindow { return NO; }
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event { if (!StrataPhoneCover.shared.steering) [StrataPhoneCover.shared wake]; }
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (self.hidden) return nil;
    UIButton *show = StrataPhoneCover.shared.show;
    return !show.hidden && show.alpha > 0.1 && CGRectContainsPoint(CGRectInset(show.bounds, -16, -16), [show convertPoint:point fromView:self]) ? show : self;
}
@end

static void StrataTouched(CFNotificationCenterRef center, void *observer, CFNotificationName name, const void *object, CFDictionaryRef info) {
    dispatch_async(dispatch_get_main_queue(), ^{ [StrataPhoneCover.shared used]; });
}

@implementation StrataPhoneCover
+ (instancetype)shared { static StrataPhoneCover *shared; static dispatch_once_t once; dispatch_once(&once, ^{ shared = [self new]; }); return shared; }
- (instancetype)init {
    if ((self = [super init])) {
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), (__bridge const void *)self, StrataTouched, (__bridge CFStringRef)StrataTouchNotice, NULL, CFNotificationSuspensionBehaviorDrop);
        __weak typeof(self) weakSelf = self;
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        [center addObserverForName:UIKeyboardDidShowNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) { weakSelf.typing = YES; [weakSelf wake]; }];
        [center addObserverForName:UIKeyboardDidHideNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) { weakSelf.typing = NO; [weakSelf used]; }];
    }
    return self;
}
- (BOOL)covering { return self.window && !self.window.hidden; }
- (void)followScene:(UIWindowScene *)scene source:(UIWindow *)source {
    self.source = source; self.scene = scene;
    if (self.timer) return;
    [StrataTouchObserver observeAllWindows];
    self.explained = NO; self.due = CACurrentMediaTime() + StrataCoverFirst;
    __weak typeof(self) weakSelf = self;
    self.timer = [NSTimer timerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *timer) { [weakSelf tick]; }];
    [NSRunLoop.mainRunLoop addTimer:self.timer forMode:NSRunLoopCommonModes];
}
- (void)stop {
    if (self.covering && self.changed) self.changed(NO);
    [self.timer invalidate]; self.timer = nil;
    self.window.hidden = YES; self.window = nil;
}
- (void)used { self.due = CACurrentMediaTime() + StrataCoverIdle; }
- (void)wake {
    [self used];
    if (self.covering && self.changed) self.changed(NO);
    self.window.hidden = YES;
}
- (void)tick {
    if (self.covering) {
        BOOL steering = [self canSteer];
        if (steering != self.steering) { self.steering = steering; [self describe]; [self light:YES for:steering ? 10 : 5]; }
        [self place];
        if (self.lit && CACurrentMediaTime() > self.lit) {
            self.lit = 0;
            [UIView animateWithDuration:0.6 delay:0 options:UIViewAnimationOptionAllowUserInteraction animations:^{ self.label.alpha = self.show.alpha = 0; } completion:nil];
        }
        return;
    }
    if (self.typing || CACurrentMediaTime() < self.due || !self.scene || self.scene.activationState != UISceneActivationStateForegroundActive) return;
    if (!self.window || self.window.windowScene != self.scene) {
        self.window = [[StrataPhoneCoverWindow alloc] initWithWindowScene:self.scene];
        self.window.windowLevel = UIWindowLevelAlert + 1000;
        self.window.accessibilityIdentifier = @"strata.phoneCover";
        StrataPhoneCoverController *controller = [StrataPhoneCoverController new];
        controller.view.backgroundColor = UIColor.blackColor;
        self.label = [UILabel new];
        self.label.numberOfLines = 0; self.label.textAlignment = NSTextAlignmentCenter;
        self.label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote]; self.label.textColor = [UIColor colorWithWhite:0.4 alpha:1];
        [controller.view addSubview:self.label];
        self.show = [UIButton buttonWithType:UIButtonTypeSystem];
        [self.show setTitle:@"Show the Picture Here" forState:UIControlStateNormal];
        self.show.tintColor = [UIColor colorWithWhite:0.55 alpha:1]; self.show.accessibilityIdentifier = @"strata.phoneCover.show";
        [self.show addTarget:self action:@selector(wake) forControlEvents:UIControlEventTouchUpInside];
        [controller.view addSubview:self.show];
        self.window.rootViewController = controller;
        [self addGestures];
    }
    self.window.hidden = NO;
    if (self.changed) self.changed(YES);
    self.steering = [self canSteer]; [self describe];
    [self place];
    [self light:!self.explained || self.steering for:self.steering ? 10 : 5];
    self.explained = YES;
}

// MARK: Touchpad

- (BOOL)canSteer { return self.pad && self.pad(StrataPadAsk); }
- (void)describe {
    self.label.text = self.steering ? @"Swipe to move · Tap to open\nHold for options · Tap with two fingers to go back" : @"The picture is on your display.\nTap to see it here too.";
    self.show.hidden = !self.steering;
    self.window.isAccessibilityElement = !self.steering;
    self.window.accessibilityLabel = self.steering ? nil : @"Screen off. The picture is on your display. Tap to see it here too.";
}
/// Shows the text for a while. The rest of the time the screen is really black.
- (void)light:(BOOL)on for:(NSTimeInterval)seconds {
    self.lit = on ? CACurrentMediaTime() + seconds : 0;
    [self.label.layer removeAllAnimations]; [self.show.layer removeAllAnimations];
    self.label.alpha = self.show.alpha = on ? 1 : 0;
}
- (void)addGestures {
    for (NSNumber *way in @[@(UISwipeGestureRecognizerDirectionLeft), @(UISwipeGestureRecognizerDirectionRight), @(UISwipeGestureRecognizerDirectionUp), @(UISwipeGestureRecognizerDirectionDown)]) {
        UISwipeGestureRecognizer *swipe = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(swiped:)];
        swipe.direction = way.unsignedIntegerValue; [self.window addGestureRecognizer:swipe];
    }
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tapped:)], *two = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tappedWithTwo)];
    two.numberOfTouchesRequired = 2;
    UILongPressGestureRecognizer *hold = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(held:)];
    for (UIGestureRecognizer *one in @[tap, two, hold]) [self.window addGestureRecognizer:one];
}
- (void)steer:(StrataPad)command {
    if (!self.steering) return;
    if (self.lit) self.lit = CACurrentMediaTime() + 10;
    self.pad(command);
}
- (void)swiped:(UISwipeGestureRecognizer *)swipe {
    switch (swipe.direction) {
        case UISwipeGestureRecognizerDirectionLeft: [self steer:StrataPadLeft]; break;
        case UISwipeGestureRecognizerDirectionRight: [self steer:StrataPadRight]; break;
        case UISwipeGestureRecognizerDirectionUp: [self steer:StrataPadUp]; break;
        default: [self steer:StrataPadDown];
    }
}
/// When the text is gone, a tap only brings it back, so that picking the phone up opens nothing.
- (void)tapped:(UITapGestureRecognizer *)tap {
    CGPoint point = [tap locationInView:self.show];
    if (!self.steering || (self.lit && CGRectContainsPoint(CGRectInset(self.show.bounds, -16, -16), point))) return;
    if (!self.lit) { [self light:YES for:10]; return; }
    [self steer:StrataPadConfirm];
}
- (void)tappedWithTwo { [self steer:StrataPadBack]; }
- (void)held:(UILongPressGestureRecognizer *)hold { if (hold.state == UIGestureRecognizerStateBegan) [self steer:StrataPadOptions]; }
/// Larger than any iPhone or iPad, because a game may have been told another screen size.
- (void)place {
    CGRect screen = self.window.screen.bounds; CGFloat side = 3000;
    CGSize scene = self.scene.effectiveGeometry.coordinateSpace.bounds.size;
    if (scene.width < 1) scene = screen.size;
    if (self.phone.width > 1) scene = self.phone;
    CGRect frame = CGRectMake(-side / 2, -side / 2, side * 2, side * 2);
    if (!CGRectEqualToRect(self.window.frame, frame)) self.window.frame = frame;
    CGSize size = [self.label sizeThatFits:CGSizeMake(340, 200)];
    CGPoint middle = [self.window convertPoint:CGPointMake(scene.width / 2, scene.height / 2) fromWindow:nil];
    self.label.bounds = (CGRect){CGPointZero, size}; self.label.center = middle;
    CGSize button = [self.show sizeThatFits:CGSizeMake(280, 60)];
    self.show.bounds = (CGRect){CGPointZero, button};
    self.show.center = [self.window convertPoint:CGPointMake(scene.width / 2, scene.height - 40) fromWindow:nil];
}
@end
