#import "DecoratedAppSceneViewController.h"
#import "ResizeHandleView.h"
#import "LiveContainerSwiftUI-Swift.h"
#import "AppSceneViewController.h"
#import "UIKitPrivate+MultitaskSupport.h"
#import "PiPManager.h"
#import "VirtualWindowsHostView.h"
#import "../../LiveContainer/Localization.h"
#import "utils.h"

static BOOL StrataExternalDisplayActive(void) { return [StrataDisplayState active]; }

@interface DecoratedAppSceneViewController() {
    NSDate *_strataOpened;
    BOOL _strataStartFailed;
}
@property(nonatomic) NSArray* activatedVerticalConstraints;
@property(nonatomic) NSString* dataUUID;
@property(nonatomic) int pid;
@property(nonatomic) CGRect originalFrame;
@property(nonatomic) UIBarButtonItem *maximizeButton;
@property(nonatomic) bool isAppTerminationRequested;
@property(nonatomic) UIInterfaceOrientationMask guestOrientationMask;
@property(nonatomic) CGSize strataSizeBeforeSnap;
@property(nonatomic, weak) UIView *strataSnapPreview;
@property(nonatomic, readonly) BOOL strataBigScreen;
- (CGRect)strataWindowArea;
- (void)strataSnap:(NSInteger)side;
@end

@implementation DecoratedAppSceneViewController
- (instancetype)initWindowName:(NSString*)windowName bundleId:(NSString*)bundleId dataUUID:(NSString*)dataUUID rootVC:(UIViewController*)rootVC {
    return [self initWindowName:windowName bundleId:bundleId dataUUID:dataUUID rootVC:rootVC fullScreen:NO];
}
- (instancetype)initWindowName:(NSString*)windowName bundleId:(NSString*)bundleId dataUUID:(NSString*)dataUUID rootVC:(UIViewController*)rootVC fullScreen:(BOOL)fullScreen {
    return [self initWindowName:windowName bundleId:bundleId dataUUID:dataUUID rootVC:rootVC fullScreen:fullScreen jitToken:nil];
}
- (instancetype)initWindowName:(NSString*)windowName bundleId:(NSString*)bundleId dataUUID:(NSString*)dataUUID rootVC:(UIViewController*)rootVC fullScreen:(BOOL)fullScreen jitToken:(NSString*)jitToken {
    self = [super initWithNibName:nil bundle:nil];
    self.view = [[UIStackView alloc] initWithFrame:self.view.frame];
    [MultitaskDockManager.shared.windowHostingView addSubview:self.view];
    [rootVC addChildViewController:self];
    
    _dataUUID = dataUUID;
    _scaleRatio = 1.0;
    _immersiveRequested = fullScreen;
    _guestOrientationMask = UIInterfaceOrientationMaskAllButUpsideDown;
    if (fullScreen) {
        BOOL shared = NO;
        NSBundle *guestBundle = [LCSharedUtils findBundleWithBundleId:bundleId isSharedAppOut:&shared];
        NSArray *orientations = [guestBundle objectForInfoDictionaryKey:UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad ? @"UISupportedInterfaceOrientations~ipad" : @"UISupportedInterfaceOrientations"];
        if (!orientations) orientations = [guestBundle objectForInfoDictionaryKey:@"UISupportedInterfaceOrientations"];
        UIInterfaceOrientationMask mask = 0;
        for (NSString *orientation in orientations) {
            if ([orientation isEqual:@"UIInterfaceOrientationPortrait"]) mask |= UIInterfaceOrientationMaskPortrait;
            if ([orientation isEqual:@"UIInterfaceOrientationLandscapeLeft"]) mask |= UIInterfaceOrientationMaskLandscapeLeft;
            if ([orientation isEqual:@"UIInterfaceOrientationLandscapeRight"]) mask |= UIInterfaceOrientationMaskLandscapeRight;
            if ([orientation isEqual:@"UIInterfaceOrientationPortraitUpsideDown"]) mask |= UIInterfaceOrientationMaskPortraitUpsideDown;
        }
        if (mask) _guestOrientationMask = mask;
    }
    _isMaximized = fullScreen || [NSUserDefaults.lcUserDefaults boolForKey:@"LCLaunchMultitaskMaximized"];
    _appSceneVC = [[AppSceneViewController alloc] initWithBundleId:bundleId dataUUID:dataUUID delegate:self jitToken:jitToken];
    if (!_appSceneVC) {
        [self.view removeFromSuperview];
        [self removeFromParentViewController];
        return self;
    }
    self.title = windowName;
    [self setupDecoratedView];
    
    [MultitaskDockManager.shared addRunningApp:windowName appUUID:dataUUID view:self.view];
    
    NSArray *menuItems = @[
        [UIAction actionWithTitle:@"lc.multitask.copyPid".loc image:[UIImage systemImageNamed:@"doc.on.doc"] identifier:nil handler:^(UIAction * _Nonnull action) {
            UIPasteboard.generalPasteboard.string = @(self.appSceneVC.pid).stringValue;
        }],
        [UIAction actionWithTitle:@"lc.multitask.enablePip".loc image:[UIImage systemImageNamed:@"pip.enter"] identifier:nil handler:^(UIAction * _Nonnull action) {
            if ([PiPManager.shared isPiPWithVC:self.appSceneVC]) {
                [PiPManager.shared stopPiP];
            } else {
                [PiPManager.shared startPiPWithVC:self.appSceneVC];
            }
        }],
        [UICustomViewMenuElement elementWithViewProvider:^UIView *(UICustomViewMenuElement *element) {
            return [self scaleSliderViewWithTitle:@"lc.multitask.scale".loc min:0.5 max:2.0 value:self.scaleRatio stepInterval:0.01];
        }]
    ];
    

    __weak typeof(self) weakSelf = self;
    [self.navigationItem setTitleMenuProvider:^UIMenu *(NSArray<UIMenuElement *> *suggestedActions){
        if(!weakSelf.appSceneVC.isAppRunning) {
            return [UIMenu menuWithTitle:NSLocalizedString(@"lc.multitaskAppWindow.appTerminated", nil) children:@[]];
        } else {
            NSString *pidText = [NSString stringWithFormat:@"PID: %d", weakSelf.pid];
            if (!weakSelf.strataBigScreen) return [UIMenu menuWithTitle:pidText children:menuItems];
            NSArray *sides = @[
                [UIAction actionWithTitle:@"Left Half" image:[UIImage systemImageNamed:@"rectangle.lefthalf.filled"] identifier:nil handler:^(UIAction *action) { [weakSelf strataSnap:1]; }],
                [UIAction actionWithTitle:@"Right Half" image:[UIImage systemImageNamed:@"rectangle.righthalf.filled"] identifier:nil handler:^(UIAction *action) { [weakSelf strataSnap:2]; }]
            ];
            UIMenu *arrange = [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:sides];
            return [UIMenu menuWithTitle:pidText children:[@[arrange] arrayByAddingObjectsFromArray:menuItems]];
        }
    }];
    
    UIImage *minimizeImage = [UIImage systemImageNamed:@"minus.circle"];
    UIImageConfiguration *minimizeConfig = [UIImageSymbolConfiguration configurationWithPointSize:16.0 weight:UIImageSymbolWeightMedium];
    minimizeImage = [minimizeImage imageWithConfiguration:minimizeConfig];
    UIBarButtonItem *minimizeButton = [[UIBarButtonItem alloc] initWithImage:minimizeImage style:UIBarButtonItemStylePlain target:self action:@selector(minimizeWindow)];
    minimizeButton.tintColor = [UIColor systemYellowColor];
    
    NSString *maximizeImageName = _isMaximized ? @"arrow.down.right.and.arrow.up.left.circle" : @"arrow.up.left.and.arrow.down.right.circle";
    UIImage *maximizeImage = [UIImage systemImageNamed:maximizeImageName];
    UIImageConfiguration *maximizeConfig = [UIImageSymbolConfiguration configurationWithPointSize:16.0 weight:UIImageSymbolWeightMedium];
    maximizeImage = [maximizeImage imageWithConfiguration:maximizeConfig];
    self.maximizeButton = [[UIBarButtonItem alloc] initWithImage:maximizeImage style:UIBarButtonItemStylePlain target:self action:@selector(maximizeWindow)];
    self.maximizeButton.tintColor = [UIColor systemGreenColor];
    
    UIImage *closeImage = [UIImage systemImageNamed:@"xmark.circle"];
    UIImageConfiguration *closeConfig = [UIImageSymbolConfiguration configurationWithPointSize:16.0 weight:UIImageSymbolWeightMedium];
    closeImage = [closeImage imageWithConfiguration:closeConfig];
    UIBarButtonItem *closeButton = [[UIBarButtonItem alloc] initWithImage:closeImage style:UIBarButtonItemStylePlain target:self action:@selector(closeWindow)];
    closeButton.tintColor = [UIColor systemRedColor];
    
    NSArray *barButtonItems = @[closeButton, self.maximizeButton, minimizeButton];
    if([NSUserDefaults.lcSharedDefaults boolForKey:@"LCMultitaskBottomWindowBar"]) {
        // resize handle overlaps the close button, so put the buttons on the left
        self.navigationItem.leftBarButtonItems = barButtonItems;
    } else {
        self.navigationItem.rightBarButtonItems = barButtonItems;
    }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self adjustNavigationBarButtonSpacingWithNegativeSpacing:-8.0 rightMargin:-4.0];
    });

    return self;
}


/// On a connected display apps use landscape like the display, unless they only support portrait.
- (UIInterfaceOrientationMask)strataOrientationMask {
    UIInterfaceOrientationMask landscape = self.guestOrientationMask & UIInterfaceOrientationMaskLandscape;
    return StrataExternalDisplayActive() && landscape ? landscape : self.guestOrientationMask;
}
- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return self.immersivePresented ? [self strataOrientationMask] : UIInterfaceOrientationMaskAllButUpsideDown;
}
- (BOOL)prefersStatusBarHidden { return self.immersivePresented; }
- (BOOL)prefersHomeIndicatorAutoHidden { return self.immersivePresented; }
- (void)presentImmersiveFrom:(UIViewController *)presenter {
    if (!self.immersiveRequested || self.immersivePresented || !self.appSceneVC.isAppRunning) return;
    // Switching from another full-screen app: iOS won't present over it, so keep its last frame on screen,
    // step it aside, then grow this app in over that frame (no flash, no failed switch).
    UIViewController *current = presenter.presentedViewController;
    if ([current isKindOfClass:DecoratedAppSceneViewController.class] && current != self) {
        UIWindow *window = presenter.view.window;
        UIView *cover = [current.view snapshotViewAfterScreenUpdates:NO];
        if (cover && window) { cover.frame = window.bounds; [window addSubview:cover]; }
        __weak typeof(self) weakSelf = self;
        [(DecoratedAppSceneViewController *)current dismissImmersiveAnimated:NO completion:^{
            [weakSelf presentImmersiveFrom:presenter];
            [UIView animateWithDuration:0.25 delay:0.12 options:0 animations:^{ cover.alpha = 0; } completion:^(BOOL f) { [cover removeFromSuperview]; }];
        }];
        return;
    }
    self.immersivePresented = YES;
    [self willMoveToParentViewController:nil];
    [self.view removeFromSuperview];
    [self removeFromParentViewController];
    self.view.transform = CGAffineTransformIdentity;
    self.view.layer.cornerRadius = 0;
    self.view.layer.borderWidth = 0;
    self.view.hidden = NO;
    self.view.alpha = 1;
    self.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.modalPresentationStyle = UIModalPresentationFullScreen;
    MultitaskDockManager.shared.immersiveGuestActive = YES;
    [NSNotificationCenter.defaultCenter postNotificationName:@"LiveBoardPauseController" object:nil];
    [self updateVerticalConstraints];
    // iOS-style open: the app grows into place instead of popping on screen.
    BOOL animate = !UIAccessibilityIsReduceMotionEnabled();
    if (animate) { self.view.transform = CGAffineTransformMakeScale(0.84, 0.84); self.view.alpha = 0; self.view.layer.cornerRadius = 44; self.view.clipsToBounds = YES; }
    [presenter presentViewController:self animated:NO completion:^{
        if (animate) {
            [UIView animateWithDuration:0.38 delay:0 usingSpringWithDamping:0.88 initialSpringVelocity:0 options:UIViewAnimationOptionAllowUserInteraction animations:^{
                self.view.transform = CGAffineTransformIdentity; self.view.alpha = 1; self.view.layer.cornerRadius = 0;
            } completion:^(BOOL f) { self.view.clipsToBounds = NO; }];
        }
        [self setNeedsStatusBarAppearanceUpdate];
        [self setNeedsUpdateOfHomeIndicatorAutoHidden];
        [self setNeedsUpdateOfSupportedInterfaceOrientations];
        [self.view.window.windowScene requestGeometryUpdateWithPreferences:[[UIWindowSceneGeometryPreferencesIOS alloc] initWithInterfaceOrientations:[self strataOrientationMask]] errorHandler:^(NSError *error) {}];
        [self.appSceneVC updateFrameWithSettingsBlock:nil];
    }];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (self.immersivePresented) {
        self.resizeHandle.hidden = YES;
        [self.appSceneVC updateFrameWithSettingsBlock:^(UIMutableApplicationSceneSettings *settings) {
            settings.peripheryInsets = self.view.safeAreaInsets;
            settings.safeAreaInsetsPortrait = LCUIEdgeInsetsRotateToOrientation(self.view.safeAreaInsets, self.view.window.windowScene.interfaceOrientation);
        }];
    }
}

- (void)setupDecoratedView {
    CGFloat navBarHeight = 44;
    BOOL isLandscape = UIInterfaceOrientationIsLandscape(UIApp.statusBarOrientation);
    CGRect frame = CGRectMake(0, 0, isLandscape ? 480 : 320, (isLandscape ? 320 : 480) + navBarHeight);
    CGPoint rootViewCenter = self.view.superview.center;
    if (self.strataBigScreen) {
        // iPad and external displays: a useful size right away, each new window a little lower than the last.
        CGRect area = [self strataWindowArea];
        frame.size = CGSizeMake(MAX(380, floor(area.size.width * 0.46)), MAX(300, floor(area.size.height * 0.72)));
        static int count = 0; CGFloat step = (count++ % 5 - 2) * 26;
        rootViewCenter = CGPointMake(CGRectGetMidX(area) + step, CGRectGetMidY(area) + step);
    }
    frame.origin = CGPointMake(rootViewCenter.x - frame.size.width / 2, rootViewCenter.y - frame.size.height / 2);
    
    if(_isMaximized) {
        CGRect maxFrame = UIEdgeInsetsInsetRect(self.view.window.bounds, self.view.window.safeAreaInsets);
        // save origin as normalized coordinates
        frame.origin.x /= maxFrame.size.width;
        frame.origin.y /= maxFrame.size.height;
        self.originalFrame = frame;
    } else {
        self.view.frame = frame;
    }
    
    // Navigation bar
    UINavigationBar *navigationBar = [[UINavigationBar alloc] initWithFrame:CGRectMake(0, 0, self.view.frame.size.width, navBarHeight)];
    navigationBar.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    UINavigationItem *navigationItem = [[UINavigationItem alloc] initWithTitle:self.title];
    navigationBar.items = @[navigationItem];
    
    self.view.axis = UILayoutConstraintAxisVertical;
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.view.layer.cornerRadius = 10;
    self.view.layer.masksToBounds = YES;

    self.navigationBar = navigationBar;
    self.navigationItem = navigationBar.items.firstObject;
    if (!self.navigationBar.superview) {
        [self.view addArrangedSubview:self.navigationBar];
    }
    
    CGRect contentFrame = CGRectMake(0, 0, self.view.frame.size.width, self.view.frame.size.height - navBarHeight);
    UIView *fixedPositionContentView = [[UIView alloc] initWithFrame:contentFrame];
    self.contentView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    if([NSUserDefaults.lcSharedDefaults boolForKey:@"LCMultitaskBottomWindowBar"]) {
        [self.view insertArrangedSubview:fixedPositionContentView atIndex:0];
    } else {
        [self.view addArrangedSubview:fixedPositionContentView];
    }
    [self.view sendSubviewToBack:fixedPositionContentView];
    
    self.contentView = [[UIView alloc] initWithFrame:contentFrame];
    self.contentView.layer.anchorPoint = self.contentView.layer.position = CGPointMake(0, 0);
    self.contentView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [fixedPositionContentView addSubview:self.contentView];
    
    UIPanGestureRecognizer *moveGesture = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(moveWindow:)];
    moveGesture.minimumNumberOfTouches = 1;
    moveGesture.maximumNumberOfTouches = 1;
    [self.navigationBar addGestureRecognizer:moveGesture];
    if (self.strataBigScreen) {
        UITapGestureRecognizer *zoom = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(maximizeWindow)];
        zoom.numberOfTapsRequired = 2;
        [self.navigationBar addGestureRecognizer:zoom];
    }

    // Resize handle (idea stolen from Notes debugging window)
    UIPanGestureRecognizer *resizeGesture = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(resizeWindow:)];
    resizeGesture.minimumNumberOfTouches = 1;
    resizeGesture.maximumNumberOfTouches = 1;
    self.resizeHandle = [[ResizeHandleView alloc] initWithFrame:CGRectMake(self.view.frame.size.width - navBarHeight, self.view.frame.size.height - navBarHeight, navBarHeight, navBarHeight)];
    self.resizeHandle.alpha = _isMaximized ? 0.0 : 1.0;
    [self.resizeHandle addGestureRecognizer:resizeGesture];
    [self.view addSubview:self.resizeHandle];
    
    self.view.layer.borderWidth = _isMaximized ? 0.0 : 1.0;
    self.view.layer.borderColor = UIColor.secondarySystemBackgroundColor.CGColor;
    
    [self addChildViewController:_appSceneVC];
    [self.view insertSubview:_appSceneVC.view atIndex:0];
    _appSceneVC.view.translatesAutoresizingMaskIntoConstraints = NO;
    
    [self updateVerticalConstraints];
    [NSLayoutConstraint activateConstraints:@[
        [_appSceneVC.view.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_appSceneVC.view.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor]
    ]];
    
    
    NSUserDefaults *defaults = NSUserDefaults.lcSharedDefaults;

    [defaults addObserver:self forKeyPath:@"LCMultitaskBottomWindowBar" options:NSKeyValueObservingOptionNew context:NULL];
    [self updateOriginalFrame];
}


// Stolen from UIKitester
- (UIView *)scaleSliderViewWithTitle:(NSString *)title min:(CGFloat)minValue max:(CGFloat)maxValue value:(CGFloat)initialValue stepInterval:(CGFloat)step {
    UIView *containerView = [[UIView alloc] init];
    containerView.translatesAutoresizingMaskIntoConstraints = NO;
    containerView.exclusiveTouch = YES;

    UIStackView *stackView = [[UIStackView alloc] init];
    stackView.axis = UILayoutConstraintAxisVertical;
    stackView.spacing = 0.0;
    stackView.translatesAutoresizingMaskIntoConstraints = NO;
    [containerView addSubview:stackView];
    
    [NSLayoutConstraint activateConstraints:@[
        [stackView.topAnchor constraintEqualToAnchor:containerView.topAnchor constant:10.0],
        [stackView.bottomAnchor constraintEqualToAnchor:containerView.bottomAnchor constant:-8.0],
        [stackView.leadingAnchor constraintEqualToAnchor:containerView.leadingAnchor constant:16.0],
        [stackView.trailingAnchor constraintEqualToAnchor:containerView.trailingAnchor constant:-16.0]
    ]];
    
    UILabel *label = [[UILabel alloc] init];
    label.text = title;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.font = [UIFont boldSystemFontOfSize:12.0];
    [stackView addArrangedSubview:label];
    
    _UIPrototypingMenuSlider *slider = [[_UIPrototypingMenuSlider alloc] init];
    slider.minimumValue = minValue;
    slider.maximumValue = maxValue;
    slider.value = initialValue;
    slider.stepSize = step;
    
    NSLayoutConstraint *sliderHeight = [slider.heightAnchor constraintEqualToConstant:40.0];
    sliderHeight.active = YES;
    
    [stackView addArrangedSubview:slider];
    
    [slider addTarget:self action:@selector(scaleSliderChanged:) forControlEvents:UIControlEventValueChanged];
    
    return containerView;
}

- (void)scaleSliderChanged:(_UIPrototypingMenuSlider *)slider {
    self.scaleRatio = slider.value;
    self.appSceneVC.scaleRatio = _scaleRatio;
    if(self.appSceneVC.usesHostingControllerAPI) {
        self.appSceneVC.contentView.transform = CGAffineTransformMakeScale(_scaleRatio, _scaleRatio);
    } else {
        self.appSceneVC.contentView.layer.sublayerTransform = CATransform3DMakeScale(_scaleRatio, _scaleRatio, 1.0);
    }
    __weak typeof(self) weakSelf = self;
    [self.appSceneVC updateFrameWithSettingsBlock:^(UIMutableApplicationSceneSettings *settings) {
        if(weakSelf.isMaximized) {
            [weakSelf updateMaximizedSafeAreaWithSettings:settings];
        } else {
            // it seems some apps don't honor these settings so we don't cover the top of the app
            settings.peripheryInsets = UIEdgeInsetsZero;
            settings.safeAreaInsetsPortrait = UIEdgeInsetsZero;
        }
    }];
}

- (void)closeWindow {
    _isAppTerminationRequested = true;
    if([_appSceneVC isAppRunning]) {
        [_appSceneVC terminate];
    } else {
        [self appSceneVCAppDidExit:self.appSceneVC];
    }
}

- (void)dismissImmersiveAnimated:(BOOL)animated completion:(void (^)(void))completion {
    if (!self.immersivePresented) { if (completion) completion(); return; }
    UIViewController *root = self.presentingViewController;
    void (^finish)(void) = ^{
        [self dismissViewControllerAnimated:NO completion:^{
            self.immersivePresented = NO;
            MultitaskDockManager.shared.immersiveGuestActive = NO;
            self.view.transform = CGAffineTransformIdentity; self.view.alpha = 1; self.view.layer.cornerRadius = 0;
            [MultitaskDockManager.shared.windowHostingView addSubview:self.view];
            [root addChildViewController:self];
            [self didMoveToParentViewController:root];
            self.view.hidden = YES;
            if (completion) completion();
        }];
    };
    if (!animated || UIAccessibilityIsReduceMotionEnabled()) { finish(); return; }
    // iOS-style close: the app shrinks and fades back into the launcher.
    self.view.clipsToBounds = YES;
    [UIView animateWithDuration:0.3 delay:0 usingSpringWithDamping:0.95 initialSpringVelocity:0 options:0 animations:^{
        self.view.transform = CGAffineTransformMakeScale(0.82, 0.82); self.view.alpha = 0; self.view.layer.cornerRadius = 44;
    } completion:^(BOOL f) { finish(); }];
}
- (void)minimizeWindow {
    if (self.immersivePresented) {
        [self dismissImmersiveAnimated:YES completion:^{
            [NSNotificationCenter.defaultCenter postNotificationName:@"LiveBoardResumeController" object:nil];
        }];
        return;
    }
    if (self.view.hidden) return;
    [UIView animateWithDuration:0.3 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
        self.view.alpha = 0;
        self.view.transform = CGAffineTransformMakeScale(0.1, 0.1);
    } completion:^(BOOL finished) {
        if (!finished) return;
        self.view.hidden = YES;
        self.view.transform = CGAffineTransformIdentity;
        [self.view.superview sendSubviewToBack:self.view];
    }];
}

- (void)minimizeWindowPiP {
    [UIView animateWithDuration:0.3 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
        self.view.alpha = 0;
    } completion:^(BOOL finished) {
        self.view.hidden = YES;
    }];
}

- (void)unminimizeWindowPiP {
    [UIView animateWithDuration:0.3 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
        self.view.hidden = NO;
        self.view.alpha = 1;
    } completion:nil];
}

- (void)maximizeWindow {
    void (^updateSettingsBlock)(UIMutableApplicationSceneSettings *settings);
    
    [self.view layoutIfNeeded];
    if (self.isMaximized) {
        updateSettingsBlock = ^(UIMutableApplicationSceneSettings *settings) {
            [self updateWindowedFrameWithSettings:settings];
        };
        CGRect maxFrame = UIEdgeInsetsInsetRect(self.view.window.bounds, self.view.window.safeAreaInsets);
        CGRect newFrame = CGRectMake(self.originalFrame.origin.x * maxFrame.size.width, self.originalFrame.origin.y * maxFrame.size.height, self.originalFrame.size.width, self.originalFrame.size.height);
        [UIView animateWithDuration:0.3 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
            self.view.frame = newFrame;
            self.view.layer.borderWidth = 1;
            self.resizeHandle.alpha = 1;
            
            [self.appSceneVC updateSettingsWithBlock:updateSettingsBlock];
            
            [self.view layoutIfNeeded];
        } completion:^(BOOL finished) {
            self.isMaximized = NO;
            UIImage *maximizeImage = [UIImage systemImageNamed:@"arrow.up.left.and.arrow.down.right.circle"];
            UIImageConfiguration *maximizeConfig = [UIImageSymbolConfiguration configurationWithPointSize:16.0 weight:UIImageSymbolWeightMedium];
            self.maximizeButton.image = [maximizeImage imageWithConfiguration:maximizeConfig];
        }];
    } else {
        updateSettingsBlock = ^(UIMutableApplicationSceneSettings *settings) {
            [self updateMaximizedFrameWithSettings:settings];
        };
        [self updateOriginalFrame];
        [UIView animateWithDuration:0.3 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
            self.isMaximized = YES;
            [self updateVerticalConstraints];
            
            self.view.layer.borderWidth = 0;
            self.resizeHandle.alpha = 0;
            
            [self.appSceneVC updateSettingsWithBlock:updateSettingsBlock];
            
            [self.view layoutIfNeeded];
        } completion:^(BOOL finished) {
            UIImage *restoreImage = [UIImage systemImageNamed:@"arrow.down.right.and.arrow.up.left.circle"];
            UIImageConfiguration *restoreConfig = [UIImageSymbolConfiguration configurationWithPointSize:16.0 weight:UIImageSymbolWeightMedium];
            self.maximizeButton.image = [restoreImage imageWithConfiguration:restoreConfig];
        }];
    }
}

/// Strata's own screen, for messages once this app's view is gone.
- (UIViewController *)strataTopController {
    UIViewController *top = [LCUtils strataMainScene].keyWindow.rootViewController;
    while (top.presentedViewController && !top.presentedViewController.isBeingDismissed) top = top.presentedViewController;
    return top;
}

/// An app that closes by itself right after opening gets a message instead of an unexplained return to Strata.
- (void)strataExplainEarlyExit {
    if (_isAppTerminationRequested || !_strataOpened || -_strataOpened.timeIntervalSinceNow > 10) return;
    NSString *name = self.title.length ? self.title : @"The app";
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 400 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if (self->_strataStartFailed) return; // that error has its own message
        NSString *message = StrataExternalDisplayActive()
            ? @"It stopped by itself while starting. Open it again. If it keeps happening, choose With Full Memory in Settings → External Display."
            : @"It stopped by itself while starting. Open it again.";
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:[name stringByAppendingString:@" Closed"] message:message preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"lc.common.ok".loc style:UIAlertActionStyleDefault handler:nil]];
        [[self strataTopController] presentViewController:alert animated:YES completion:nil];
    });
}

- (void)appSceneVCAppDidExit:(AppSceneViewController*)vc {
    if (self.immersivePresented) {
        self.immersivePresented = NO;
        [MultitaskDockManager.shared removeRunningApp:self.dataUUID];
        [self dismissViewControllerAnimated:NO completion:^{
            MultitaskDockManager.shared.immersiveGuestActive = NO;
            [NSNotificationCenter.defaultCenter postNotificationName:@"LiveBoardResumeController" object:nil];
            [self strataExplainEarlyExit];
        }];
        return;
    }
    if (self.immersiveRequested && !self.presentedViewController) {
        // Closed before it was on screen, or while another app was in front: leave no dead window behind.
        [MultitaskDockManager.shared removeRunningApp:self.dataUUID];
        [self willMoveToParentViewController:nil];
        [self.view removeFromSuperview];
        [self removeFromParentViewController];
        [self strataExplainEarlyExit];
        return;
    }
    BOOL skipTerminationScreen = [NSUserDefaults.lcSharedDefaults boolForKey:@"LCSkipTerminatedScreen"];
    BOOL isManual = _isAppTerminationRequested;
    if(isManual || skipTerminationScreen) {
        
        MultitaskDockManager *dock = [MultitaskDockManager shared];
        [dock removeRunningApp:self.dataUUID];
        
        self.view.layer.masksToBounds = NO;
        [UIView transitionWithView:self.view duration:0.4 options:UIViewAnimationOptionTransitionCurlUp animations:^{
            self.view.hidden = YES;
        } completion:^(BOOL b){
            [self.view removeFromSuperview];
        }];
        
        if(skipTerminationScreen) {
            [MultitaskRelaunchManager scheduleRelaunchIfNeededWithBundleId:self.appSceneVC.bundleId dataUUID:self.dataUUID isManualTermination:isManual];
        }
    } else {
        UILabel *label = [[UILabel alloc] initWithFrame:self.view.bounds];
        label.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        label.lineBreakMode = NSLineBreakByWordWrapping;
        label.numberOfLines = 0;
        label.text = NSLocalizedString(@"lc.multitaskAppWindow.appTerminated", @"");
        label.textAlignment = NSTextAlignmentCenter;
        [self.view insertSubview:label atIndex:0];
    }
}

- (void)appSceneVC:(AppSceneViewController*)vc didInitializeWithError:(NSError *)error {
    dispatch_async(dispatch_get_main_queue(), ^{
        if(error) {
            if (self.pidAvailableHandler) {
                void (^handler)(NSNumber *, NSError *) = self.pidAvailableHandler;
                self.pidAvailableHandler = nil;
                handler(nil, error);
            }
            self->_strataStartFailed = YES;
            [vc appTerminationCleanUp];
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"lc.common.error".loc message:error.localizedDescription preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:@"lc.common.ok".loc style:UIAlertActionStyleCancel handler:nil]];
            [alert addAction:[UIAlertAction actionWithTitle:@"lc.common.copy".loc style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {
                UIPasteboard.generalPasteboard.string = error.localizedDescription;
            }]];
            [self.view.window && !self.immersiveRequested ? self : [self strataTopController] presentViewController:alert animated:YES completion:nil];
        } else {
            self->_strataOpened = NSDate.date;
            self.pid = vc.pid;
            [self updateOriginalFrame];
            if (self.pidAvailableHandler) {
                void (^handler)(NSNumber *, NSError *) = self.pidAvailableHandler;
                self.pidAvailableHandler = nil;
                handler(@(self.pid), nil);
            }
        }
    });
}

- (void)appSceneVCWillActivateScene:(AppSceneViewController *)vc {
    // Set up initial settings such as frame, safe area, etc
    [self appSceneVC:vc didUpdateFromSettings:vc.presenter.scene.settings.mutableCopy transitionContext:nil lifecycleActionType:0];
}

- (void)appSceneVC:(AppSceneViewController*)vc didUpdateFromSettings:(UIMutableApplicationSceneSettings *)baseSettings transitionContext:(id)newContext lifecycleActionType:(uint32_t)actionType {
    [self.appSceneVC updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
        settings.userInterfaceStyle = baseSettings.userInterfaceStyle;
        settings.interfaceOrientation = baseSettings.interfaceOrientation;
        settings.deviceOrientation = baseSettings.deviceOrientation;
        settings.foreground = YES;
        
        if(self.isMaximized) {
            [self updateMaximizedFrameWithSettings:settings];
        } else {
            [self updateWindowedFrameWithSettings:settings];
        }
        CGRect newFrame = CGRectMake(0, 0, self.view.bounds.size.width, self.view.bounds.size.height - self.navigationBar.frame.size.height/self.scaleRatio);
        
        if(UIInterfaceOrientationIsLandscape(baseSettings.interfaceOrientation)) {
            settings.frame = CGRectMake(0, 0, newFrame.size.height, newFrame.size.width);
        } else {
            settings.frame = CGRectMake(0, 0, newFrame.size.width, newFrame.size.height);
        }
    }];
}

- (void)adjustNavigationBarButtonSpacingWithNegativeSpacing:(CGFloat)spacing rightMargin:(CGFloat)margin {
    if (!self.navigationBar) return;
    [self findAndAdjustButtonBarStackView:self.navigationBar withSpacing:spacing rightMargin:margin];
}

- (void)findAndAdjustButtonBarStackView:(UIView *)view withSpacing:(CGFloat)spacing rightMargin:(CGFloat)margin {
    for (UIView *subview in view.subviews) {
        if ([subview isKindOfClass:NSClassFromString(@"_UIButtonBarStackView")]) {
            if ([subview respondsToSelector:@selector(setSpacing:)]) {
                [(_UIButtonBarStackView *)subview setSpacing:spacing];
            }
            
            if (subview.superview) {
                for (NSLayoutConstraint *constraint in subview.superview.constraints) {
                    if ((constraint.firstItem == subview && constraint.firstAttribute == NSLayoutAttributeTrailing) ||
                        (constraint.secondItem == subview && constraint.secondAttribute == NSLayoutAttributeTrailing)) {
                        constraint.constant = (constraint.firstItem == subview) ? -margin : margin;
                        break;
                    }
                }
                
                [subview setNeedsLayout];
                [subview.superview setNeedsLayout];
            }
            
            return;
        }
        
        [self findAndAdjustButtonBarStackView:subview withSpacing:spacing rightMargin:margin];
    }
}


- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    [self.view layoutIfNeeded];
    [UIView animateWithDuration:0.3 animations:^{
        BOOL bottomWindowBar = [change[NSKeyValueChangeNewKey] boolValue];
        if(bottomWindowBar) {
            self.navigationItem.leftBarButtonItems = self.navigationItem.rightBarButtonItems;
            self.navigationItem.rightBarButtonItems = nil;
            [self.view addArrangedSubview:self.navigationBar];
        } else {
            self.navigationItem.rightBarButtonItems = self.navigationItem.leftBarButtonItems;
            self.navigationItem.leftBarButtonItems = nil;
            [self.view insertArrangedSubview:self.navigationBar atIndex:0];
        }
        
        [self updateVerticalConstraints];
        [self adjustNavigationBarButtonSpacingWithNegativeSpacing:-8.0 rightMargin:-4.0];
        
        if(_isMaximized) {
            [self.appSceneVC updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
                [self updateMaximizedFrameWithSettings:settings];
            }];
        }
        [self.view layoutIfNeeded];
    }];
}

#pragma mark Windows on big screens

- (BOOL)strataBigScreen { return (self.view.window ?: MultitaskDockManager.shared.windowHostingView.window).bounds.size.width >= 500; }
- (CGRect)strataWindowArea {
    UIWindow *window = self.view.window ?: MultitaskDockManager.shared.windowHostingView.window;
    return UIEdgeInsetsInsetRect(window.bounds, window.safeAreaInsets);
}
/// 1: left half, 2: right half.
- (CGRect)strataFrameForSide:(NSInteger)side {
    CGRect area = [self strataWindowArea]; CGFloat width = floor((area.size.width - 6) / 2);
    return CGRectMake(side == 1 ? area.origin.x : CGRectGetMaxX(area) - width, area.origin.y, width, area.size.height);
}
- (void)strataSnap:(NSInteger)side {
    CGSize previous = CGSizeEqualToSize(self.strataSizeBeforeSnap, CGSizeZero) ? (self.isMaximized ? self.originalFrame.size : self.view.frame.size) : self.strataSizeBeforeSnap;
    if (self.isMaximized) {
        // Leave the maximized state first, directly at the new place.
        CGRect target = [self strataFrameForSide:side], area = [self strataWindowArea];
        self.originalFrame = CGRectMake(target.origin.x / area.size.width, target.origin.y / area.size.height, target.size.width, target.size.height);
        [self maximizeWindow];
    } else {
        [UIView animateWithDuration:0.25 animations:^{ self.view.frame = [self strataFrameForSide:side]; [self.view layoutIfNeeded]; } completion:^(BOOL done) { [self updateOriginalFrame]; }];
    }
    self.strataSizeBeforeSnap = previous;
    [self.view.superview bringSubviewToFront:self.view];
}
/// 0: none, 1: left, 2: right, 3: whole screen.
- (NSInteger)strataEdgeAt:(CGPoint)point {
    CGRect area = [self strataWindowArea];
    if (point.y <= CGRectGetMinY(area) + 10) return 3;
    if (point.x <= CGRectGetMinX(area) + 26) return 1;
    if (point.x >= CGRectGetMaxX(area) - 26) return 2;
    return 0;
}
- (void)strataShowSnapPreview:(NSInteger)side {
    if (side == 0) {
        UIView *old = self.strataSnapPreview; self.strataSnapPreview = nil;
        [UIView animateWithDuration:0.15 animations:^{ old.alpha = 0; } completion:^(BOOL done) { [old removeFromSuperview]; }];
        return;
    }
    UIView *preview = self.strataSnapPreview;
    if (!preview) {
        preview = [[UIView alloc] initWithFrame:self.view.frame];
        preview.backgroundColor = [UIColor.whiteColor colorWithAlphaComponent:0.18];
        preview.layer.borderColor = [UIColor.whiteColor colorWithAlphaComponent:0.5].CGColor; preview.layer.borderWidth = 1; preview.layer.cornerRadius = 14;
        preview.userInteractionEnabled = NO; preview.alpha = 0;
        [self.view.superview insertSubview:preview belowSubview:self.view];
        self.strataSnapPreview = preview;
    }
    CGRect target = side == 3 ? [self strataWindowArea] : [self strataFrameForSide:side];
    [UIView animateWithDuration:0.2 animations:^{ preview.alpha = 1; preview.frame = target; }];
}

- (void)moveWindow:(UIPanGestureRecognizer*)sender {
    if(_isMaximized) return;
    if (self.strataBigScreen) {
        CGPoint finger = [sender locationInView:self.view.superview];
        if (sender.state == UIGestureRecognizerStateBegan) {
            [self.view.superview bringSubviewToFront:self.view];
            // Dragging a snapped window away gives it its earlier size back.
            CGSize size = self.strataSizeBeforeSnap; self.strataSizeBeforeSnap = CGSizeZero;
            if (!CGSizeEqualToSize(size, CGSizeZero)) {
                CGRect frame = self.view.frame; CGFloat part = (finger.x - frame.origin.x) / MAX(1, frame.size.width);
                BOOL bottomBar = [NSUserDefaults.lcSharedDefaults boolForKey:@"LCMultitaskBottomWindowBar"];
                self.view.frame = CGRectMake(finger.x - size.width * part, bottomBar ? CGRectGetMaxY(frame) - size.height : frame.origin.y, size.width, size.height);
            }
        }
        NSInteger edge = [self strataEdgeAt:finger];
        if (sender.state == UIGestureRecognizerStateChanged && (edge != 0 || self.strataSnapPreview)) [self strataShowSnapPreview:edge];
        if (sender.state == UIGestureRecognizerStateEnded || sender.state == UIGestureRecognizerStateCancelled) {
            [self strataShowSnapPreview:0];
            if (sender.state == UIGestureRecognizerStateEnded && edge != 0) {
                if (edge == 3) [self maximizeWindow]; else [self strataSnap:edge];
                return;
            }
        }
    }
    
    CGPoint point = [sender translationInView:self.view];
    [sender setTranslation:CGPointZero inView:self.view];

    self.view.center = CGPointMake(self.view.center.x + point.x, self.view.center.y + point.y);
    [self updateOriginalFrame];
}

- (void)resizeWindow:(UIPanGestureRecognizer*)sender {
    if(_isMaximized) return;
    
    CGPoint point = [sender translationInView:self.view];
    [sender setTranslation:CGPointZero inView:self.view];

    CGRect frame = self.view.frame;
    BOOL big = self.strataBigScreen;
    if (big) self.strataSizeBeforeSnap = CGSizeZero;
    frame.size.width = MAX(big ? 260 : 50, frame.size.width + point.x);
    frame.size.height = MAX(big ? 200 : 50, frame.size.height + point.y);
    self.view.frame = frame;
    [self updateOriginalFrame];
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesBegan:touches withEvent:event];
    // FIXME: how to bring view to front when touching the passthrough view?
    [self.view.superview bringSubviewToFront:self.view];
}

- (void)updateVerticalConstraints {
    [self.view layoutIfNeeded];
    [UIView animateWithDuration:0.3 animations:^{
        BOOL bottomWindowBar = [NSUserDefaults.lcSharedDefaults boolForKey:@"LCMultitaskBottomWindowBar"];
        BOOL hideWindowBar = self.immersiveRequested || (MultitaskDockManager.shared.isCollapsed && self.isMaximized);
        CGFloat navBarHeight = hideWindowBar ? 0 : 44;
        self.navigationBar.alpha = hideWindowBar ? 0 : 1;
        self.navigationBar.hidden = hideWindowBar;
        
        // Update safe area insets
        if(self.isMaximized) {
            self.appSceneVC.shouldSkipDebounceOnce = YES;
            __weak typeof(self) weakSelf = self;
            [self.appSceneVC updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
                [weakSelf updateMaximizedFrameWithSettings:settings];
            }];
        }
        
        [NSLayoutConstraint deactivateConstraints:self.activatedVerticalConstraints];
        if(bottomWindowBar) {
            self.activatedVerticalConstraints = @[
                [self.appSceneVC.view.topAnchor constraintEqualToAnchor:self.view.topAnchor],
                [self.appSceneVC.view.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor constant:-navBarHeight],
                [self.navigationBar.heightAnchor constraintEqualToConstant:navBarHeight]
            ];
        } else {
            self.activatedVerticalConstraints = @[
                [self.appSceneVC.view.topAnchor constraintEqualToAnchor:self.view.topAnchor constant:navBarHeight],
                [self.appSceneVC.view.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
                [self.navigationBar.heightAnchor constraintEqualToConstant:navBarHeight]
            ];
        }
        [NSLayoutConstraint activateConstraints:self.activatedVerticalConstraints];

        [self.view layoutIfNeeded];
    }];
}

- (UIEdgeInsets)updateMaximizedSafeAreaWithSettings:(UIMutableApplicationSceneSettings *)settings {
    BOOL bottomWindowBar = [NSUserDefaults.lcSharedDefaults boolForKey:@"LCMultitaskBottomWindowBar"];
    UIEdgeInsets safeAreaInsets = self.view.window.safeAreaInsets;
    if(self.navigationBar.hidden) {
        settings.peripheryInsets = safeAreaInsets;
        safeAreaInsets = UIEdgeInsetsZero;
    } else if(bottomWindowBar) {
        // allow the control bar to overlap the bottom safe area
        safeAreaInsets.bottom = 0;
        settings.peripheryInsets = safeAreaInsets;
        safeAreaInsets.top = safeAreaInsets.left = safeAreaInsets.right = 0;
    } else {
        settings.peripheryInsets = UIEdgeInsetsMake(0, safeAreaInsets.left, safeAreaInsets.bottom, safeAreaInsets.right);
        safeAreaInsets.bottom = safeAreaInsets.left = safeAreaInsets.right = 0;
    }
    
    // scale peripheryInsets to match the scale ratio
    settings.peripheryInsets = UIEdgeInsetsMake(settings.peripheryInsets.top/_scaleRatio, settings.peripheryInsets.left/_scaleRatio, settings.peripheryInsets.bottom/_scaleRatio, settings.peripheryInsets.right/_scaleRatio);
    if(UIDevice.currentDevice.userInterfaceIdiom != UIUserInterfaceIdiomPad) {
        UIInterfaceOrientation currentOrientation = UIApp.statusBarOrientation;
        if(UIInterfaceOrientationIsLandscape(currentOrientation)) {
            safeAreaInsets.top = 0;
        }
        settings.safeAreaInsetsPortrait = LCUIEdgeInsetsRotateToOrientation(settings.peripheryInsets, currentOrientation);

    } else {
        settings.safeAreaInsetsPortrait = UIEdgeInsetsMake(settings.peripheryInsets.top, settings.peripheryInsets.left, settings.peripheryInsets.bottom, settings.peripheryInsets.right);
    }
    
    safeAreaInsets.bottom = 0;
    return safeAreaInsets;
}

- (void)updateMaximizedFrameWithSettings:(UIMutableApplicationSceneSettings *)settings {
    if (self.immersivePresented) { return; }
    CGRect maxFrame = UIEdgeInsetsInsetRect(self.view.window.bounds, [self updateMaximizedSafeAreaWithSettings:settings]);
    self.view.frame = maxFrame;
}

- (void)updateWindowedFrameWithSettings:(UIMutableApplicationSceneSettings *)settings {
    UIEdgeInsets safeAreaInsets = self.view.window.safeAreaInsets;
    CGRect maxFrame = UIEdgeInsetsInsetRect(self.view.window.bounds, safeAreaInsets);
    settings.peripheryInsets = UIEdgeInsetsZero;
    settings.safeAreaInsetsPortrait = UIEdgeInsetsZero;
    
    CGRect newFrame = CGRectMake(self.originalFrame.origin.x * maxFrame.size.width, self.originalFrame.origin.y * maxFrame.size.height, self.originalFrame.size.width, self.originalFrame.size.height);
    CGPoint center = self.view.center;
    CGRect frame = CGRectZero;
    frame.size.width = MIN(newFrame.size.width, maxFrame.size.width);
    frame.size.height = MIN(newFrame.size.height, maxFrame.size.height);
    CGFloat oobOffset = MAX(30, frame.size.width - 30);
    frame.origin.x = MAX(maxFrame.origin.x - oobOffset, MIN(CGRectGetMaxX(maxFrame) - frame.size.width + oobOffset, center.x - frame.size.width / 2));
    frame.origin.y = MAX(maxFrame.origin.y, MIN(center.y - frame.size.height / 2, CGRectGetMaxY(maxFrame) - frame.size.height));
    [UIView animateWithDuration:0.3 animations:^{
        self.view.frame = frame;
    }];
}

- (void)updateOriginalFrame {
    if(_isMaximized) return;
    CGRect maxFrame = UIEdgeInsetsInsetRect(self.view.window.bounds, self.view.window.safeAreaInsets);
    // save origin as normalized coordinates
    self.originalFrame = CGRectMake(self.view.frame.origin.x / maxFrame.size.width, self.view.frame.origin.y / maxFrame.size.height, self.view.frame.size.width, self.view.frame.size.height);
}

@end
