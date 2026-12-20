#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <libimobiledevice-glue/socket.h>
#include <libimobiledevice/libimobiledevice.h>
#include <libimobiledevice/restore.h>
#include <plist/plist.h>

#include "vphone_restore_bridge.h"

bool vphone_restore_ap_nonce(const char *udid, uint64_t ecid, uint8_t nonce[32])
{
    const char *address = getenv("USBMUXD_SOCKET_ADDRESS");
    if (!udid || !*udid || !ecid || !nonce || !address || strncmp(address, "UNIX:/", 6)) return false;

    idevice_t device = NULL;
    restored_client_t restore = NULL;
    char *type = NULL;
    plist_t hardware = NULL, owned = NULL;
    bool valid = false;
    if (idevice_new(&device, udid) != IDEVICE_E_SUCCESS ||
        restored_client_new(device, &restore, "idevicerestore") != RESTORE_E_SUCCESS ||
        restored_query_type(restore, &type, NULL) != RESTORE_E_SUCCESS ||
        !type || strcmp(type, "com.apple.mobile.restored") ||
        restored_query_value(restore, "HardwareInfo", &hardware) != RESTORE_E_SUCCESS ||
        !hardware || plist_get_node_type(hardware) != PLIST_DICT) goto out;

    uint64_t actual = 0;
    plist_t chip = plist_dict_get_item(hardware, "UniqueChipID");
    if (!chip || plist_get_node_type(chip) != PLIST_UINT) goto out;
    plist_get_uint_val(chip, &actual);
    if (actual != ecid) goto out;

    plist_t ap = plist_dict_get_item(hardware, "ApNonce");
    if (!ap) {
        restored_get_value(restore, "ApNonce", &owned);
        if (!owned && restored_query_value(restore, "ApNonce", &owned) != RESTORE_E_SUCCESS) goto out;
        ap = owned;
    }
    if (!ap || plist_get_node_type(ap) != PLIST_DATA) goto out;
    uint64_t length = 0;
    const char *bytes = plist_get_data_ptr(ap, &length);
    if (bytes && length == 32 && memcmp(bytes, (const uint8_t[32]){0}, 32)) {
        memcpy(nonce, bytes, 32);
        valid = true;
    }
out:
    free(type);
    plist_free(owned);
    plist_free(hardware);
    if (restore) restored_client_free(restore);
    if (device) idevice_free(device);
    return valid;
}

// The local usbmuxd plist protocol uses a little-endian header on macOS.
struct mux_header {
    uint32_t length, version, message, tag;
};

static bool receive_exact(int fd, void *data, size_t length)
{
    while (length) {
        int n = socket_receive_timeout(fd, data, length, 0, 2000);
        if (n <= 0) return false;
        data = (char *)data + n;
        length -= n;
    }
    return true;
}

// Read the nonce already returned by the VM's ROM during boot. Never fall
// back to the system usbmuxd or send a TSS request with a missing nonce.
bool vphone_restore_sep_nonce(uint64_t ecid, uint8_t nonce[20])
{
    const char *address = getenv("USBMUXD_SOCKET_ADDRESS");
    if (!ecid || !nonce || !address || strncmp(address, "UNIX:/", 6)) return false;
    int fd = socket_connect_unix(address + 5);
    if (fd < 0) return false;

    static const char request[] = "<?xml version=\"1.0\"?><plist version=\"1.0\"><dict>"
        "<key>MessageType</key><string>ReadVPhoneRestoreInfo</string></dict></plist>";
    struct mux_header header = { sizeof(header) + sizeof(request) - 1, 1, 8, 1 };
    char response[1024];
    bool received = socket_send(fd, &header, sizeof(header)) == sizeof(header) &&
        socket_send(fd, request, sizeof(request) - 1) == sizeof(request) - 1 &&
        receive_exact(fd, &header, sizeof(header)) &&
        header.version == 1 && header.message == 8 && header.tag == 1 &&
        header.length > sizeof(header) && header.length <= sizeof(header) + sizeof(response) &&
        receive_exact(fd, response, header.length - sizeof(header));
    socket_close(fd);
    if (!received) return false;

    plist_t info = NULL;
    if (plist_from_xml(response, header.length - sizeof(header), &info) != PLIST_ERR_SUCCESS) return false;
    char expected[17];
    snprintf(expected, sizeof(expected), "%016" PRIX64, ecid);
    uint64_t id_len = 0, hex_len = 0;
    const char *id = plist_get_string_ptr(plist_dict_get_item(info, "ECID"), &id_len);
    const char *hex = plist_get_string_ptr(plist_dict_get_item(info, "SepNonce"), &hex_len);
    bool valid = id && id_len == 16 && !strcmp(id, expected) &&
        hex && hex_len == 40 && strspn(hex, "0123456789abcdefABCDEF") == 40 &&
        strspn(hex, "0") != 40;
    if (valid) {
        for (size_t i = 0; i < 20; ++i) {
            char byte[] = { hex[2 * i], hex[2 * i + 1], 0 };
            nonce[i] = (uint8_t)strtoul(byte, NULL, 16);
        }
    }
    plist_free(info);
    return valid;
}
