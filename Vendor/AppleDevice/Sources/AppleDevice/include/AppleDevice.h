#pragma once
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// One registration with Apple's device service. The caller does the network requests.
@interface AppleDeviceRegistration : NSObject
/// `challenge` is Apple's "spim"; `hardware` is 20 random bytes that stay the same for this device.
- (nullable instancetype)initWithChallenge:(NSData *)challenge hardware:(NSData *)hardware date:(NSDate *)date error:(NSError **)error;
/// The answer to send back ("cpim").
@property (nonatomic, readonly) NSData *request;
/// Apple's "ptm" and "tk". Returns the state to keep.
- (nullable NSData *)finishWithPTM:(NSData *)ptm trustKey:(NSData *)trustKey error:(NSError **)error;
@end

/// The one-time password (X-Apple-I-MD) and machine ID (X-Apple-I-MD-M) of a registered device, made offline.
@interface AppleDeviceProof : NSObject
@property (nonatomic, readonly) NSString *oneTimePassword;
@property (nonatomic, readonly) NSString *machineID;
- (nullable instancetype)initWithState:(NSData *)state hardware:(NSData *)hardware date:(NSDate *)date error:(NSError **)error;
@end

NS_ASSUME_NONNULL_END
