#import "StrataPairingHost.h"
#import "idevice.h"
#include <sys/socket.h>
#include <netinet/in.h>
#include <unistd.h>

static NSError *StrataPairingError(NSString *message) {
    return [NSError errorWithDomain:@"StrataPairing" code:1 userInfo:@{NSLocalizedDescriptionKey: message}];
}
static NSError *StrataTakeIdeviceError(struct IdeviceFfiError *error, NSString *step) {
    NSString *detail = error && error->message ? @(error->message) : @"unknown error";
    NSInteger code = error ? error->code : 0;
    if (error) idevice_error_free(error);
    return StrataPairingError([NSString stringWithFormat:@"%@ failed: %@ (%ld)", step, detail, (long)code]);
}

@interface StrataPairingHost ()
@property(nonatomic) int listenFD;
@property(atomic) BOOL cancelled;
@property(nonatomic, copy) void (^pinHandler)(NSString *);
@end

static void StrataPairingPinCallback(const char *pin, void *context) {
    StrataPairingHost *host = (__bridge StrataPairingHost *)context;
    NSString *value = pin ? @(pin) : @"";
    void (^handler)(NSString *) = host.pinHandler;
    if (handler) dispatch_async(dispatch_get_main_queue(), ^{ handler(value); });
}

@implementation StrataPairingHost

- (instancetype)init { if ((self = [super init])) _listenFD = -1; return self; }

- (void)startWithName:(NSString *)name
                ready:(void (^)(NSString *, uint16_t, NSDictionary<NSString *, NSData *> *))ready
                  pin:(void (^)(NSString *))pin
           completion:(void (^)(NSData *, NSString *, NSError *))completion {
    self.pinHandler = pin;
    self.cancelled = NO;
    void (^finish)(NSData *, NSString *, NSError *) = ^(NSData *data, NSString *device, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(data, device, error); });
    };
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        struct PairableHostHandle *handle = NULL;
        char *serviceID = NULL; uint8_t *txtData = NULL; uintptr_t txtLength = 0; uint8_t irk[16] = {0};
        struct IdeviceFfiError *error = pairable_host_prepare(name.UTF8String, NULL, false, &handle, &serviceID, &txtData, &txtLength, irk);
        if (error || !handle || !serviceID) { finish(nil, nil, StrataTakeIdeviceError(error, @"Preparing the pairing host")); return; }
        NSString *service = @(serviceID);
        idevice_string_free(serviceID);
        NSMutableDictionary<NSString *, NSData *> *txt = [NSMutableDictionary dictionary];
        if (txtData && txtLength) {
            NSDictionary *plist = [NSPropertyListSerialization propertyListWithData:[NSData dataWithBytes:txtData length:txtLength] options:0 format:NULL error:nil];
            for (id key in plist) {
                id value = plist[key];
                if ([value isKindOfClass:NSData.class]) txt[[key description]] = value;
                else txt[[key description]] = [[value description] dataUsingEncoding:NSUTF8StringEncoding];
            }
        }
        if (txtData) idevice_data_free(txtData, txtLength);

        int fd = socket(AF_INET, SOCK_STREAM, 0);
        int yes = 1; setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));
        struct sockaddr_in address = {0};
        address.sin_len = sizeof(address); address.sin_family = AF_INET; address.sin_addr.s_addr = htonl(INADDR_ANY); address.sin_port = 0;
        socklen_t length = sizeof(address);
        if (fd < 0 || bind(fd, (struct sockaddr *)&address, sizeof(address)) != 0 || listen(fd, 1) != 0 || getsockname(fd, (struct sockaddr *)&address, &length) != 0) {
            if (fd >= 0) close(fd);
            pairable_host_free(handle);
            finish(nil, nil, StrataPairingError(@"Strata couldn't open a local port for pairing. Allow Local Network for Strata in Settings."));
            return;
        }
        self.listenFD = fd;
        uint16_t port = ntohs(address.sin_port);
        dispatch_async(dispatch_get_main_queue(), ^{ ready(service, port, txt); });

        int peer = accept(fd, NULL, NULL);
        close(fd); self.listenFD = -1;
        if (peer < 0 || self.cancelled) {
            if (peer >= 0) close(peer);
            pairable_host_free(handle);
            finish(nil, nil, StrataPairingError(@"Pairing was cancelled."));
            return;
        }
        struct RpPairingPeerDeviceC *device = NULL;
        struct RpPairingFileHandle *file = NULL;
        error = pairable_host_accept_fd(handle, peer, StrataPairingPinCallback, (__bridge void *)self, &device, &file);
        close(peer);
        pairable_host_free(handle);
        if (error || !file) { if (device) rppairing_peer_device_free(device); finish(nil, nil, StrataTakeIdeviceError(error, @"Pairing")); return; }
        uint8_t *bytes = NULL; uintptr_t count = 0;
        error = rp_pairing_file_to_bytes(file, &bytes, &count);
        rp_pairing_file_free(file);
        NSString *deviceName = device && device->name ? @(device->name) : nil;
        if (device) rppairing_peer_device_free(device);
        if (error || !bytes) { finish(nil, nil, StrataTakeIdeviceError(error, @"Saving the pairing file")); return; }
        NSData *result = [NSData dataWithBytes:bytes length:count];
        idevice_data_free(bytes, count);
        finish(result, deviceName, nil);
    });
}

- (void)cancel {
    self.cancelled = YES;
    int fd = self.listenFD;
    if (fd >= 0) { shutdown(fd, SHUT_RDWR); close(fd); self.listenFD = -1; }
}

@end
