#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Runs Strata's "Test max RAM": A (app only) and B (app + memory helper), each
// in throwaway LiveProcess instances so a jetsam kill never takes Strata down.
@interface StrataRAMTester : NSObject
// Called on the main queue. Keys: running (BOOL), status (NSString),
// currentBytes (uint64), report (NSString, set when finished or stopped).
@property(nonatomic, copy, nullable) void (^onUpdate)(NSDictionary *state);
@property(nonatomic, readonly) BOOL running;
// NO (default): fill with random data iOS can't compress. YES: one byte per page.
@property(nonatomic) BOOL compressibleFill;
+ (NSDictionary *)systemInfo;
+ (NSURL *)reportURL;
- (void)start;
- (void)stop;
@end

NS_ASSUME_NONNULL_END
