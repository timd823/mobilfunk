// Small C layer over the idevice FFI, taken from RouteSim. See RSBridge.h.

#include "RSBridge.h"

#ifdef __APPLE__
#include <TargetConditionals.h>
#endif

#if TARGET_OS_SIMULATOR
#include "RSBridgeSimulator.h"
#else

#include "idevice.h"

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <ifaddrs.h>
#include <netinet/in.h>
#include <poll.h>
#include <pthread.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct RSSession {
    AdapterHandle *adapter;
    RsdHandshakeHandle *handshake;
};

struct RSHeartbeat {
    HeartbeatClientHandle *client;
    // The tunnel the client runs over.
    AdapterHandle *adapter;
    RsdHandshakeHandle *handshake;
};

static pthread_once_t rs_init_once = PTHREAD_ONCE_INIT;

static void rs_init_logger(void) {
    idevice_init_logger(ErrorLevel, Disabled, NULL);
}

static volatile uint64_t rs_timeout_s = 10;

void rs_bridge_init(uint64_t timeout_seconds) {
    pthread_once(&rs_init_once, rs_init_logger);
    rs_timeout_s = timeout_seconds > 0 ? timeout_seconds : 10;
    idevice_set_global_timeout(rs_timeout_s);
}

static void rs_write_err(char *err, size_t err_len, const char *step, const char *msg) {
    if (err == NULL || err_len == 0) {
        return;
    }
    snprintf(err, err_len, "%s: %s", step, msg ? msg : "unknown error");
}

/// Converts an FFI error into a return code + message and frees it.
static int rs_take_err(IdeviceFfiError *e, char *err, size_t err_len, const char *step) {
    if (e == NULL) {
        return 0;
    }
    int code = e->code != 0 ? e->code : -1;
    char msg[256];
    snprintf(msg, sizeof msg, "%s (code %d)", e->message ? e->message : "error", (int)e->code);
    rs_write_err(err, err_len, step, msg);
    idevice_error_free(e);
    return code;
}

static int rs_probe_once(const struct sockaddr_in *addr, const char *tunnel_ip, int timeout_ms,
                         char *err, size_t err_len) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) {
        rs_write_err(err, err_len, "network", strerror(errno));
        return -1;
    }
    if (tunnel_ip != NULL && !rs_net_bind(fd, tunnel_ip)) {
        close(fd);
        return -4;
    }
    int flags = fcntl(fd, F_GETFL, 0);
    fcntl(fd, F_SETFL, flags | O_NONBLOCK);
#ifdef SO_NOSIGPIPE
    int one = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof one);
#endif
    int rc = connect(fd, (const struct sockaddr *)addr, sizeof *addr);
    if (rc != 0 && errno == EINPROGRESS) {
        struct pollfd pfd = {.fd = fd, .events = POLLOUT};
        rc = poll(&pfd, 1, timeout_ms);
        if (rc == 0) {
            close(fd);
            rs_write_err(err, err_len, "network",
                         "device not reachable (timeout) - is LocalDevVPN connected?");
            return -2;
        }
        int so_err = 0;
        socklen_t len = sizeof so_err;
        if (rc < 0 || getsockopt(fd, SOL_SOCKET, SO_ERROR, &so_err, &len) != 0 || so_err != 0) {
            char msg[160];
            snprintf(msg, sizeof msg, "device not reachable (%s) - is LocalDevVPN connected?",
                     strerror(so_err ? so_err : errno));
            close(fd);
            rs_write_err(err, err_len, "network", msg);
            return -3;
        }
    } else if (rc != 0) {
        char msg[160];
        snprintf(msg, sizeof msg, "device not reachable (%s) - is LocalDevVPN connected?",
                 strerror(errno));
        close(fd);
        rs_write_err(err, err_len, "network", msg);
        return -3;
    }
    close(fd);
    return 0;
}

/// Quick TCP reachability check. The OS connect timeout can be minutes when the
/// VPN is off; this fails within `timeout_ms` instead. Like the tunnel itself it tries the
/// VPN interface first and then the normal routing.
static int rs_probe(const struct sockaddr_in *addr, const char *ip, int timeout_ms, char *err,
                    size_t err_len) {
    if (rs_probe_once(addr, ip, timeout_ms / 2, err, err_len) == 0) {
        return 0;
    }
    return rs_probe_once(addr, NULL, timeout_ms, err, err_len);
}

int rs_port_check(const char *ip, uint16_t port, int through_tunnel, unsigned timeout_ms) {
    return rs_net_check(ip, port, through_tunnel != 0, timeout_ms);
}

uint16_t rs_port_find(const char *ip, uint16_t first, uint16_t last, unsigned budget_ms) {
    return rs_net_find_port(ip, first, last, budget_ms);
}

int rs_pairing_check(const uint8_t *pairing, size_t pairing_len, char *err, size_t err_len) {
    if (pairing == NULL || pairing_len == 0) {
        rs_write_err(err, err_len, "pairing", "empty file");
        return -1;
    }
    RpPairingFileHandle *rp = NULL;
    int rc = rs_take_err(rp_pairing_file_from_bytes(pairing, pairing_len, &rp), err, err_len,
                         "pairing");
    if (rp != NULL) {
        rp_pairing_file_free(rp);
    }
    return rc;
}

static int rs_parse_ip(const char *ip, uint16_t port, struct sockaddr_in *addr, char *err,
                       size_t err_len) {
    memset(addr, 0, sizeof *addr);
#ifdef __APPLE__
    addr->sin_len = sizeof *addr;
#endif
    addr->sin_family = AF_INET;
    addr->sin_port = htons(port);
    if (ip == NULL || inet_pton(AF_INET, ip, &addr->sin_addr) != 1) {
        rs_write_err(err, err_len, "setup", "invalid IPv4 address");
        return -1;
    }
    return 0;
}

/// One tunnel_create_rppairing call on its own thread. The RPPairing handshake has
/// no read timeout of its own, so a device that accepts but never answers would
/// block forever; the caller waits a bounded time and abandons the job instead.
typedef struct {
    pthread_mutex_t lock;
    pthread_cond_t cond;
    int done;
    int abandoned;
    struct sockaddr_in addr;
    char label[64];
    RpPairingFileHandle *rp;
    AdapterHandle *adapter;
    RsdHandshakeHandle *handshake;
    IdeviceFfiError *error;
} RSRpJob;

static void rs_rp_job_free(RSRpJob *job) {
    if (job->rp) rp_pairing_file_free(job->rp);
    if (job->handshake) rsd_handshake_free(job->handshake);
    if (job->adapter) adapter_free(job->adapter);
    if (job->error) idevice_error_free(job->error);
    pthread_mutex_destroy(&job->lock);
    pthread_cond_destroy(&job->cond);
    free(job);
}

static void *rs_rp_worker(void *arg) {
    RSRpJob *job = arg;
    AdapterHandle *adapter = NULL;
    RsdHandshakeHandle *handshake = NULL;
    IdeviceFfiError *e = tunnel_create_rppairing((const idevice_sockaddr *)&job->addr,
                                                 sizeof job->addr, job->label, job->rp, NULL,
                                                 NULL, &adapter, &handshake);
    pthread_mutex_lock(&job->lock);
    job->adapter = adapter;
    job->handshake = handshake;
    job->error = e;
    job->done = 1;
    int abandoned = job->abandoned;
    pthread_cond_signal(&job->cond);
    pthread_mutex_unlock(&job->lock);
    if (abandoned) {
        rs_rp_job_free(job);
    }
    return NULL;
}

/// RemotePairing: TCP -> RPPairing verify -> TLS-PSK
/// tunnel -> RSD. Both outputs are owned by the caller.
static int rs_rp_tunnel(const char *ip, uint16_t port, const uint8_t *pairing,
                        size_t pairing_len, const char *label, AdapterHandle **adapter,
                        RsdHandshakeHandle **handshake, char *err, size_t err_len) {
    *adapter = NULL;
    *handshake = NULL;
    struct sockaddr_in addr;
    if (rs_parse_ip(ip, port ? port : RS_RP_DEFAULT_PORT, &addr, err, err_len) != 0) {
        return -1;
    }
    RpPairingFileHandle *rp = NULL;
    int rc = rs_take_err(rp_pairing_file_from_bytes(pairing, pairing_len, &rp), err, err_len,
                         "pairing");
    if (rc != 0) {
        return rc;
    }
    rc = rs_probe(&addr, ip, 4000, err, err_len);
    if (rc != 0) {
        rp_pairing_file_free(rp);
        return rc;
    }

    RSRpJob *job = calloc(1, sizeof *job);
    if (job == NULL) {
        rp_pairing_file_free(rp);
        rs_write_err(err, err_len, "setup", "out of memory");
        return -1;
    }
    pthread_mutex_init(&job->lock, NULL);
    pthread_cond_init(&job->cond, NULL);
    job->addr = addr;
    job->rp = rp;
    snprintf(job->label, sizeof job->label, "%s", label);

    pthread_t thread;
    pthread_attr_t attr;
    pthread_attr_init(&attr);
    pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
    if (pthread_create(&thread, &attr, rs_rp_worker, job) != 0) {
        pthread_attr_destroy(&attr);
        rs_rp_job_free(job);
        rs_write_err(err, err_len, "setup", "could not start tunnel thread");
        return -1;
    }
    pthread_attr_destroy(&attr);

    struct timespec deadline;
    clock_gettime(CLOCK_REALTIME, &deadline);
    deadline.tv_sec += (time_t)(rs_timeout_s + 5);

    pthread_mutex_lock(&job->lock);
    while (!job->done) {
        if (pthread_cond_timedwait(&job->cond, &job->lock, &deadline) == ETIMEDOUT) {
            break;
        }
    }
    if (!job->done) {
        // The worker frees the job when the call finally returns.
        job->abandoned = 1;
        pthread_mutex_unlock(&job->lock);
        rs_write_err(err, err_len, "remote pairing tunnel",
                     "no answer from the iPhone (timeout) - LocalDevVPN on, right port?");
        return -4;
    }
    pthread_mutex_unlock(&job->lock);

    if (job->error != NULL) {
        IdeviceFfiError *e = job->error;
        job->error = NULL;
        rc = rs_take_err(e, err, err_len, "remote pairing tunnel (still paired?)");
    } else if (job->adapter == NULL || job->handshake == NULL) {
        rs_write_err(err, err_len, "remote pairing tunnel", "no tunnel handles returned");
        rc = -1;
    } else {
        *adapter = job->adapter;
        *handshake = job->handshake;
        job->adapter = NULL;
        job->handshake = NULL;
        rc = 0;
    }
    rs_rp_job_free(job);
    return rc;
}

int rs_session_open(const char *ip, uint16_t rp_port, const uint8_t *pairing,
                    size_t pairing_len, RSSession **out, char *err, size_t err_len) {
    if (out == NULL) {
        rs_write_err(err, err_len, "setup", "null output");
        return -1;
    }
    *out = NULL;
    if (ip == NULL || pairing == NULL || pairing_len == 0) {
        rs_write_err(err, err_len, "setup", "missing IP address or pairing");
        return -1;
    }

    RSSession *s = calloc(1, sizeof *s);
    if (s == NULL) {
        rs_write_err(err, err_len, "setup", "out of memory");
        return -1;
    }
    int rc = rs_rp_tunnel(ip, rp_port, pairing, pairing_len, "Funkblick", &s->adapter,
                          &s->handshake, err, err_len);
    if (rc != 0) {
        rs_session_close(s);
        return rc;
    }
    *out = s;
    return 0;
}

void rs_session_close(RSSession *s) {
    if (s == NULL) {
        return;
    }
    if (s->handshake) rsd_handshake_free(s->handshake);
    if (s->adapter) adapter_free(s->adapter);
    free(s);
}

int rs_session_log(RSSession *s, rs_log_cb callback, void *context, char *err, size_t err_len) {
    if (s == NULL || callback == NULL) {
        rs_write_err(err, err_len, "system log", "not connected");
        return -1;
    }
    return rs_take_err(rs_log_run(s->adapter, s->handshake, callback, context), err, err_len,
                       "system log");
}

int rs_heartbeat_open(const char *ip, uint16_t rp_port, const uint8_t *pairing,
                      size_t pairing_len, RSHeartbeat **out, char *err, size_t err_len) {
    if (out == NULL) {
        rs_write_err(err, err_len, "setup", "null output");
        return -1;
    }
    *out = NULL;

    RSHeartbeat *hb = calloc(1, sizeof *hb);
    if (hb == NULL) {
        rs_write_err(err, err_len, "setup", "out of memory");
        return -1;
    }
    int rc = rs_rp_tunnel(ip, rp_port, pairing, pairing_len, "Funkblick-Heartbeat", &hb->adapter,
                          &hb->handshake, err, err_len);
    if (rc == 0) {
        rc = rs_take_err(heartbeat_connect_rsd(hb->adapter, hb->handshake, &hb->client), err,
                         err_len, "heartbeat");
    }
    if (rc != 0) {
        rs_heartbeat_close(hb);
        return rc;
    }
    *out = hb;
    return 0;
}

int rs_heartbeat_tick(RSHeartbeat *hb, uint64_t *interval, char *err, size_t err_len) {
    if (hb == NULL || hb->client == NULL || interval == NULL) {
        rs_write_err(err, err_len, "heartbeat", "not connected");
        return -1;
    }
    uint64_t next = *interval;
    // Give the device some slack beyond the interval it asked for.
    int rc = rs_take_err(heartbeat_get_marco(hb->client, *interval + 10, &next), err, err_len,
                         "heartbeat marco");
    if (rc != 0) {
        return rc;
    }
    *interval = next > 0 ? next : 15;
    return rs_take_err(heartbeat_send_polo(hb->client), err, err_len, "heartbeat polo");
}

void rs_heartbeat_close(RSHeartbeat *hb) {
    if (hb == NULL) {
        return;
    }
    if (hb->client) heartbeat_client_free(hb->client);
    if (hb->handshake) rsd_handshake_free(hb->handshake);
    if (hb->adapter) adapter_free(hb->adapter);
    free(hb);
}

// MARK: - Pairing by code (this app is the "pairable host", the iPhone connects to it)

/// Time between connecting and asking for the code. iOS may want the user to confirm first.
#define RS_PAIR_HELLO_SECONDS 120
#define RS_PAIR_MAX_WRONG_CODES 5
// IdeviceError::RemotePairing / RemotePairingError::SrpAuthFailed in idevice.
#define RS_IDEVICE_ERR_REMOTE_PAIRING 103
#define RS_IDEVICE_SUB_SRP_AUTH_FAILED 6

struct RSPairHost {
    PairableHostHandle *handle;
    char *service_id;
    uint8_t *txt;
    uintptr_t txt_len;
    int listener;
    uint16_t port;
    struct in_addr device_ip; // s_addr 0 = none
    int cancel_pipe[2];       // a byte in here = cancelled; it is never drained
};

static int64_t rs_now_ms(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (int64_t)t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

static int rs_pair_fail_errno(const char *step, char *err, size_t err_len) {
    rs_write_err(err, err_len, step, strerror(errno));
    return -1;
}

static int rs_pair_listen(RSPairHost *h, char *err, size_t err_len) {
    h->listener = socket(AF_INET, SOCK_STREAM, 0);
    if (h->listener < 0) {
        return rs_pair_fail_errno("pairing listener", err, err_len);
    }
    struct sockaddr_in addr;
    memset(&addr, 0, sizeof addr);
#ifdef __APPLE__
    addr.sin_len = sizeof addr;
#endif
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_ANY);
    socklen_t len = sizeof addr;
    if (bind(h->listener, (struct sockaddr *)&addr, sizeof addr) != 0 ||
        listen(h->listener, 4) != 0 ||
        getsockname(h->listener, (struct sockaddr *)&addr, &len) != 0) {
        return rs_pair_fail_errno("pairing listener", err, err_len);
    }
    // accept() must not block when a client is gone again after poll().
    fcntl(h->listener, F_SETFL, fcntl(h->listener, F_GETFL, 0) | O_NONBLOCK);
    h->port = ntohs(addr.sin_port);
    return 0;
}

int rs_pair_host_create(const char *name, const char *device_ip, RSPairHost **out, char *err,
                        size_t err_len) {
    if (out == NULL || name == NULL || name[0] == '\0') {
        rs_write_err(err, err_len, "pairing setup", "missing name or output");
        return -1;
    }
    *out = NULL;
    RSPairHost *h = calloc(1, sizeof *h);
    if (h == NULL) {
        rs_write_err(err, err_len, "pairing setup", "out of memory");
        return -1;
    }
    h->listener = h->cancel_pipe[0] = h->cancel_pipe[1] = -1;
    if (device_ip != NULL && inet_pton(AF_INET, device_ip, &h->device_ip) != 1) {
        h->device_ip.s_addr = 0;
    }

    // Model NULL = a Mac identifier: iOS only offers to pair with computers. Not pinless,
    // so the user has to confirm with a random code.
    int rc = rs_take_err(pairable_host_prepare(name, NULL, false, &h->handle, &h->service_id,
                                               &h->txt, &h->txt_len, NULL),
                         err, err_len, "pairing setup");
    if (rc == 0 && pipe(h->cancel_pipe) != 0) {
        rc = rs_pair_fail_errno("pairing setup", err, err_len);
    }
    if (rc == 0) {
        rc = rs_pair_listen(h, err, err_len);
    }
    if (rc != 0) {
        rs_pair_host_free(h);
        return rc;
    }
    *out = h;
    return 0;
}

uint16_t rs_pair_host_port(const RSPairHost *h) { return h ? h->port : 0; }

const char *rs_pair_host_service_id(const RSPairHost *h) { return h ? h->service_id : NULL; }

const uint8_t *rs_pair_host_txt(const RSPairHost *h, size_t *len) {
    if (len != NULL) {
        *len = h ? h->txt_len : 0;
    }
    return h ? h->txt : NULL;
}

void rs_pair_host_cancel(RSPairHost *h) {
    if (h != NULL) {
        ssize_t ignored = write(h->cancel_pipe[1], "x", 1);
        (void)ignored;
    }
}

void rs_pair_host_free(RSPairHost *h) {
    if (h == NULL) {
        return;
    }
    if (h->listener >= 0) close(h->listener);
    if (h->cancel_pipe[0] >= 0) close(h->cancel_pipe[0]);
    if (h->cancel_pipe[1] >= 0) close(h->cancel_pipe[1]);
    if (h->service_id) idevice_string_free(h->service_id);
    if (h->txt) idevice_data_free(h->txt, h->txt_len);
    if (h->handle) pairable_host_free(h->handle);
    free(h);
}

void rs_pair_data_free(uint8_t *data, size_t len) {
    if (data != NULL) {
        idevice_data_free(data, len);
    }
}

static int rs_pair_cancelled(const RSPairHost *h) {
    struct pollfd p = {.fd = h->cancel_pipe[0], .events = POLLIN};
    return poll(&p, 1, 0) > 0;
}

/// Is the other end of this connection this very phone? Pairing files are only useful for
/// the phone itself, and nobody else on the Wi-Fi should get to see the code prompt.
static int rs_pair_is_self(const RSPairHost *h, const struct sockaddr_in *peer) {
    if ((ntohl(peer->sin_addr.s_addr) >> 24) == 127) {
        return 1;
    }
    if (h->device_ip.s_addr != 0 && peer->sin_addr.s_addr == h->device_ip.s_addr) {
        return 1;
    }
    struct ifaddrs *list = NULL;
    if (getifaddrs(&list) != 0) {
        return 0;
    }
    int found = 0;
    for (struct ifaddrs *i = list; i != NULL && !found; i = i->ifa_next) {
        if (i->ifa_addr != NULL && i->ifa_addr->sa_family == AF_INET) {
            struct sockaddr_in own;
            memcpy(&own, i->ifa_addr, sizeof own);
            found = own.sin_addr.s_addr == peer->sin_addr.s_addr;
        }
    }
    freeifaddrs(list);
    return found;
}

/// pairable_host_accept_fd has neither a timeout nor a cancel. This thread watches one
/// attempt and shuts the socket down when it was cancelled or took too long, which makes
/// the pairing call return.
typedef struct {
    pthread_mutex_t lock;
    RSPairHost *host;
    int fd;
    int finished_pipe[2];
    int64_t deadline_ms; // moved further once the code is shown
    int64_t total_deadline_ms;
    unsigned code_seconds;
    int code_shown;
    int timed_out;
    rs_pair_event_cb callback;
    void *context;
} RSPairAttempt;

static void *rs_pair_watchdog(void *arg) {
    RSPairAttempt *a = arg;
    for (;;) {
        pthread_mutex_lock(&a->lock);
        int64_t left = a->deadline_ms - rs_now_ms();
        if (left <= 0) {
            a->timed_out = 1;
        }
        pthread_mutex_unlock(&a->lock);
        if (left <= 0) {
            break;
        }
        struct pollfd p[2] = {{.fd = a->finished_pipe[0], .events = POLLIN},
                              {.fd = a->host->cancel_pipe[0], .events = POLLIN}};
        // Wake up now and then, the deadline can move.
        int rc = poll(p, 2, left < 500 ? (int)left : 500);
        if (rc > 0 && p[0].revents != 0) {
            return NULL;
        }
        if (rc > 0 && p[1].revents != 0) {
            break;
        }
    }
    shutdown(a->fd, SHUT_RDWR);
    return NULL;
}

static void rs_pair_on_code(const char *code, void *context) {
    RSPairAttempt *a = context;
    pthread_mutex_lock(&a->lock);
    a->code_shown = 1;
    a->deadline_ms = rs_now_ms() + (int64_t)a->code_seconds * 1000;
    if (a->deadline_ms > a->total_deadline_ms) {
        a->deadline_ms = a->total_deadline_ms;
    }
    pthread_mutex_unlock(&a->lock);
    if (a->callback != NULL) {
        a->callback(RS_PAIR_EVENT_CODE, code, a->context);
    }
}

/// One conversation on a connected socket. 0 = paired.
static int rs_pair_attempt(RSPairAttempt *a, RpPairingFileHandle **file,
                           RpPairingPeerDeviceC **peer, int *wrong_code, char *err,
                           size_t err_len) {
    *wrong_code = 0;
    if (pipe(a->finished_pipe) != 0) {
        return rs_pair_fail_errno("pairing", err, err_len);
    }
    pthread_mutex_init(&a->lock, NULL);
    pthread_t watchdog;
    int rc;
    if (pthread_create(&watchdog, NULL, rs_pair_watchdog, a) != 0) {
        rs_write_err(err, err_len, "pairing", "could not start watchdog");
        rc = -1;
    } else {
        IdeviceFfiError *e =
            pairable_host_accept_fd(a->host->handle, a->fd, rs_pair_on_code, a, peer, file);
        ssize_t ignored = write(a->finished_pipe[1], "x", 1);
        (void)ignored;
        pthread_join(watchdog, NULL);
        *wrong_code = e != NULL && e->code == RS_IDEVICE_ERR_REMOTE_PAIRING &&
                      e->sub_code == RS_IDEVICE_SUB_SRP_AUTH_FAILED;
        rc = rs_take_err(e, err, err_len, "pairing");
        if (rc == 0 && *file == NULL) {
            rs_write_err(err, err_len, "pairing", "no pairing file returned");
            rc = -1;
        }
        if (rc != 0 && a->timed_out) {
            rs_write_err(err, err_len, "pairing",
                         a->code_shown ? "code was not entered in time" : "no answer");
        }
    }
    pthread_mutex_destroy(&a->lock);
    close(a->finished_pipe[0]);
    close(a->finished_pipe[1]);
    return rc;
}

int rs_pair_host_run(RSPairHost *h, unsigned total_seconds, unsigned code_seconds,
                     rs_pair_event_cb callback, void *context, uint8_t **pairing,
                     size_t *pairing_len, char *device_name, size_t device_name_len, char *err,
                     size_t err_len) {
    if (h == NULL || pairing == NULL || pairing_len == NULL) {
        rs_write_err(err, err_len, "pairing", "missing host or output");
        return -1;
    }
    *pairing = NULL;
    *pairing_len = 0;
    if (device_name != NULL && device_name_len > 0) {
        device_name[0] = '\0';
    }
    int64_t deadline = rs_now_ms() + (int64_t)total_seconds * 1000;
    int wrong_codes = 0;

    for (;;) {
        if (rs_pair_cancelled(h)) {
            rs_write_err(err, err_len, "pairing", "cancelled");
            return RS_PAIR_ERR_CANCELLED;
        }
        int64_t left = deadline - rs_now_ms();
        if (left <= 0) {
            rs_write_err(err, err_len, "pairing", "timeout");
            return RS_PAIR_ERR_TIMEOUT;
        }
        struct pollfd p[2] = {{.fd = h->listener, .events = POLLIN},
                              {.fd = h->cancel_pipe[0], .events = POLLIN}};
        int ready = poll(p, 2, left < 1000 ? (int)left : 1000);
        if (ready < 0 && errno != EINTR) {
            return rs_pair_fail_errno("pairing listener", err, err_len);
        }
        if (ready <= 0 || p[1].revents != 0) {
            continue;
        }
        if (p[0].revents & (POLLERR | POLLNVAL | POLLHUP)) {
            rs_write_err(err, err_len, "pairing listener", "closed by the system");
            return -1;
        }

        struct sockaddr_in peer_addr;
        socklen_t len = sizeof peer_addr;
        int fd = accept(h->listener, (struct sockaddr *)&peer_addr, &len);
        if (fd < 0) {
            if (errno == EAGAIN || errno == EWOULDBLOCK || errno == ECONNABORTED ||
                errno == EINTR) {
                continue;
            }
            return rs_pair_fail_errno("pairing listener", err, err_len);
        }
#ifdef SO_NOSIGPIPE
        // Otherwise writing to a closed connection would kill the app.
        int one = 1;
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof one);
#endif
        char where[INET_ADDRSTRLEN] = "?";
        inet_ntop(AF_INET, &peer_addr.sin_addr, where, sizeof where);
        if (!rs_pair_is_self(h, &peer_addr)) {
            close(fd);
            if (callback) callback(RS_PAIR_EVENT_FOREIGN, where, context);
            continue;
        }
        if (callback) callback(RS_PAIR_EVENT_CONNECTED, where, context);

        RSPairAttempt attempt;
        memset(&attempt, 0, sizeof attempt);
        attempt.host = h;
        attempt.fd = fd;
        attempt.code_seconds = code_seconds;
        attempt.total_deadline_ms = deadline;
        attempt.deadline_ms = rs_now_ms() + RS_PAIR_HELLO_SECONDS * 1000;
        if (attempt.deadline_ms > deadline) {
            attempt.deadline_ms = deadline;
        }
        attempt.callback = callback;
        attempt.context = context;

        RpPairingFileHandle *file = NULL;
        RpPairingPeerDeviceC *peer = NULL;
        int wrong_code = 0;
        char why[256] = "";
        int rc = rs_pair_attempt(&attempt, &file, &peer, &wrong_code, why, sizeof why);
        close(fd);

        if (rc == 0) {
            if (device_name != NULL && device_name_len > 0 && peer != NULL && peer->name) {
                snprintf(device_name, device_name_len, "%s", peer->name);
            }
            uintptr_t bytes_len = 0;
            rc = rs_take_err(rp_pairing_file_to_bytes(file, pairing, &bytes_len), err, err_len,
                             "pairing file");
            *pairing_len = bytes_len;
        }
        if (peer) rppairing_peer_device_free(peer);
        if (file) {
            rp_pairing_file_free(file);
            return rc;
        }
        if (rs_pair_cancelled(h)) {
            continue; // reported at the top of the loop
        }
        if (wrong_code) {
            if (++wrong_codes >= RS_PAIR_MAX_WRONG_CODES) {
                rs_write_err(err, err_len, "pairing", "wrong code entered too often");
                return RS_PAIR_ERR_TOO_MANY_CODES;
            }
            if (callback) callback(RS_PAIR_EVENT_WRONG_CODE, why, context);
        } else if (callback) {
            callback(RS_PAIR_EVENT_ATTEMPT_FAILED, why, context);
        }
    }
}

#endif // TARGET_OS_SIMULATOR
