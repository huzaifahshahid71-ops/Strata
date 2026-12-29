#import "AppleDevice.h"
#include <apple_auth/core.hpp>
#include <algorithm>

using namespace apple_auth;
static constexpr const char *kStateName = "adi.pb";   // part of the state's encryption, so it never changes

static ByteView View(NSData *data) { return {static_cast<const uint8_t *>(data.bytes), data.length}; }
static NSError *Failure(const char *text) {
    return [NSError errorWithDomain:@"AppleDevice" code:1 userInfo:@{NSLocalizedDescriptionKey: @(text) ?: @"unknown error"}];
}
static HardwareId Hardware(NSData *data) {
    HardwareId id{};
    if (data.length != id.size()) throw Error(ErrorCode::invalid_argument, "Invalid device state");
    std::copy_n(static_cast<const uint8_t *>(data.bytes), id.size(), id.begin());
    return id;
}

@implementation AppleDeviceRegistration {
    std::unique_ptr<ProvisioningSession> _session;
    HardwareId _hardware;
}
- (instancetype)initWithChallenge:(NSData *)challenge hardware:(NSData *)hardware date:(NSDate *)date error:(NSError **)error {
    if (!(self = [super init])) return nil;
    try {
        _hardware = Hardware(hardware);
        _session = std::make_unique<ProvisioningSession>(View(challenge), _hardware, static_cast<uint32_t>(date.timeIntervalSince1970), ProfilePlatform::mac);
    } catch (const std::exception &e) { if (error) *error = Failure(e.what()); return nil; }
    return self;
}
- (NSData *)request { const auto view = _session->request(); return [NSData dataWithBytes:view.data() length:view.size()]; }
- (NSData *)finishWithPTM:(NSData *)ptm trustKey:(NSData *)trustKey error:(NSError **)error {
    try {
        Block key{};
        if (trustKey.length != key.size()) throw Error(ErrorCode::invalid_data, "Invalid trust key length");
        std::copy_n(static_cast<const uint8_t *>(trustKey.bytes), key.size(), key.begin());
        const auto state = _session->finish(View(ptm), key).export_file(_hardware, kStateName);
        return [NSData dataWithBytes:state.data() length:state.size()];
    } catch (const std::exception &e) { if (error) *error = Failure(e.what()); return nil; }
}
@end

@implementation AppleDeviceProof
- (instancetype)initWithState:(NSData *)state hardware:(NSData *)hardware date:(NSDate *)date error:(NSError **)error {
    if (!(self = [super init])) return nil;
    try {
        const auto profile = Profile::import_file(View(state), Hardware(hardware), kStateName);
        _oneTimePassword = @(profile.otp_header(time_counter(static_cast<int64_t>(date.timeIntervalSince1970))).c_str());
        _machineID = @(profile.machine_id_header().c_str());
    } catch (const std::exception &e) { if (error) *error = Failure(e.what()); return nil; }
    return self;
}
@end
