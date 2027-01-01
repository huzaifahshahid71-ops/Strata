#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Reading, unpacking and packing .ipa files. Everything is streamed, so big games don't have to fit in memory.
@interface StrataAppPackage : NSObject
/// The app's Info.plist without unpacking the file. `unpackedSize` is what the whole package takes on disk.
+ (nullable NSDictionary *)infoOfIPA:(NSURL *)ipa unpackedSize:(unsigned long long *)unpackedSize error:(NSError **)error;
/// Shared app groups the app's main program asks for in its signature. `mentioned` is set when it doesn't ask but
/// has the usual name of one ("group." and its bundle ID) in its code. Never fails: no finding means nothing known.
+ (NSArray<NSString *> *)appGroupsOfIPA:(NSURL *)ipa info:(NSDictionary *)info mentioned:(BOOL *)mentioned;
/// The app's icon as it is in the package, or nil when it has none outside its asset catalog.
+ (nullable NSData *)iconOfIPA:(NSURL *)ipa info:(NSDictionary *)info;
/// Unpacks into `directory` and returns the .app inside its Payload folder.
+ (nullable NSURL *)unpackIPA:(NSURL *)ipa into:(NSURL *)directory progress:(void (^)(double fraction))progress error:(NSError **)error;
/// Packs `directory`/Payload into `ipa`, uncompressed (it is only sent to this iPhone).
+ (BOOL)packPayloadIn:(NSURL *)directory toIPA:(NSURL *)ipa error:(NSError **)error;
/// Whether any executable is still encrypted by the App Store, which can't be signed again.
+ (BOOL)isEncrypted:(NSURL *)app;
@end

NS_ASSUME_NONNULL_END
