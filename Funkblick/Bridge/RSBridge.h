// Small C layer over the idevice FFI, taken from RouteSim (without the location).
//
// Every function returns 0 on success. On failure it returns a non-zero code
// and writes a NUL-terminated message into `err` (if `err` is not NULL).
// The functions block; call them from a background queue, never the main thread.

#ifndef RS_BRIDGE_H
#define RS_BRIDGE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct RSSession RSSession;
typedef struct RSHeartbeat RSHeartbeat;

/// Initialises logging and the network timeout once. Safe to call repeatedly.
void rs_bridge_init(uint64_t timeout_seconds);

/// Fallback port of the remotepairing service when Bonjour finds nothing.
#define RS_RP_DEFAULT_PORT 49152

#define RS_PORT_OK 0
#define RS_PORT_REFUSED 1
#define RS_PORT_TIMEOUT 2
#define RS_PORT_OTHER_SERVICE 3
#define RS_PORT_FAILED 4
#define RS_PORT_NO_TUNNEL 5

/// Does the remotepairing service answer at this port? Returns one of RS_PORT_*.
/// `through_tunnel` != 0 only uses the VPN interface, 0 leaves the way to iOS.
int rs_port_check(const char *ip, uint16_t port, int through_tunnel, unsigned timeout_ms);

/// Searches first...last for the remotepairing service, for when Bonjour does not know it.
/// Returns 0 when it was not found within `budget_ms`.
uint16_t rs_port_find(const char *ip, uint16_t first, uint16_t last, unsigned budget_ms);

/// Parses the result of rs_pair_host_run (a RemotePairing property list) with idevice
/// without connecting. 0 = accepted.
int rs_pairing_check(const uint8_t *pairing, size_t pairing_len, char *err, size_t err_len);

/// Opens a tunnel to the device at `ip` (e.g. "10.7.0.1" with LocalDevVPN). `rp_port` is the
/// port of the iPhone's remotepairing service (0 = RS_RP_DEFAULT_PORT).
int rs_session_open(const char *ip, uint16_t rp_port, const uint8_t *pairing, size_t pairing_len,
                    RSSession **out, char *err, size_t err_len);

#define RS_LOG_TICK 0
/// A line of CommCenter (the process that talks to the modem) about cells or reception.
#define RS_LOG_LINE 1

/// Called on the thread that runs rs_session_log, at least twice a second. `text` is only valid
/// during the call and NULL for RS_LOG_TICK. Return false to end the stream.
typedef bool (*rs_log_cb)(int kind, const char *text, void *context);

/// Reads the live system log of the iPhone. Blocks until the callback returns false (0) or
/// the connection ends (error).
int rs_session_log(RSSession *session, rs_log_cb callback, void *context, char *err,
                   size_t err_len);

/// Frees all handles.
void rs_session_close(RSSession *session);

/// Heartbeat that keeps the network pairing session alive.
int rs_heartbeat_open(const char *ip, uint16_t rp_port, const uint8_t *pairing, size_t pairing_len,
                      RSHeartbeat **out, char *err, size_t err_len);

/// Waits for one "marco" from the device and answers with "polo".
/// `interval` is in/out: pass the last interval (start with 15).
int rs_heartbeat_tick(RSHeartbeat *heartbeat, uint64_t *interval, char *err, size_t err_len);

void rs_heartbeat_close(RSHeartbeat *heartbeat);

// MARK: Pairing by code (iOS 27+)
//
// The iPhone itself starts the pairing: Funkblick advertises a "pairable host" via
// Bonjour (done by the caller), the user taps it in Settings > Privacy & Security >
// Developer Mode, iOS connects to our listener and asks for the code we generated.

typedef struct RSPairHost RSPairHost;

/// Something connected and the pairing conversation starts. detail = peer address.
#define RS_PAIR_EVENT_CONNECTED 1
/// Show this code to the user. detail = 6 digits.
#define RS_PAIR_EVENT_CODE 2
/// The code typed on the iPhone was wrong; still listening, the next try gets a new code.
#define RS_PAIR_EVENT_WRONG_CODE 3
/// This attempt ended early (cancelled on the iPhone, connection lost); still listening.
#define RS_PAIR_EVENT_ATTEMPT_FAILED 4
/// Another device tried to pair and was turned away. detail = its address.
#define RS_PAIR_EVENT_FOREIGN 5

/// Called on the thread that runs rs_pair_host_run. `detail` is only valid during the call.
typedef void (*rs_pair_event_cb)(int event, const char *detail, void *context);

#define RS_PAIR_ERR_CANCELLED (-20)
#define RS_PAIR_ERR_TIMEOUT (-21)
#define RS_PAIR_ERR_TOO_MANY_CODES (-22)

/// Creates a fresh host identity called `name` and a TCP listener on a free port.
/// `device_ip` (may be NULL) is an extra address that counts as "this iPhone", because
/// LocalDevVPN mirrors the phone under that address.
int rs_pair_host_create(const char *name, const char *device_ip, RSPairHost **out, char *err,
                        size_t err_len);

uint16_t rs_pair_host_port(const RSPairHost *host);
/// Bonjour instance name to advertise as _remotepairing-pairable-host._tcp.
const char *rs_pair_host_service_id(const RSPairHost *host);
/// TXT record as an XML property list (string values). Owned by the host.
const uint8_t *rs_pair_host_txt(const RSPairHost *host, size_t *len);

/// Waits for this iPhone and pairs with it. Blocks until it succeeded, was cancelled or
/// `total_seconds` passed. Failed attempts are reported as events and do not end the wait.
/// `code_seconds` limits how long one attempt may take once the code is shown.
/// On success *pairing receives the pairing data (free with rs_pair_data_free) and
/// `device_name` the iPhone's name.
int rs_pair_host_run(RSPairHost *host, unsigned total_seconds, unsigned code_seconds,
                     rs_pair_event_cb callback, void *context, uint8_t **pairing,
                     size_t *pairing_len, char *device_name, size_t device_name_len, char *err,
                     size_t err_len);

/// Ends rs_pair_host_run promptly. Any thread, any time before rs_pair_host_free.
void rs_pair_host_cancel(RSPairHost *host);
/// Must not be called while rs_pair_host_run is still running.
void rs_pair_host_free(RSPairHost *host);
void rs_pair_data_free(uint8_t *data, size_t len);

#ifdef __cplusplus
}
#endif

#endif
