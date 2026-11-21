#ifndef MACCHARGE_SMC_H
#define MACCHARGE_SMC_H
#include <stdint.h>
#include <IOKit/IOMessage.h>
enum { MacChargeSystemWillSleep = kIOMessageSystemWillSleep, MacChargeCanSystemSleep = kIOMessageCanSystemSleep, MacChargeSystemHasPoweredOn = kIOMessageSystemHasPoweredOn };
// CHIE only. Unknown metadata/current values fail closed. Returns IOKit status.
uint32_t maccharge_read_adapter_inhibited(int *inhibited);
uint32_t maccharge_set_adapter_inhibited(int inhibited);
#endif
