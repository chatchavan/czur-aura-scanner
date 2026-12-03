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

/// Text for an IOReturn (static string).
const char *cusb_error_string(int32_t err);

#endif
