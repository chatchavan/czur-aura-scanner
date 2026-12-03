// Thin C layer over IOKit's IOUSBLib so Swift does not have to drive COM-style plug-in interfaces.
// Only control requests on endpoint 0 (no interface claim), which do not need the device to be opened exclusively.
#ifndef CUSB_H
#define CUSB_H

#include <stdint.h>
#include <stddef.h>

typedef struct cusb_device cusb_device;

typedef struct {
    uint16_t vendor_id;
    uint16_t product_id;
    uint32_t location_id;
    uint16_t bcd_device;
    char name[128];
    char serial[128];
} cusb_info;

/// Lists USB devices (vendor_id 0 = any). Writes up to max entries, returns the total found (or -1 on error).
int cusb_list(uint16_t vendor_id, uint16_t product_id, cusb_info *out, int max);

/// Opens a handle for control requests to the first device matching vid/pid (location_id 0 = any).
/// Returns NULL and sets *err (an IOReturn) when not found or the plug-in cannot be created.
cusb_device *cusb_open(uint16_t vendor_id, uint16_t product_id, uint32_t location_id, int32_t *err);
void cusb_close(cusb_device *dev);

/// A control request on endpoint 0. Returns an IOReturn (0 = success); *transferred gets the byte count.
int32_t cusb_control(cusb_device *dev, uint8_t bm_request_type, uint8_t b_request, uint16_t w_value,
                     uint16_t w_index, void *data, uint16_t w_length, uint32_t *transferred, uint32_t timeout_ms);

/// Tries USBDeviceOpen (exclusive) and closes again right away. Returns the IOReturn; for diagnostics only.
int32_t cusb_try_open_exclusive(cusb_device *dev);

/// Captures the device from its kernel / DriverKit drivers (capture=1) or gives it back (capture=0) via
/// USBDeviceReEnumerate. Capture needs root (or the com.apple.vm.device-access entitlement); the device re-enumerates.
int32_t cusb_reenumerate_capture(cusb_device *dev, int capture);

/// USBDeviceOpenSeize, then sets configuration 1 when the device is unconfigured.
int32_t cusb_open_device_configure(cusb_device *dev);

typedef struct cusb_interface cusb_interface;

/// Opens interface `number` of the device for pipe I/O (USBInterfaceOpen; seize = USBInterfaceOpenSeize).
/// Returns NULL and sets *err (e.g. kIOReturnExclusiveAccess when the camera driver holds it).
cusb_interface *cusb_open_interface(cusb_device *dev, uint8_t number, int seize, int32_t *err);
void cusb_close_interface(cusb_interface *i);

/// Reads from the IN pipe with endpoint address `ep` (e.g. 0x81). Returns an IOReturn; *len in = buffer size, out = bytes.
/// timeout_ms 0 = wait forever (interrupt pipes only accept timeouts on bulk; for interrupt the call waits).
int32_t cusb_read_pipe(cusb_interface *i, uint8_t ep, void *buf, uint32_t *len, uint32_t timeout_ms);

/// Text for an IOReturn (static string).
const char *cusb_error_string(int32_t err);

#endif
