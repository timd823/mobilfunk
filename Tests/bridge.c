// What works without an iPhone: everything must answer with an error instead of crashing.

#include "RSBridge.h"

#include <stdio.h>
#include <string.h>

static int failures = 0;

static void check(const char *name, bool ok, const char *detail) {
    printf("%s  %s  %s\n", ok ? "ok  " : "FAIL", name, detail);
    if (!ok) failures++;
}

static bool callback(int kind, const char *text, void *context) {
    (void)kind; (void)text; (void)context;
    return false;
}

int main(void) {
    char err[512] = "";
    rs_bridge_init(3);

    check("log without a session", rs_session_log(NULL, callback, NULL, err, sizeof err) != 0 && err[0], err);

    err[0] = 0;
    const uint8_t junk[] = "junk";
    check("broken pairing", rs_pairing_check(junk, 4, err, sizeof err) != 0 && err[0], err);

    err[0] = 0;
    RSSession *session = NULL;
    check("session with a broken pairing",
          rs_session_open("127.0.0.1", 9, junk, 4, &session, err, sizeof err) != 0 && !session && err[0], err);
    rs_session_close(NULL);

    err[0] = 0;
    RSHeartbeat *heart = NULL;
    check("heartbeat with a broken pairing",
          rs_heartbeat_open("127.0.0.1", 9, junk, 4, &heart, err, sizeof err) != 0 && !heart && err[0], err);

    err[0] = 0;
    RSPairHost *host = NULL;
    int rc = rs_pair_host_create("Funkblick", NULL, &host, err, sizeof err);
    size_t len = 0;
    check("pairing can be offered", rc == 0 && host && rs_pair_host_port(host) && rs_pair_host_txt(host, &len) && len, err);
    if (host) rs_pair_host_free(host);

    check("closed port", rs_port_check("127.0.0.1", 9, 0, 500) != RS_PORT_OK, "");
    return failures ? 1 : 0;
}
