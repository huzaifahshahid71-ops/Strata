@import Foundation;

// Strata's refresh is in LiveContainerSwiftUI, which this framework doesn't link, so it is found by name.
@protocol StrataNativeRefreshBridgeAPI
+ (BOOL)isReady;
+ (void)refreshWithCompletion:(void (^)(NSString *message, BOOL failed))completion;
+ (void)prepareWithCompletion:(void (^)(NSString *outcome, NSString *message))completion;
+ (BOOL)vpnConnected;
+ (void)forgetPreparation;
+ (void)log:(NSString *)event;
+ (void)cancel;
@end
@interface StrataNativeRefreshLink : NSObject
@end
@implementation StrataNativeRefreshLink
+ (id)bridge {
    Class type = NSClassFromString(@"StrataNativeRefreshBridge");
    return [type respondsToSelector:@selector(refreshWithCompletion:)] ? type : nil;
}
/// NO while an added app runs in Strata's place: the launcher, and with it the refresh, isn't loaded then.
+ (BOOL)isAvailable { return [self bridge] != nil; }
+ (BOOL)isReady { id bridge = [self bridge]; return bridge && [(Class<StrataNativeRefreshBridgeAPI>)bridge isReady]; }
+ (void)refreshWithCompletion:(void (^)(NSString *, BOOL))completion {
    id bridge = [self bridge];
    if (!bridge) { completion(@"Strata's own refresh isn't loaded.", YES); return; }
    [(Class<StrataNativeRefreshBridgeAPI>)bridge refreshWithCompletion:completion];
}
+ (void)prepareWithCompletion:(void (^)(NSString *, NSString *))completion {
    id bridge = [self bridge];
    if (!bridge) { completion(@"FAILED", @"Strata's own refresh isn't loaded."); return; }
    [(Class<StrataNativeRefreshBridgeAPI>)bridge prepareWithCompletion:completion];
}
+ (void)forgetPreparation { [(Class<StrataNativeRefreshBridgeAPI>)[self bridge] forgetPreparation]; }
+ (BOOL)vpnConnected { id bridge = [self bridge]; return bridge && [(Class<StrataNativeRefreshBridgeAPI>)bridge vpnConnected]; }
+ (void)log:(NSString *)event { [(Class<StrataNativeRefreshBridgeAPI>)[self bridge] log:event]; }
+ (void)cancel { [(Class<StrataNativeRefreshBridgeAPI>)[self bridge] cancel]; }
@end
