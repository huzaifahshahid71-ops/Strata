@import UIKit;
/// The size the app is told for its screen while an external display is used; empty when nothing changes.
CGSize StrataGuestDisplaySize(void);
/// Its pixels per point, or 0.
CGFloat StrataGuestDisplayScale(void);
/// Call once, early in the app's launch. NO when displays stay mirrored.
BOOL StrataGuestDisplayInstall(void);
/// The app's own window scene, never the one of a connected display.
UIWindowScene *StrataGuestMainScene(void);
