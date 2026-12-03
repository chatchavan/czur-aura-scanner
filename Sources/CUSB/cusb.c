#include "cusb.h"

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/usb/IOUSBLib.h>
#include <mach/mach_error.h>
#include <stdlib.h>
#include <string.h>

struct cusb_device {
    IOUSBDeviceInterface **intf;
    int opened;
};

static int num_prop(io_service_t s, CFStringRef key, int64_t *out) {
    CFTypeRef v = IORegistryEntryCreateCFProperty(s, key, kCFAllocatorDefault, 0);
    if (!v) return 0;
    int ok = CFGetTypeID(v) == CFNumberGetTypeID() && CFNumberGetValue((CFNumberRef)v, kCFNumberSInt64Type, out);
    CFRelease(v);
    return ok;
}

static void str_prop(io_service_t s, CFStringRef key, char *buf, size_t len) {
    buf[0] = 0;
    CFTypeRef v = IORegistryEntryCreateCFProperty(s, key, kCFAllocatorDefault, 0);
    if (!v) return;
    if (CFGetTypeID(v) == CFStringGetTypeID()) CFStringGetCString((CFStringRef)v, buf, (CFIndex)len, kCFStringEncodingUTF8);
    CFRelease(v);
}

static io_iterator_t matching_iterator(uint16_t vid, uint16_t pid) {
    // IOUSBHostDevice is the class on macOS 10.15+; IOUSBDevice matches older stacks and stays as fallback.
    CFMutableDictionaryRef match = IOServiceMatching("IOUSBHostDevice");
    if (vid) {
        int32_t v = vid;
        CFNumberRef n = CFNumberCreate(NULL, kCFNumberSInt32Type, &v);
        CFDictionarySetValue(match, CFSTR("idVendor"), n);
        CFRelease(n);
    }
    if (pid) {
        int32_t p = pid;
        CFNumberRef n = CFNumberCreate(NULL, kCFNumberSInt32Type, &p);
        CFDictionarySetValue(match, CFSTR("idProduct"), n);
        CFRelease(n);
    }
    io_iterator_t it = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, match, &it) != KERN_SUCCESS) return 0;
    return it;
}

static void fill_info(io_service_t s, cusb_info *info) {
    int64_t v = 0;
    memset(info, 0, sizeof(*info));
    if (num_prop(s, CFSTR("idVendor"), &v)) info->vendor_id = (uint16_t)v;
    if (num_prop(s, CFSTR("idProduct"), &v)) info->product_id = (uint16_t)v;
    if (num_prop(s, CFSTR("locationID"), &v)) info->location_id = (uint32_t)v;
    if (num_prop(s, CFSTR("bcdDevice"), &v)) info->bcd_device = (uint16_t)v;
    str_prop(s, CFSTR("USB Product Name"), info->name, sizeof(info->name));
    if (!info->name[0]) str_prop(s, CFSTR("kUSBProductString"), info->name, sizeof(info->name));
    str_prop(s, CFSTR("USB Serial Number"), info->serial, sizeof(info->serial));
    if (!info->serial[0]) str_prop(s, CFSTR("kUSBSerialNumberString"), info->serial, sizeof(info->serial));
}

int cusb_list(uint16_t vid, uint16_t pid, cusb_info *out, int max) {
    io_iterator_t it = matching_iterator(vid, pid);
    if (!it) return -1;
    int n = 0;
    io_service_t s;
    while ((s = IOIteratorNext(it))) {
        if (n < max && out) fill_info(s, &out[n]);
        n++;
        IOObjectRelease(s);
    }
    IOObjectRelease(it);
    return n;
}

cusb_device *cusb_open(uint16_t vid, uint16_t pid, uint32_t location_id, int32_t *err) {
    *err = kIOReturnNotFound;
    io_iterator_t it = matching_iterator(vid, pid);
    if (!it) return NULL;
    io_service_t s, found = 0;
    while ((s = IOIteratorNext(it))) {
        int64_t loc = 0;
        num_prop(s, CFSTR("locationID"), &loc);
        if (!found && (location_id == 0 || (uint32_t)loc == location_id)) { found = s; continue; }
        IOObjectRelease(s);
    }
    IOObjectRelease(it);
    if (!found) return NULL;

    IOCFPlugInInterface **plugin = NULL;
    SInt32 score = 0;
    kern_return_t kr = IOCreatePlugInInterfaceForService(found, kIOUSBDeviceUserClientTypeID, kIOCFPlugInInterfaceID,
                                                         &plugin, &score);
    IOObjectRelease(found);
    if (kr != KERN_SUCCESS || !plugin) { *err = kr ? kr : kIOReturnError; return NULL; }
    IOUSBDeviceInterface **intf = NULL;
    HRESULT hr = (*plugin)->QueryInterface(plugin, CFUUIDGetUUIDBytes(kIOUSBDeviceInterfaceID), (LPVOID *)&intf);
    IODestroyPlugInInterface(plugin);
    if (hr || !intf) { *err = kIOReturnUnsupported; return NULL; }
    cusb_device *dev = calloc(1, sizeof(*dev));
    dev->intf = intf;
    *err = 0;
    return dev;
}

void cusb_close(cusb_device *dev) {
    if (!dev) return;
    if (dev->opened) (*dev->intf)->USBDeviceClose(dev->intf);
    (*dev->intf)->Release(dev->intf);
    free(dev);
}

int32_t cusb_control(cusb_device *dev, uint8_t type, uint8_t req, uint16_t value, uint16_t index, void *data,
                     uint16_t length, uint32_t *transferred, uint32_t timeout_ms) {
    IOUSBDevRequestTO r;
    memset(&r, 0, sizeof(r));
    r.bmRequestType = type;
    r.bRequest = req;
    r.wValue = value;
    r.wIndex = index;
    r.wLength = length;
    r.pData = data;
    r.noDataTimeout = timeout_ms;
    r.completionTimeout = timeout_ms;
    IOReturn rc = (*dev->intf)->DeviceRequestTO(dev->intf, &r);
    if (transferred) *transferred = r.wLenDone;
    return rc;
}

int32_t cusb_try_open_exclusive(cusb_device *dev) {
    if (dev->opened) return 0;
    IOReturn rc = (*dev->intf)->USBDeviceOpen(dev->intf);
    // Do not keep it: holding the device open could disturb the camera driver's streaming.
    if (rc == kIOReturnSuccess) (*dev->intf)->USBDeviceClose(dev->intf);
    return rc;
}

const char *cusb_error_string(int32_t err) {
    switch (err) {
    case 0: return "success";
    case (int32_t)kIOReturnNotFound: return "not found";
    case (int32_t)kIOReturnExclusiveAccess: return "exclusive access (another driver or app owns it)";
    case (int32_t)kIOReturnNotPrivileged: return "not privileged";
    case (int32_t)kIOReturnTimeout: return "timeout";
    case (int32_t)kIOUSBPipeStalled: return "pipe stalled (request not supported)";
    case (int32_t)kIOUSBTransactionTimeout: return "transaction timeout";
    case (int32_t)kIOReturnNoDevice: return "no device";
    case (int32_t)kIOReturnUnsupported: return "unsupported";
    case (int32_t)kIOReturnNotResponding: return "not responding";
    default: return mach_error_string(err);
    }
}
