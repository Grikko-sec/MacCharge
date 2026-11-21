/*
 * Fixed CHIE adapter control. Only hex_/1-byte/00 or 08; root writes only.
 * Protocol layout adapted from battery-limit-macos27 (MIT):
 * Copyright (c) 2026 Luca Dubs. See LICENSE.reference in this directory.
 */
#include <IOKit/IOKitLib.h>
#include <mach/mach.h>
#include <stdint.h>
#include <stddef.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include "MacChargeSMC.h"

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

static kern_return_t open_key(io_connect_t *connection, KeyInfo *info, int *inhibited) {
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!service) return kIOReturnNotFound;
    kern_return_t code = IOServiceOpen(service, mach_task_self(), 0, connection);
    IOObjectRelease(service);
    if (code != kIOReturnSuccess) return code;
    Message metadata, value;
    code = read_call(*connection, 9, NULL, &metadata);
    if (code == kIOReturnSuccess && (metadata.result || metadata.info.size != 1 || metadata.info.type != 0x6865785f)) code = kIOReturnUnsupported;
    if (code == kIOReturnSuccess) {
        *info = metadata.info;
        code = read_call(*connection, 5, info, &value);
        if (code == kIOReturnSuccess && (value.result || (value.bytes[0] != 0 && value.bytes[0] != 8))) code = kIOReturnUnsupported;
        if (code == kIOReturnSuccess) *inhibited = value.bytes[0] == 8;
    }
    if (code != kIOReturnSuccess) { IOServiceClose(*connection); *connection = IO_OBJECT_NULL; }
    return code;
}
uint32_t maccharge_read_adapter_inhibited(int *inhibited) {
    if (!inhibited) return kIOReturnBadArgument;
    io_connect_t connection = IO_OBJECT_NULL; KeyInfo info;
    kern_return_t code = open_key(&connection, &info, inhibited);
    if (connection) IOServiceClose(connection);
    return code;
}
uint32_t maccharge_set_adapter_inhibited(int inhibited) {
    if (geteuid() != 0) return kIOReturnNotPrivileged;
    if (inhibited != 0 && inhibited != 1) return kIOReturnBadArgument;
    io_connect_t connection = IO_OBJECT_NULL; KeyInfo info; int previous;
    kern_return_t code = open_key(&connection, &info, &previous);
    if (code != kIOReturnSuccess) return code;
    Message input = {0}, output = {0};
    input.key = 0x43484945; input.command = 6; input.info = info;
    input.bytes[0] = inhibited ? 8 : 0;
    size_t size = sizeof(output);
    code = IOConnectCallStructMethod(connection, 2, &input, sizeof(input), &output, &size);
    if (code == kIOReturnSuccess && (size != sizeof(output) || output.result)) code = kIOReturnError;
    IOServiceClose(connection);
    if (code == kIOReturnSuccess) {
        int actual = -1;
        code = maccharge_read_adapter_inhibited(&actual);
        if (code == kIOReturnSuccess && actual != inhibited) code = kIOReturnError;
    }
    return code;
}
