//! Addition to idevice-ffi, taken from RouteSim: reaching the iPhone's own services through the VPN
//! interface of LocalDevVPN.
//!
//! Without Wi-Fi iOS can send such a connection out over mobile data, although the VPN is on.
//! So connections are tied to the tunnel interface first, and only use the normal routing when
//! that does not work. This file also finds the port of the remotepairing service without
//! Bonjour, which needs a network that can do multicast.
//!
//! scripts/build-idevice.sh copies this file into the ffi crate and makes the tunnel code use
//! `connect`.

use std::{
    ffi::{CStr, c_char, c_int},
    io,
    net::{Ipv4Addr, SocketAddr, SocketAddrV4},
    os::fd::AsRawFd,
    time::{Duration, Instant},
};

use idevice::remote_pairing::{RemotePairingClient, RpPairingSocket};
use tokio::{
    net::{TcpSocket, TcpStream},
    task::JoinSet,
    time::timeout,
};

use crate::run_sync_local;

pub const RS_NET_OK: c_int = 0;
pub const RS_NET_REFUSED: c_int = 1;
pub const RS_NET_TIMEOUT: c_int = 2;
/// Something listens there, but it is not the remotepairing service.
pub const RS_NET_OTHER_SERVICE: c_int = 3;
pub const RS_NET_FAILED: c_int = 4;
pub const RS_NET_NO_TUNNEL: c_int = 5;

/// How long the attempt through the tunnel interface may take before the normal routing.
const BOUND_TIMEOUT: Duration = Duration::from_secs(3);
const SCAN_CONNECT_TIMEOUT: Duration = Duration::from_millis(400);
const HANDSHAKE_TIMEOUT: Duration = Duration::from_millis(1500);

/// The tunnel interface whose address is in the same /16 as `target` (10.7.x.x).
fn tunnel_index(target: Ipv4Addr) -> Option<u32> {
    let mut list: *mut libc::ifaddrs = std::ptr::null_mut();
    if unsafe { libc::getifaddrs(&mut list) } != 0 {
        return None;
    }
    let mut found = None;
    let mut next = list;
    while !next.is_null() && found.is_none() {
        let entry = unsafe { &*next };
        next = entry.ifa_next;
        if entry.ifa_addr.is_null()
            || entry.ifa_flags & (libc::IFF_UP as libc::c_uint) == 0
            || c_int::from(unsafe { (*entry.ifa_addr).sa_family }) != libc::AF_INET
            || !unsafe { CStr::from_ptr(entry.ifa_name) }.to_bytes().starts_with(b"utun")
        {
            continue;
        }
        let address = unsafe { std::ptr::read_unaligned(entry.ifa_addr as *const libc::sockaddr_in) };
        let address = Ipv4Addr::from(u32::from_be(address.sin_addr.s_addr));
        if address.octets()[..2] == target.octets()[..2] {
            let index = unsafe { libc::if_nametoindex(entry.ifa_name) };
            found = (index != 0).then_some(index);
        }
    }
    unsafe { libc::freeifaddrs(list) };
    found
}

fn bind_to_interface(fd: c_int, index: u32) -> io::Result<()> {
    #[cfg(target_vendor = "apple")]
    let (level, option) = (libc::IPPROTO_IP, libc::IP_BOUND_IF);
    #[cfg(not(target_vendor = "apple"))]
    let (level, option) = (libc::SOL_SOCKET, libc::SO_BINDTOIFINDEX);
    let rc = unsafe {
        libc::setsockopt(
            fd,
            level,
            option,
            (&raw const index).cast(),
            size_of::<u32>() as libc::socklen_t,
        )
    };
    if rc == 0 { Ok(()) } else { Err(io::Error::last_os_error()) }
}

async fn connect_bound(addr: SocketAddrV4, index: u32) -> io::Result<TcpStream> {
    let socket = TcpSocket::new_v4()?;
    bind_to_interface(socket.as_raw_fd(), index)?;
    socket.connect(addr.into()).await
}

/// Connects through the tunnel interface if there is one for this address, else (or when that
/// fails) the way iOS would route it.
pub(crate) async fn connect(addr: SocketAddr) -> io::Result<TcpStream> {
    if let SocketAddr::V4(v4) = addr
        && let Some(index) = tunnel_index(*v4.ip())
        && let Ok(Ok(stream)) = timeout(BOUND_TIMEOUT, connect_bound(v4, index)).await
    {
        return Ok(stream);
    }
    TcpStream::connect(addr).await
}

/// Asks the way every connection to the service begins. Nothing is changed on the device.
async fn speaks_rppairing(stream: TcpStream) -> bool {
    let mut client = RemotePairingClient::new(RpPairingSocket::new(stream), "Funkblick");
    matches!(timeout(HANDSHAKE_TIMEOUT, client.attempt_pair_verify()).await, Ok(Ok(_)))
}

async fn check(addr: SocketAddrV4, index: Option<u32>, limit: Duration) -> c_int {
    let connecting = async {
        match index {
            Some(index) => connect_bound(addr, index).await,
            None => TcpStream::connect(addr).await,
        }
    };
    match timeout(limit, connecting).await {
        Err(_) => RS_NET_TIMEOUT,
        Ok(Err(e)) if e.kind() == io::ErrorKind::ConnectionRefused => RS_NET_REFUSED,
        Ok(Err(e)) if e.kind() == io::ErrorKind::TimedOut => RS_NET_TIMEOUT,
        Ok(Err(_)) => RS_NET_FAILED,
        Ok(Ok(stream)) => {
            if speaks_rppairing(stream).await { RS_NET_OK } else { RS_NET_OTHER_SERVICE }
        }
    }
}

/// Tries all ports, many at a time. A port that is closed refuses or (the system limits how
/// many refusals it sends) stays silent; an open one always answers quickly.
async fn scan(ip: Ipv4Addr, first: u16, last: u16, budget: Duration) -> Option<u16> {
    let parallel = raise_file_limit();
    let index = tunnel_index(ip);
    let end = Instant::now() + budget;
    let mut ports = first..=last;
    let mut running = JoinSet::new();
    loop {
        while running.len() < parallel
            && Instant::now() < end
            && let Some(port) = ports.next()
        {
            let addr = SocketAddrV4::new(ip, port);
            running.spawn(async move {
                (check(addr, index, SCAN_CONNECT_TIMEOUT).await == RS_NET_OK).then_some(port)
            });
        }
        match running.join_next().await {
            Some(Ok(Some(port))) => return Some(port),
            Some(_) => {}
            None => return None,
        }
    }
}

/// iOS starts apps with room for 256 open files. Returns how many connections to try at once.
fn raise_file_limit() -> usize {
    let mut limit = libc::rlimit { rlim_cur: 0, rlim_max: 0 };
    unsafe {
        if libc::getrlimit(libc::RLIMIT_NOFILE, &mut limit) == 0 && limit.rlim_cur < 1024 {
            limit.rlim_cur = limit.rlim_max.min(1024);
            libc::setrlimit(libc::RLIMIT_NOFILE, &limit);
        }
        if libc::getrlimit(libc::RLIMIT_NOFILE, &mut limit) == 0 && limit.rlim_cur >= 1024 {
            return 256;
        }
    }
    100
}

fn parse(ip: *const c_char) -> Option<Ipv4Addr> {
    if ip.is_null() {
        return None;
    }
    unsafe { CStr::from_ptr(ip) }.to_str().ok()?.parse().ok()
}

/// Ties a TCP socket to the tunnel interface for `ip`. Returns false if there is none.
///
/// # Safety
/// `ip` must be NULL or a NUL-terminated string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rs_net_bind(fd: c_int, ip: *const c_char) -> bool {
    parse(ip)
        .and_then(tunnel_index)
        .is_some_and(|index| bind_to_interface(fd, index).is_ok())
}

/// Does the remotepairing service answer at this port? `through_tunnel` = only over the tunnel
/// interface, otherwise the way iOS routes it. 0 = yes, 1 = refused, 2 = no answer,
/// 3 = another service, 4 = other error, 5 = no tunnel interface.
///
/// # Safety
/// `ip` must be NULL or a NUL-terminated string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rs_net_check(
    ip: *const c_char,
    port: u16,
    through_tunnel: bool,
    timeout_ms: u64,
) -> c_int {
    let Some(ip) = parse(ip) else {
        return RS_NET_FAILED;
    };
    let index = tunnel_index(ip);
    if through_tunnel && index.is_none() {
        return RS_NET_NO_TUNNEL;
    }
    let index = index.filter(|_| through_tunnel);
    let limit = Duration::from_millis(timeout_ms);
    run_sync_local(async move { check(SocketAddrV4::new(ip, port), index, limit).await })
}

/// Searches `first`...`last` for the remotepairing service. Returns 0 if it was not found.
///
/// # Safety
/// `ip` must be NULL or a NUL-terminated string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rs_net_find_port(
    ip: *const c_char,
    first: u16,
    last: u16,
    budget_ms: u64,
) -> u16 {
    let Some(ip) = parse(ip) else {
        return 0;
    };
    let budget = Duration::from_millis(budget_ms);
    run_sync_local(async move { scan(ip, first, last, budget).await }).unwrap_or(0)
}
