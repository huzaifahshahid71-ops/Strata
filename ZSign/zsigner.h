//
//  zsigner.h
//  LiveContainer
//
//  Created by s s on 2024/11/10.
//
#import <Foundation/Foundation.h>


@interface ZSigner : NSObject
+ (NSProgress*)signWithAppPath:(NSString *)appPath bundleId:(NSString *)bundleId cert:(NSData *)key pass:(NSString *)pass completionHandler:(void (^)(BOOL success, NSError *error))completionHandler;
+ (BOOL)adhocSignMachOAtPath:(NSString *)path bundleId:(NSString*)bundleId entitlementData:(NSData *)entitlementData;
+ (NSProgress*)signMachOPathArr:(NSArray<NSString*>*)machoPathArr bundleId:(NSString *)bundleId cert:(NSData *)key
                           pass:(NSString *)pass completionHandler:(void(^)(BOOL success, NSError *error))completionHandler;
// this method is used to get teamId for ADP/Enterprise certs ,don't use it in normal jitless
+ (NSString*)getTeamIdWithCert:(NSData *)cert pass:(NSString *)pass;
// Strata: a new RSA key (PEM, unencrypted, never logged) and a certificate request (PEM) for it.
+ (NSDictionary<NSString *, NSData *> *)strataCertificateRequestNamed:(NSString *)name;
// Strata: a .p12 of the certificate (DER) and its key, or nil when the key doesn't belong to the certificate.
+ (NSData *)strataAppleReadableP12:(NSData *)data password:(NSString *)password name:(NSString *)name;
+ (NSData *)strataP12WithCertificate:(NSData *)der privateKey:(NSData *)pem password:(NSString *)password name:(NSString *)name;
+ (int)checkCert:(NSData *)cert pass:(NSString *)pass completionHandler:(void(^)(int status, NSDate* expirationDate, NSString* organizationalUnitName, NSString *error))completionHandler;
@end
