#ifndef SideStore_Bridging_Header_h_h
#define SideStore_Bridging_Header_h_h

#include "../LiveContainer/FoundationPrivate.h"
#include "XPCServer.h"
#import "../LiveContainer/LCSharedUtils.h"
#include "../LiveContainer/utils.h"
#endif /* SideStore_Bridging_Header_h_h */

/// Calls Strata's own refresh in LiveContainerSwiftUI by class name. Main thread only.
@interface StrataNativeRefreshLink : NSObject
+ (BOOL)isAvailable;
+ (BOOL)isReady;
+ (void)refreshWithCompletion:(void (^_Nonnull)(NSString *_Nonnull message, BOOL failed))completion;
+ (void)forgetPreparation;
/// outcome: DONE, MOBILE, FAILED, or MORE: ask again
+ (void)prepareWithCompletion:(void (^_Nonnull)(NSString *_Nonnull outcome, NSString *_Nonnull message))completion;
+ (BOOL)vpnConnected;
+ (void)log:(NSString *_Nonnull)event;
+ (void)cancel;
@end
