#ifndef ATOLL_DISK_SMART_BRIDGE_H
#define ATOLL_DISK_SMART_BRIDGE_H
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>
#include <IOKit/IOKitLib.h>
// Copies a 512-byte health log. Read only: no tests, enable commands or writes.
bool AtollReadDiskSMART(io_service_t service, uint8_t *bytes, size_t length,
                       bool *nvme, bool *statusKnown, bool *failing);
#endif
