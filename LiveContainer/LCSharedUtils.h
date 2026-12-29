@import Foundation;

@interface LCSharedUtils : NSObject
+ (NSString*) teamIdentifier;
+ (NSString *)appGroupID;
+ (NSURL*) appGroupPath;
+ (NSString *)certificatePassword;
+ (NSDictionary *)strataSigningIdentity;
+ (BOOL)strataStoreSigningIdentity:(NSData *)p12 password:(NSString *)password error:(NSError **)error;
+ (BOOL)strataRemoveSigningIdentityWithError:(NSError **)error;
+ (void)strataStopHostJIT;
+ (NSString *)strataAttachHostJIT:(NSDictionary *)request;
+ (void)strataReleaseGuestDataLease;
+ (NSString *)strataAcquireGuestDataLease:(NSString *)container;
+ (BOOL)launchToGuestAppWithClassicMode:(NSUInteger)classicMode;
+ (BOOL)launchToGuestAppWithURL:(NSURL *)url;
+ (void)setWebPageUrlForNextLaunch:(NSString*)urlString;
+ (BOOL)isLCSchemeInUse:(NSString*)lc;
+ (NSString*)getContainerUsingLCSchemeWithFolderName:(NSString*)folderName;
+ (void)setContainerUsingByLC:(NSString*)lc folderName:(NSString*)folderName auditToken:(uint64_t)val57;
+ (void)moveSharedAppFolderBack;
+ (NSBundle*)findBundleWithBundleId:(NSString*)bundleId isSharedAppOut:(bool*)isSharedAppOut;
+ (void)dumpPreferenceToPath:(NSString*)plistLocationTo dataUUID:(NSString*)dataUUID;
+ (NSString*)findDefaultContainerWithBundleId:(NSString*)bundleId;
/// The folder of a container that was added with "external data". A folder inside Strata's own Documents needs no permission
/// from iOS, and its bookmark stops giving one after a restart, so that isn't an error.
+ (nullable NSURL *)strataContainerURLForBookmark:(nonnull NSData *)bookmark documents:(nonnull NSString *)documents error:(NSError *_Nullable *_Nullable)error;
+ (NSArray<NSString*>*)lcUnorderedUrlSchemes;
+ (NSArray<NSString*>*)lcUrlSchemes;
@end
