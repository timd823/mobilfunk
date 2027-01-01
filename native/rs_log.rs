//! Addition to idevice-ffi: the live system log, reduced to what CommCenter writes about cells
//! and reception.
//!
//! The log of a whole iPhone is thousands of lines per second. So this first looks for the
//! process ID of CommCenter and then only asks for the lines of that process.
//!
//! scripts/build-idevice.sh copies this file into the ffi crate.

use std::{
    ffi::{CString, c_char, c_int, c_void},
    ptr::{null, null_mut},
    time::{Duration, Instant},
};

use idevice::{
    IdeviceError, RsdService,
    services::os_trace_relay::{OsTraceLog, OsTraceRelayClient},
};

use crate::{
    IdeviceFfiError, core_device_proxy::AdapterHandle, ffi_err, rsd::RsdHandshakeHandle,
    run_sync_local,
};

const RS_LOG_TICK: c_int = 0;
const RS_LOG_LINE: c_int = 1;

const TICK: Duration = Duration::from_millis(500);
/// CommCenter is never silent for this long. Then it was probably restarted with another ID.
const SILENCE: Duration = Duration::from_secs(90);

pub type RsLogCallback =
    unsafe extern "C" fn(kind: c_int, text: *const c_char, context: *mut c_void) -> bool;

fn is_comm_center(path: &str) -> bool {
    path.ends_with("/CommCenter")
}

/// Packets from and to the modem, and the text about cells.
fn is_wanted(subsystem: &str, message: &str) -> bool {
    match subsystem {
        "com.apple.telephony.bb" => message.contains("Bin=["),
        "com.apple.CommCenter" => {
            (message.contains("CellInfo") && message.contains("info=("))
                // Only for the diagnosis, where the numbers are masked.
                || ["RSRP", "rsrp", "SignalStrength", "signal strength"].iter().any(|w| message.contains(w))
        }
        _ => false,
    }
}

fn wanted(log: &OsTraceLog) -> bool {
    log.label.as_ref().is_some_and(|l| is_wanted(&l.subsystem, &log.message))
}

enum End {
    Stopped,
    Found(u32),
    Silent { heard: bool },
}

/// Reads one stream to its end. `pid` None = all processes, until CommCenter shows up.
async fn read(
    adapter: *mut AdapterHandle,
    handshake: *mut RsdHandshakeHandle,
    pid: Option<u32>,
    may_filter: bool,
    emit: &mut impl FnMut(c_int, Option<&str>) -> bool,
) -> Result<End, IdeviceError> {
    let client = {
        let adapter = unsafe { &mut (*adapter).0 };
        let handshake = unsafe { &mut (*handshake).0 };
        OsTraceRelayClient::connect_rsd(adapter, handshake).await?
    };
    let mut receiver = client.start_trace(pid).await?;
    let mut last = Instant::now();
    let mut heard = false;
    loop {
        // The same future is polled on after a tick, dropping it could lose half a line.
        let log = {
            let mut next = std::pin::pin!(receiver.next());
            loop {
                match tokio::time::timeout(TICK, &mut next).await {
                    Ok(log) => break log,
                    Err(_) if !emit(RS_LOG_TICK, None) => return Ok(End::Stopped),
                    Err(_) if last.elapsed() > SILENCE => return Ok(End::Silent { heard }),
                    Err(_) => {}
                }
            }
        };
        let log = match log {
            Ok(log) => log,
            // Nothing for a while. That ends the stream, but not the connection.
            Err(IdeviceError::Timeout) => return Ok(End::Silent { heard }),
            Err(e) => return Err(e),
        };
        if !is_comm_center(&log.filename) {
            if last.elapsed() > SILENCE {
                return Ok(End::Silent { heard });
            }
            continue;
        }
        last = Instant::now();
        heard = true;
        if wanted(&log) && !emit(RS_LOG_LINE, Some(&log.message)) {
            return Ok(End::Stopped);
        }
        if pid.is_none() && may_filter {
            return Ok(End::Found(log.pid));
        }
    }
}

async fn stream(
    adapter: *mut AdapterHandle,
    handshake: *mut RsdHandshakeHandle,
    mut emit: impl FnMut(c_int, Option<&str>) -> bool,
) -> Result<(), IdeviceError> {
    let mut pid = None;
    let mut may_filter = true;
    let mut idle = 0;
    loop {
        // With many lines there is never time for a tick, so count that in here.
        let mut last_tick = Instant::now();
        let mut emit = |kind, text: Option<&str>| {
            if kind == RS_LOG_LINE && last_tick.elapsed() > TICK {
                last_tick = Instant::now();
                if !emit(RS_LOG_TICK, None) {
                    return false;
                }
            }
            emit(kind, text)
        };
        match read(adapter, handshake, pid, may_filter, &mut emit).await? {
            End::Stopped => return Ok(()),
            End::Found(found) => pid = Some(found),
            End::Silent { heard: true } => idle = 0,
            End::Silent { heard: false } => {
                // The filter brings nothing: look again, and then do without it.
                idle += 1;
                if pid.take().is_some() {
                    may_filter = idle < 2;
                } else if idle > 4 {
                    return Err(IdeviceError::Timeout);
                }
            }
        }
        if !emit(RS_LOG_TICK, None) {
            return Ok(());
        }
    }
}

/// Blocks until `callback` returns false (NULL) or the connection ends (error).
///
/// # Safety
/// `adapter` and `handshake` must be valid handles of this library and stay so during the call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rs_log_run(
    adapter: *mut AdapterHandle,
    handshake: *mut RsdHandshakeHandle,
    callback: RsLogCallback,
    context: *mut c_void,
) -> *mut IdeviceFfiError {
    if adapter.is_null() || handshake.is_null() {
        return ffi_err!(IdeviceError::FfiInvalidArg);
    }
    let res: Result<(), IdeviceError> = run_sync_local(async move {
        stream(adapter, handshake, |kind, text| match text {
            None => unsafe { callback(kind, null(), context) },
            Some(text) => match CString::new(text.replace('\0', "")) {
                Ok(text) => unsafe { callback(kind, text.as_ptr(), context) },
                Err(_) => true,
            },
        })
        .await
    });
    match res {
        Ok(()) => null_mut(),
        Err(e) => ffi_err!(e),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_lines_about_the_network_are_wanted() {
        assert!(is_wanted("com.apple.telephony.bb", "QMI: Svc=0x03(NAS) Ind Bin=[AQ==]"));
        assert!(is_wanted("com.apple.CommCenter", "cellMonitorUpdate info:<CellInfo info=("));
        assert!(is_wanted("com.apple.CommCenter", "rsrp=-90"));
        assert!(!is_wanted("com.apple.CommCenter", "phoneNumber=1"));
        assert!(!is_wanted("com.apple.wifi", "Bin=[AQ==]"));
        assert!(is_comm_center("/System/Library/Frameworks/CoreTelephony.framework/Support/CommCenter"));
        assert!(!is_comm_center("/usr/libexec/CommCenterMobileHelper"));
    }
}
