// Only included by RSBridge.c.
// The simulator has no tunnel, no pairing and no modem. The app feeds itself with made-up log
// lines there (see LogStream.swift), so these functions only have to exist.

#include <stdio.h>

static int rs_unavailable(char *err, size_t err_len) {
    if (err != NULL && err_len > 0) snprintf(err, err_len, "not available in the simulator");
    return -1;
}

void rs_bridge_init(uint64_t s) { (void)s; }
int rs_port_check(const char *ip, uint16_t p, int t, unsigned ms) { (void)ip; (void)p; (void)t; (void)ms; return RS_PORT_FAILED; }
uint16_t rs_port_find(const char *ip, uint16_t a, uint16_t b, unsigned ms) { (void)ip; (void)a; (void)b; (void)ms; return 0; }
int rs_pairing_check(const uint8_t *p, size_t n, char *e, size_t l) { (void)p; (void)n; return rs_unavailable(e, l); }
int rs_session_open(const char *ip, uint16_t port, const uint8_t *p, size_t n, RSSession **o, char *e, size_t l) { (void)ip; (void)port; (void)p; (void)n; *o = NULL; return rs_unavailable(e, l); }
int rs_session_log(RSSession *s, rs_log_cb cb, void *c, char *e, size_t l) { (void)s; (void)cb; (void)c; return rs_unavailable(e, l); }
void rs_session_close(RSSession *s) { (void)s; }
int rs_heartbeat_open(const char *ip, uint16_t port, const uint8_t *p, size_t n, RSHeartbeat **o, char *e, size_t l) { (void)ip; (void)port; (void)p; (void)n; *o = NULL; return rs_unavailable(e, l); }
int rs_heartbeat_tick(RSHeartbeat *h, uint64_t *i, char *e, size_t l) { (void)h; (void)i; return rs_unavailable(e, l); }
void rs_heartbeat_close(RSHeartbeat *h) { (void)h; }
int rs_pair_host_create(const char *name, const char *ip, RSPairHost **o, char *e, size_t l) { (void)name; (void)ip; *o = NULL; return rs_unavailable(e, l); }
uint16_t rs_pair_host_port(const RSPairHost *h) { (void)h; return 0; }
const char *rs_pair_host_service_id(const RSPairHost *h) { (void)h; return NULL; }
const uint8_t *rs_pair_host_txt(const RSPairHost *h, size_t *n) { (void)h; if (n) *n = 0; return NULL; }
int rs_pair_host_run(RSPairHost *h, unsigned t, unsigned c, rs_pair_event_cb cb, void *x, uint8_t **p, size_t *n, char *d, size_t dl, char *e, size_t l) { (void)h; (void)t; (void)c; (void)cb; (void)x; (void)p; (void)n; (void)d; (void)dl; return rs_unavailable(e, l); }
void rs_pair_host_cancel(RSPairHost *h) { (void)h; }
void rs_pair_host_free(RSPairHost *h) { (void)h; }
void rs_pair_data_free(uint8_t *d, size_t n) { (void)d; (void)n; }
