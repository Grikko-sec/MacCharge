#import <Foundation/Foundation.h>
#import <objc/runtime.h>

// Private PowerUI interface, isolated from the UI process. Only these selectors
// and the signatures observed on macOS 27.2 arm64 are accepted. No SMC access.
@interface NSObject (MacChargePower)
- (id)initWithClientName:(NSString *)name;
- (BOOL)isMCLSupported;
- (NSUInteger)isMCLCurrentlyEnabled:(NSError **)error;
- (unsigned char)getMCLLimitWithError:(NSError **)error;
- (BOOL)enableMCL:(NSError **)error;
- (BOOL)disableMCL:(NSError **)error;
- (BOOL)setMCLLimit:(unsigned char)limit error:(NSError **)error;
@end

static void emit(NSDictionary *value) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:value options:0 error:nil];
    fwrite(data.bytes, 1, data.length, stdout);
    fputc('\n', stdout);
}
static BOOL signature(Class cls, NSString *name, const char *encoding) {
    Method method = class_getInstanceMethod(cls, NSSelectorFromString(name));
    return method && strcmp(method_getTypeEncoding(method), encoding) == 0;
}
static NSDictionary *readState(id client, NSError **error) {
    BOOL supported = [client isMCLSupported];
    if (!supported) return @{ @"supported": @NO };
    NSUInteger enabled = [client isMCLCurrentlyEnabled:error];
    if (*error) return nil;
    if (enabled > 1) {
        *error = [NSError errorWithDomain:@"MacChargePower" code:2 userInfo:@{NSLocalizedDescriptionKey: @"Unrecognized MCL enabled state"}];
        return nil;
    }
    unsigned char limit = [client getMCLLimitWithError:error];
    if (*error) return nil;
    if (limit < 80 || limit > 100) {
        *error = [NSError errorWithDomain:@"MacChargePower" code:3 userInfo:@{NSLocalizedDescriptionKey: @"Native limit outside validated 80–100 range"}];
        return nil;
    }
    return @{ @"supported": @YES, @"enabled": (enabled == 1 ? @YES : @NO), @"limit": @(limit) };
}
int main(int argc, const char *argv[]) {
    @autoreleasepool {
        @try {
            BOOL status = argc == 2 && strcmp(argv[1], "status") == 0;
            BOOL set = argc == 3 && strcmp(argv[1], "set") == 0;
            BOOL disable = argc == 2 && strcmp(argv[1], "disable") == 0;
            BOOL restoreDisabled = argc == 3 && strcmp(argv[1], "restore-disabled") == 0;
            unsigned int target = 0;
            if (set || restoreDisabled) {
                NSString *input = @(argv[2]);
                if (![@[@"80", @"85", @"90", @"95", @"100"] containsObject:input]) {
                    emit(@{ @"error": @"Only 80, 85, 90, 95, 100 are permitted; no changes made" });
                    return 2;
                }
                target = input.intValue;
            }
            if (!status && !set && !disable && !restoreDisabled) {
                emit(@{ @"error": @"Usage: MacChargePower status | set 80/85/90/95/100 | disable" });
                return 2;
            }
            if (![[NSBundle bundleWithPath:@"/System/Library/PrivateFrameworks/PowerUI.framework"] load]) {
                emit(@{ @"error": @"PowerUI unavailable" }); return 3;
            }
            Class cls = NSClassFromString(@"PowerUISmartChargeClient");
            if (!cls || !signature(cls, @"initWithClientName:", "@24@0:8@16") ||
                !signature(cls, @"isMCLSupported", "B16@0:8") ||
                !signature(cls, @"isMCLCurrentlyEnabled:", "Q24@0:8^@16") ||
                !signature(cls, @"getMCLLimitWithError:", "C24@0:8^@16") ||
                !signature(cls, @"enableMCL:", "B24@0:8^@16") ||
                !signature(cls, @"disableMCL:", "B24@0:8^@16") ||
                !signature(cls, @"setMCLLimit:error:", "B28@0:8C16^@20")) {
                emit(@{ @"error": @"Unknown PowerUI ABI; all control disabled" }); return 3;
            }
            id client = [[cls alloc] initWithClientName:@"MacCharge"];
            NSError *error = nil;
            NSDictionary *before = readState(client, &error);
            if (!before || error) { emit(@{ @"error": error.localizedDescription ?: @"Read failed" }); return 4; }
            if (status || ![before[@"supported"] boolValue]) { emit(before); return 0; }
            // This path is only entered by an explicit app command, never by status.
            BOOL ok = disable ? [client disableMCL:&error] : [client enableMCL:&error];
            if (ok && !disable) ok = [client setMCLLimit:(unsigned char)target error:&error];
            BOOL disableAfterWrite = restoreDisabled || (set && target == 100);
            if (ok && disableAfterWrite) ok = [client disableMCL:&error];
            if (!ok || error) { emit(@{ @"error": error.localizedDescription ?: @"PowerUI rejected request" }); return 5; }
            NSDictionary *after = readState(client, &error);
            if (!after || error) { emit(@{ @"error": error.localizedDescription ?: @"Read-back failed" }); return 6; }
            BOOL verified = [after[@"enabled"] boolValue] == !(disable || disableAfterWrite) &&
                (disable || [after[@"limit"] unsignedIntValue] == target);
            if (!verified) { emit(@{ @"error": @"Native configuration read-back mismatch; hardware behavior unverified" }); return 6; }
            emit(after);
            return 0;
        } @catch (NSException *exception) {
            emit(@{ @"error": exception.reason ?: @"PowerUI exception" }); return 7;
        }
    }
}
