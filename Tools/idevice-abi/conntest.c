#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <arpa/inet.h>
#include <netinet/in.h>
#include "idevice.h"

static struct IdeviceProviderHandle *mk(const uint8_t *b, size_t n, const char *ip) {
    struct IdevicePairingFile *pf = NULL;
    struct IdeviceFfiError *e = idevice_pairing_file_from_bytes(b, n, &pf);
    if (e) { printf("pairing parse failed code=%d %s\n", e->code, e->message); exit(1); }
    struct sockaddr_in a; memset(&a, 0, sizeof a);
    a.sin_family = AF_INET; a.sin_port = htons(LOCKDOWN_PORT); inet_pton(AF_INET, ip, &a.sin_addr);
    struct IdeviceProviderHandle *p = NULL;
    e = idevice_tcp_provider_new((const idevice_sockaddr *)&a, pf, "t", &p);
    if (e) { printf("provider failed code=%d %s\n", e->code, e->message); exit(1); }
    return p;
}
#define SHOW(name, call) do { struct IdeviceFfiError *e = (call); \
    if (e) { printf("%-28s -> code=%d msg=%s\n", name, e->code, e->message); idevice_error_free(e); } \
    else printf("%-28s -> OK\n", name); } while (0)

int main(int argc, char **argv) {
    FILE *f = fopen(argv[1], "rb"); fseek(f,0,SEEK_END); long n = ftell(f); rewind(f);
    uint8_t *b = malloc(n); fread(b,1,n,f); fclose(f);
    const char *ip = argv[2];
    struct IdeviceProviderHandle *p = mk(b, n, ip);
    struct CoreDeviceProxyHandle *cdp = NULL; SHOW("core_device_proxy_connect", core_device_proxy_connect(p, &cdp));
    struct HeartbeatClientHandle *hb = NULL;  SHOW("heartbeat_connect", heartbeat_connect(p, &hb));
    struct LockdowndClientHandle *ld = NULL;  SHOW("lockdownd_connect", lockdownd_connect(p, &ld));
    struct ImageMounterHandle *im = NULL;     SHOW("image_mounter_connect", image_mounter_connect(p, &im));
    idevice_provider_free(p);
    return 0;
}
