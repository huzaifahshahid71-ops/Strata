#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// On-device pairing (iOS 27+): Strata advertises itself as a pairable computer over Bonjour; the user picks it in
/// Settings › Privacy & Security › Developer Mode and types the PIN Strata shows. The result is a remote-pairing
/// file (the format Strata's built-in JIT reads), made with idevice's pairable-host support (MIT).
@interface StrataPairingHost : NSObject
/// `ready` gets the Bonjour service name, port and TXT records to publish. `pin` gets the setup PIN to show.
/// `completion` runs once, on the main queue, with the pairing file bytes or an error.
- (void)startWithName:(NSString *)name
                ready:(void (^)(NSString *serviceID, uint16_t port, NSDictionary<NSString *, NSData *> *txt))ready
                  pin:(void (^)(NSString *pin))pin
           completion:(void (^)(NSData *_Nullable pairingFile, NSString *_Nullable deviceName, NSError *_Nullable error))completion;
- (void)cancel;
@end

NS_ASSUME_NONNULL_END
