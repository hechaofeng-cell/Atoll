#include "DiskSMARTBridge.h"
#include <string.h>
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/storage/nvme/NVMeSMARTLibExternal.h>
#include <IOKit/storage/ata/ATASMARTLib.h>

static bool capable(io_service_t service, CFStringRef key) {
    CFTypeRef value = IORegistryEntryCreateCFProperty(service, key, kCFAllocatorDefault, 0);
    bool result = value && CFGetTypeID(value) == CFBooleanGetTypeID() && CFBooleanGetValue(value);
    if (value) CFRelease(value);
    return result;
}

bool AtollReadDiskSMART(io_service_t service, uint8_t *bytes, size_t length,
                       bool *nvme, bool *statusKnown, bool *failing) {
    if (!bytes || length < 512 || !nvme || !statusKnown || !failing) return false;
    *nvme = capable(service, CFSTR("NVMe SMART Capable"));
    *statusKnown = false;
    *failing = false;
    if (!*nvme && !capable(service, CFSTR("SMART Capable"))) return false;
    IOCFPlugInInterface **plugin = NULL;
    SInt32 score = 0;
    CFUUIDRef client = *nvme ? kIONVMeSMARTUserClientTypeID : kIOATASMARTUserClientTypeID;
    IOReturn result = IOCreatePlugInInterfaceForService(service, client, kIOCFPlugInInterfaceID, &plugin, &score);
    if (result != kIOReturnSuccess || !plugin) return false;
    bool success = false;
    if (*nvme) {
        IONVMeSMARTInterface **smart = NULL;
        HRESULT query = (*plugin)->QueryInterface(plugin, CFUUIDGetUUIDBytes(kIONVMeSMARTInterfaceID), (LPVOID *)&smart);
        if (query == S_OK && smart) {
            NVMeSMARTData log = {0};
            if ((*smart)->SMARTReadData(smart, &log) == kIOReturnSuccess) {
                memcpy(bytes, &log, 512);
                *statusKnown = true;
                *failing = bytes[0] != 0;
                success = true;
            }
            (*smart)->Release(smart);
        }
    } else {
        IOATASMARTInterface **smart = NULL;
        HRESULT query = (*plugin)->QueryInterface(plugin, CFUUIDGetUUIDBytes(kIOATASMARTInterfaceID), (LPVOID *)&smart);
        if (query == S_OK && smart) {
            ATASMARTData log = {0};
            Boolean exceeded = false;
            if ((*smart)->SMARTReturnStatus(smart, &exceeded) == kIOReturnSuccess) {
                *statusKnown = true;
                *failing = exceeded;
            }
            if ((*smart)->SMARTReadData(smart, &log) == kIOReturnSuccess) {
                memcpy(bytes, &log, 512);
                success = true;
            }
            (*smart)->Release(smart);
        }
    }
    IODestroyPlugInInterface(plugin);
    return success;
}
