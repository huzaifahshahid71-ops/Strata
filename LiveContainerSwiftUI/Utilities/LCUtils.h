#import <Foundation/Foundation.h>
#import "LCMachOUtils.h"
#import "utils.h"
@import UIKit;

typedef NS_ENUM(NSInteger, Store){
    SideStore = 0,
    AltStore = 1,
    ADP = 2,
    Unknown = -1
};

void refreshFile(NSString* execPath);
int dyld_get_program_sdk_version(void);
uint32_t dyld_get_sdk_version(const struct mach_header* mh);

@interface PKZipArchiver : NSObject

- (NSData *)zippedDataForURL:(NSURL *)url;

@end

@interface UIDevice(private)
@property(readonly) NSString* buildVersion;
@end

@interface LCUtils : NSObject
+ (NSDictionary *)strataPhoneApplications;
+ (void)strataOpenPhoneApplication:(NSString *)identifier completion:(void (^)(NSString * _Nullable error))completion;
+ (UIImage * _Nullable)strataPhoneApplicationIcon:(NSString *)identifier;
+ (BOOL)strataCanDebug;
+ (NSDictionary *)strataMemoryStatus;
+ (void)strataToggleAppSwitcher;
+ (void)strataSetSwitcherLiveProvider:(UIView * _Nullable (^)(NSString *key))live front:(NSString * _Nullable (^)(void))front;
+ (NSObject *)strataStartJITHelper:(NSDictionary *)payload error:(NSError **)error;
+ (void)strataStopJITHelper:(NSObject *)helper;

+ (void)validateJITLessSetupWithCompletionHandler:(void (^)(BOOL success, NSError *error))completionHandler;
+ (NSURL *)archiveIPAWithBundleName:(NSString*)newBundleName includingExtraInfoDict:(NSDictionary *)extraInfoDict error:(NSError **)error;
+ (NSData *)certificateData;
/// A new key and certificate request (PEM, "key" and "request"), made with the OpenSSL that ZSign uses.
+ (NSDictionary<NSString *, NSData *> *)strataCertificateRequest;
/// The same identity in the older .p12 encryption Apple's importer reads, or nil when the password is wrong.
+ (NSData *)strataAppleReadableP12:(NSData *)data password:(NSString *)password;
/// A .p12 of a certificate and its key, or nil when they don't belong together.
+ (NSData *)strataP12WithCertificate:(NSData *)der privateKey:(NSData *)key password:(NSString *)password;
+ (NSDictionary *)strataCertificateMetadata:(NSData *)data password:(NSString *)password;
+ (void)launchMultitaskGuestApp:(NSString *)displayName fullScreen:(BOOL)fullScreen completionHandler:(void (^)(NSNumber *pid, NSError *error))completionHandler API_AVAILABLE(ios(16.0));
+ (void)launchMultitaskGuestApp:(NSString *)displayName fullScreen:(BOOL)fullScreen waitForJIT:(BOOL)waitForJIT completionHandler:(void (^)(NSNumber *pid, NSError *error))completionHandler API_AVAILABLE(ios(16.0));
+ (void)strataShowJITFailure:(NSString *)message forPID:(int)pid API_AVAILABLE(ios(17.4));
/// The window scene on this device; never the one of a connected display.
+ (UIWindowScene * _Nullable)strataMainScene;
+ (void)strataPresentFullscreenGuestWithPID:(int)pid API_AVAILABLE(ios(17.4));
+ (void)launchMultitaskGuestApp:(NSString *)displayName completionHandler:(void (^)(NSNumber *pid, NSError *error))completionHandler API_AVAILABLE(ios(16.0));


+ (NSProgress *)signAppBundleWithZSign:(NSURL *)path completionHandler:(void (^)(BOOL success, NSError *error))completionHandler;
+ (NSProgress *)signFilesWithZSignWithURLs:(NSArray<NSURL*>*)urls completionHandler:(void (^)(BOOL success, NSError *error))completionHandler;
+ (NSString*)getCertTeamIdWithKeyData:(NSData*)keyData password:(NSString*)password;
+ (int)validateCertificateWithCompletionHandler:(void(^)(int status, NSDate *expirationDate, NSString *organizationalUnitName, NSString *error))completionHandler;

+ (BOOL)isTXMScriptRequired;
+ (NSString *)base64EncodedUniversalJITScript;

+ (BOOL)isAppGroupAltStoreLike;
+ (Store)store;
+ (NSString *)appUrlScheme;
+ (NSString *)storeInstallURLScheme;
+ (NSString *)getVersionInfo;
+ (NSString *)liveProcessBundleIdentifier;
+ (NSData*)bookmarkForURL:(NSURL*) url;
@end

@interface NSUserDefaults(LiveContainer)
+ (bool)sideStoreExist;
@end

@interface LCP12CertHelper : NSObject

- (instancetype)initWithP12Data:(NSData*)p12Data password:(NSString*)password error:(NSError**)error;
- (NSDate*)getNotValidityNotAfterWithError:(NSError**)error;
- (NSString*)getOrgnizationUnitWithError:(NSError**)error;

@end

typedef NS_ENUM(NSInteger, GeneratedIconStyle){
    Original = -1,
    Light = 0,
    Dark = 1
};

@interface UIImage(LiveContainer)
+ (instancetype)generateIconForBundleURL:(NSURL*)url style:(GeneratedIconStyle)style hasBorder:(BOOL)hasBorder;
@end
BOOL saveCGImage(CGImageRef image, NSURL *url);
CGImageRef loadCGImageFromURL(NSURL *url);
NSNumber *LCGetDefaultClassicMode(NSURL *appURL);
