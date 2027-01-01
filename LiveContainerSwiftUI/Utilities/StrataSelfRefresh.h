#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Strata's own refresh, without SideStore: re-sign a copy of Strata with fresh profiles, then install it as an
/// upgrade through the remote-pairing tunnel (WireGuard or LocalDevVPN) using AFC and installation_proxy from idevice.
@interface StrataSelfRefresh : NSObject
/// Bundle identifiers of Strata and each extension, keyed by the bundle's path relative to Strata.app ("" = Strata).
+ (NSDictionary<NSString *, NSString *> *)bundleIdentifiersInApp:(NSURL *)app;
/// Entitlements in the signatures of Strata and each extension, keyed like bundleIdentifiersInApp:.
+ (NSDictionary<NSString *, NSDictionary *> *)installedEntitlementsInApp:(NSURL *)app;
/// Whether the bundle at `relative` carries one of these certificates (DER) in its code signature.
+ (BOOL)bundle:(NSString *)relative inApp:(NSURL *)app isSignedWithAnyOf:(NSArray<NSData *> *)certificates;
/// Copies Strata.app into `directory`/Payload/ and returns the copy.
+ (nullable NSURL *)copyInstalledAppTo:(NSURL *)directory error:(NSError **)error;
/// Signs every framework and dylib, then each extension and Strata itself with the profile for its bundle path.
/// Each bundle gets the entitlements in `entitlements` (by bundle path), or keeps the ones it is signed with now
/// when that is nil; the profile supplies the rest. Fails unless the result can replace the installed Strata.
+ (BOOL)signApp:(NSURL *)app p12:(NSData *)p12 password:(NSString *)password profiles:(NSDictionary<NSString *, NSData *> *)profiles
   entitlements:(nullable NSDictionary<NSString *, NSDictionary *> *)entitlements work:(NSURL *)work error:(NSError **)error;
/// Gives a newer Strata the identity of the installed one: bundle IDs, shared group and installer certificate.
/// Returns the entitlements each of its bundles has to be signed with.
+ (nullable NSDictionary<NSString *, NSDictionary *> *)adoptInstalledIdentityInApp:(NSURL *)app error:(NSError **)error;
/// Signs any other app, with one profile for the app and its extensions. Its permissions are the profile's.
+ (BOOL)signOtherApp:(NSURL *)app p12:(NSData *)p12 password:(NSString *)password profile:(NSData *)profile
applicationIdentifier:(NSString *)applicationIdentifier work:(NSURL *)work error:(NSError **)error;
/// Zips `directory` (holding Payload/) into an .ipa.
+ (nullable NSURL *)zipPayloadIn:(NSURL *)directory error:(NSError **)error;
/// Installs provisioning profiles on this iPhone (misagent) and reads them back. Nothing is signed or reinstalled:
/// Strata keeps running until the new profiles expire. Fails unless every profile is found on the device afterwards.
+ (BOOL)installProfiles:(NSArray<NSData *> *)profiles uuids:(NSArray<NSString *> *)uuids pairingFile:(NSString *)pairingPath
                address:(NSString *)address port:(uint16_t)port progress:(void (^)(double fraction, NSString *step))progress error:(NSError **)error;
/// This iPhone's identifier (UDID), which Apple needs to register it. Asks the iPhone itself through the VPN.
+ (nullable NSString *)deviceIdentifierWithPairingFile:(NSString *)pairingPath address:(NSString *)address port:(uint16_t)port error:(NSError **)error
    NS_SWIFT_NAME(deviceIdentifier(pairingFile:address:port:));
/// Uploads and installs the IPA. `replacingStrata`: as an upgrade of Strata, which closes when iOS replaces it.
+ (BOOL)installIPA:(NSURL *)ipa replacingStrata:(BOOL)replacingStrata pairingFile:(NSString *)pairingPath address:(NSString *)address port:(uint16_t)port
          progress:(void (^)(double fraction, NSString *step))progress error:(NSError **)error;
/// Which of these apps are installed on this iPhone. Each has its icon (PNG) when it is one of `icons`, otherwise empty data.
+ (nullable NSDictionary<NSString *, NSData *> *)installedApps:(NSArray<NSString *> *)identifiers icons:(NSSet<NSString *> *)icons
                                                   pairingFile:(NSString *)pairingPath address:(NSString *)address port:(uint16_t)port error:(NSError **)error
    NS_SWIFT_NAME(installedApps(_:icons:pairingFile:address:port:));
/// Deletes an app and its data from this iPhone. Refuses Strata itself.
+ (BOOL)deleteApp:(NSString *)identifier pairingFile:(NSString *)pairingPath address:(NSString *)address port:(uint16_t)port error:(NSError **)error
    NS_SWIFT_NAME(deleteApp(_:pairingFile:address:port:));
@end

NS_ASSUME_NONNULL_END
