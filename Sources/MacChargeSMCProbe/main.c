/*
 * Read-only AppleSMC CHIE probe. No write command or write operation exists.
 * Protocol layout adapted from battery-limit-macos27 (MIT):
 * Copyright (c) 2026 Luca Dubs. See LICENSE.reference in this directory.
 */
#include <IOKit/IOKitLib.h>
#include <mach/mach.h>
#include <stdint.h>
#include <stddef.h>
#include <stdio.h>
#include <string.h>
#include <sys/sysctl.h>

typedef struct { uint16_t version, length; uint32_t cpu, gpu, memory; } Limits;
typedef struct { uint32_t size, type; uint8_t attributes; } KeyInfo;
typedef struct {
    uint32_t key;
    uint8_t version[6];
    Limits limits;
    KeyInfo info;
    uint8_t result, status, command;
    uint32_t parameter;
    uint8_t bytes[32];
} Message;
_Static_assert(sizeof(Message) == 80, "Unknown SMC ABI");
_Static_assert(offsetof(Message, info) == 28 && offsetof(Message, bytes) == 48, "Unknown SMC field layout");

static kern_return_t read_call(io_connect_t connection, uint8_t command, const KeyInfo *info, Message *output) {
    // This binary intentionally cannot send a write-byte operation.
    if (command != 5 && command != 9) return kIOReturnBadArgument;
    Message input = {0};
    input.key = 0x43484945; // CHIE only
    input.command = command;
    if (info) input.info = *info;
    memset(output, 0, sizeof(*output));
    size_t size = sizeof(*output);
    kern_return_t result = IOConnectCallStructMethod(connection, 2, &input, sizeof(input), output, &size);
    if (result == kIOReturnSuccess && size != sizeof(*output)) return kIOReturnBadArgument;
    return result;
}
int main(int argc, const char *argv[]) {
    if (argc > 2 || (argc == 2 && strcmp(argv[1], "status"))) {
        puts("{\"error\":\"Read-only probe: status is the only command\"}");
        return 2;
    }
    char model[64] = "N/A";
    size_t model_size = sizeof(model);
    if (sysctlbyname("hw.model", model, &model_size, NULL, 0)) strcpy(model, "N/A");
    model[sizeof(model)-1] = '\0';
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!service) { puts("{\"readable\":false,\"reason\":\"AppleSMC unavailable\"}"); return 0; }
    io_connect_t connection = IO_OBJECT_NULL;
    kern_return_t result = IOServiceOpen(service, mach_task_self(), 0, &connection);
    IOObjectRelease(service);
    if (result != kIOReturnSuccess) {
        printf("{\"readable\":false,\"model\":\"%s\",\"ioResult\":%u,\"reason\":\"Open denied or unavailable\"}\n", model, result);
        return 0;
    }
    Message metadata;
    result = read_call(connection, 9, NULL, &metadata);
    if (result != kIOReturnSuccess || metadata.result != 0 || metadata.info.size != 1 || metadata.info.type != 0x6865785f) {
        printf("{\"readable\":false,\"model\":\"%s\",\"key\":\"CHIE\",\"ioResult\":%u,\"smcResult\":%u,\"smcStatus\":%u,\"size\":%u,\"type\":%u,\"reason\":\"Unsupported, gated, or unexpected metadata\"}\n",
            model, result, metadata.result, metadata.status, metadata.info.size, metadata.info.type);
        IOServiceClose(connection);
        return 0;
    }
    Message value;
    result = read_call(connection, 5, &metadata.info, &value);
    IOServiceClose(connection);
    if (result != kIOReturnSuccess || value.result != 0) {
        printf("{\"readable\":false,\"model\":\"%s\",\"key\":\"CHIE\",\"ioResult\":%u,\"smcResult\":%u,\"reason\":\"Read denied or unavailable\"}\n", model, result, value.result);
        return 0;
    }
    printf("{\"readable\":true,\"model\":\"%s\",\"key\":\"CHIE\",\"size\":1,\"type\":\"hex_\",\"value\":%u,\"shapeValidated\":%s,\"writeVerified\":false}\n",
        model, value.bytes[0], (value.bytes[0] == 0 || value.bytes[0] == 8) ? "true" : "false");
    return 0;
}
