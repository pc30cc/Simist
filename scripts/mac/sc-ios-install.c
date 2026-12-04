/*
 * sc-ios-install — install a development-signed .ipa on the single USB-connected iOS device
 * through the lockdown `installation_proxy` service, and optionally verify the bundle id.
 *
 * Why this exists: Xcode 26.4 / devicectl refuse to install on iPhone19,7 (iOS 27.2.1) because
 * the host's personalized developer disk image has no variant for that board (RISKS R19,
 * TEST_RESULTS 2026-12-04 #43, #55). App installation itself does not need the developer disk
 * image; only debugging/launch services do. This tool uses the public lockdown services
 * (AFC upload to PublicStaging + installation_proxy) via the libimobiledevice library the owner
 * already has on the Mac (Homebrew). It installs nothing on the Mac and changes no signing:
 * the .ipa must already be signed by Xcode with the owner's team.
 *
 * Privacy: prints no UDID, serial or device name. Picks the device only if exactly one is
 * connected over USB.
 *
 * Build (macOS):  clang -O2 -Wall -o sc-ios-install sc-ios-install.c \
 *                   -I/usr/local/include -L/usr/local/lib -limobiledevice-1.0 -lplist-2.0
 * Usage:          sc-ios-install install <path.ipa>
 *                 sc-ios-install verify <bundle-id>
 * Exit codes:     0 ok, 1 fail, 2 usage, 3 no single USB device.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <libimobiledevice/libimobiledevice.h>
#include <libimobiledevice/afc.h>
#include <libimobiledevice/installation_proxy.h>
#include <plist/plist.h>

static const char *LABEL = "sc-ios-install";
static const char *STAGING_DIR = "PublicStaging";
static const char *STAGING_PATH = "PublicStaging/sc-companion.ipa";

static volatile int g_done = 0;
static volatile int g_failed = 0;

static int open_single_usb_device(idevice_t *out) {
    idevice_info_t *list = NULL;
    int count = 0, usb = 0, pick = -1;
    if (idevice_get_device_list_extended(&list, &count) != IDEVICE_E_SUCCESS) {
        fprintf(stderr, "error: cannot list devices (usbmuxd)\n");
        return 3;
    }
    for (int i = 0; i < count; i++) {
        if (list[i]->conn_type == CONNECTION_USBMUXD) { usb++; pick = i; }
    }
    if (usb != 1) {
        fprintf(stderr, "error: need exactly one USB-connected device, found %d\n", usb);
        idevice_device_list_extended_free(list);
        return 3;
    }
    idevice_error_t e = idevice_new_with_options(out, list[pick]->udid, IDEVICE_LOOKUP_USBMUX);
    idevice_device_list_extended_free(list);
    if (e != IDEVICE_E_SUCCESS) { fprintf(stderr, "error: cannot open device (%d)\n", e); return 1; }
    return 0;
}

static void status_cb(plist_t command, plist_t status, void *user) {
    (void)command; (void)user;
    char *ename = NULL, *edesc = NULL; uint64_t ecode = 0;
    if (instproxy_status_get_error(status, &ename, &edesc, &ecode) != INSTPROXY_E_SUCCESS) {
        fprintf(stderr, "install error: %s (%s) code %llu\n", ename ? ename : "?",
                edesc ? edesc : "", (unsigned long long)ecode);
        free(ename); free(edesc);
        g_failed = 1; g_done = 1;
        return;
    }
    char *name = NULL; int pct = -1;
    instproxy_status_get_name(status, &name);
    instproxy_status_get_percent_complete(status, &pct);
    if (name) {
        if (pct >= 0) printf("status: %s (%d%%)\n", name, pct); else printf("status: %s\n", name);
        if (strcmp(name, "Complete") == 0) g_done = 1;
        free(name);
    }
    fflush(stdout);
}

static int upload(idevice_t dev, const char *local) {
    afc_client_t afc = NULL;
    if (afc_client_start_service(dev, &afc, LABEL) != AFC_E_SUCCESS) {
        fprintf(stderr, "error: cannot start AFC\n"); return 1;
    }
    afc_make_directory(afc, STAGING_DIR);
    FILE *f = fopen(local, "rb");
    if (!f) { perror("open ipa"); afc_client_free(afc); return 1; }
    uint64_t h = 0;
    if (afc_file_open(afc, STAGING_PATH, AFC_FOPEN_WRONLY, &h) != AFC_E_SUCCESS) {
        fprintf(stderr, "error: cannot create staging file\n"); fclose(f); afc_client_free(afc); return 1;
    }
    char buf[65536]; size_t n; unsigned long long total = 0; int rc = 0;
    while ((n = fread(buf, 1, sizeof buf, f)) > 0) {
        size_t off = 0;
        while (off < n) {
            uint32_t w = 0;
            if (afc_file_write(afc, h, buf + off, (uint32_t)(n - off), &w) != AFC_E_SUCCESS || w == 0) {
                fprintf(stderr, "error: AFC write failed\n"); rc = 1; break;
            }
            off += w;
        }
        if (rc) break;
        total += n;
    }
    afc_file_close(afc, h);
    fclose(f);
    afc_client_free(afc);
    if (!rc) printf("uploaded: %llu bytes\n", total);
    return rc;
}

static int do_install(const char *ipa) {
    idevice_t dev = NULL;
    int rc = open_single_usb_device(&dev);
    if (rc) return rc;
    if ((rc = upload(dev, ipa))) { idevice_free(dev); return rc; }
    instproxy_client_t ipc = NULL;
    if (instproxy_client_start_service(dev, &ipc, LABEL) != INSTPROXY_E_SUCCESS) {
        fprintf(stderr, "error: cannot start installation_proxy\n"); idevice_free(dev); return 1;
    }
    plist_t opts = instproxy_client_options_new();
    instproxy_error_t e = instproxy_install(ipc, STAGING_PATH, opts, status_cb, NULL);
    instproxy_client_options_free(opts);
    if (e != INSTPROXY_E_SUCCESS) { fprintf(stderr, "error: install request failed (%d)\n", e); g_failed = 1; g_done = 1; }
    for (int i = 0; i < 1800 && !g_done; i++) usleep(100000);   /* up to 180 s */
    if (!g_done) { fprintf(stderr, "error: install timed out\n"); g_failed = 1; }
    instproxy_client_free(ipc);
    idevice_free(dev);
    return g_failed ? 1 : 0;
}

static int do_verify(const char *bundle_id) {
    idevice_t dev = NULL;
    int rc = open_single_usb_device(&dev);
    if (rc) return rc;
    instproxy_client_t ipc = NULL;
    if (instproxy_client_start_service(dev, &ipc, LABEL) != INSTPROXY_E_SUCCESS) {
        fprintf(stderr, "error: cannot start installation_proxy\n"); idevice_free(dev); return 1;
    }
    const char *ids[] = { bundle_id, NULL };
    plist_t result = NULL;
    rc = 1;
    if (instproxy_lookup(ipc, ids, NULL, &result) == INSTPROXY_E_SUCCESS && result) {
        plist_t app = plist_dict_get_item(result, bundle_id);
        if (app) {
            const char *keys[] = { "CFBundleIdentifier", "CFBundleShortVersionString", "CFBundleVersion",
                                   "ApplicationType", "SignerIdentity", NULL };
            for (int i = 0; keys[i]; i++) {
                plist_t v = plist_dict_get_item(app, keys[i]);
                char *s = NULL;
                if (v && plist_get_node_type(v) == PLIST_STRING) plist_get_string_val(v, &s);
                /* SignerIdentity can contain the signer's name/email: report presence only. */
                if (strcmp(keys[i], "SignerIdentity") == 0) printf("%s: %s\n", keys[i], s ? "present" : "absent");
                else printf("%s: %s\n", keys[i], s ? s : "-");
                free(s);
            }
            rc = 0;
        } else {
            printf("not installed: %s\n", bundle_id);
        }
        plist_free(result);
    } else {
        fprintf(stderr, "error: lookup failed\n");
    }
    instproxy_client_free(ipc);
    idevice_free(dev);
    return rc;
}

int main(int argc, char **argv) {
    if (argc == 3 && strcmp(argv[1], "install") == 0) return do_install(argv[2]);
    if (argc == 3 && strcmp(argv[1], "verify") == 0) return do_verify(argv[2]);
    fprintf(stderr, "usage: %s install <path.ipa> | verify <bundle-id>\n", argv[0]);
    return 2;
}
