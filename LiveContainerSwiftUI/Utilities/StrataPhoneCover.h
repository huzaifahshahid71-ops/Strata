@import UIKit;

NS_ASSUME_NONNULL_BEGIN

/// Turns the iPhone's own screen black while a connected display shows the picture. A tap brings the picture back, so
/// games played by touch still work, and it goes black again when nobody touches it.
/// Used by Strata, and by TweakLoader for a game that runs in Strata's place (it includes the .m file).
typedef NS_ENUM(NSInteger, StrataPad) { StrataPadAsk, StrataPadLeft, StrataPadRight, StrataPadUp, StrataPadDown, StrataPadConfirm, StrataPadBack, StrataPadOptions };
@interface StrataPhoneCover : NSObject
+ (instancetype)shared;
/// Starts on this scene, or carries on when already started. `source` is the window whose rotation rules to follow.
- (void)followScene:(UIWindowScene *)scene source:(nullable UIWindow *)source;
- (void)stop;
@property(nonatomic, readonly) BOOL covering;
/// The iPhone's real size, for apps that are told the display's.
@property(nonatomic) CGSize phone;
/// Called when the screen turns black or the picture comes back, so that it isn't drawn twice for nothing.
@property(nonatomic, copy, nullable) void (^changed)(BOOL covering);
/// Set by Strata only: while its own controls can be steered, the black screen is a touchpad for them.
/// Asked with StrataPadAsk whether that is so now; otherwise carries out the command.
@property(nonatomic, copy, nullable) BOOL (^pad)(NSInteger command);
@end

/// Tells the cover, also from another process, that the screen is being used. Never keeps a touch from anything.
@interface StrataTouchObserver : UIGestureRecognizer
+ (void)observeAllWindows;
@end

@interface StrataPhoneCoverWindow : UIWindow
@end

/// The size of a display in its own pixels.
CGSize StrataPixels(UIScreen *screen);
/// The display's whole resolution, also while it is in a smaller mode.
CGSize StrataFullPixels(UIScreen *screen);
/// How many lines to draw on this display, or 0 for all. choice: a share of its whole resolution in percent, such as "50",
/// or nil for automatic: over AirPlay, where the iPhone also has to turn every picture into video, about as many pixels as
/// the iPhone's own screen.
CGFloat StrataLinesFor(UIScreen *screen, NSString *_Nullable choice);
/// The chosen share, 0.2 to 1, or 0 for automatic.
CGFloat StrataShareFor(NSString *_Nullable choice);
/// Switches a display to the mode of its own shape that fits the choice, and to the whole picture.
void StrataUseBestMode(UIScreen *screen, NSString *_Nullable choice);
/// Draws a window's text and pictures with so many pixels per point; 0 is the iPhone's own.
void StrataDrawWindow(UIWindow *window, CGFloat scale);

NS_ASSUME_NONNULL_END
