//! Only peers attested by the selected local provider are route candidates.
//! The private socket path and network inventory never enter public tickets.
use crate::{identity::DeviceIdentity, wan::OpenUUTicket};
use quinn::Endpoint;
use serde::Deserialize;
use std::{io, net::{IpAddr, SocketAddr}};

#[cfg(any(target_os = "ios", target_os = "android", test))]
#[cfg_attr(not(any(target_os = "ios", target_os = "android")), allow(dead_code))]
pub(crate) mod mobile;

#[cfg(any(target_os = "macos", windows))]
use crate::{transport::quinn_server_config, ts_socket};
#[cfg(any(target_os = "macos", windows))]
use std::{ffi::{c_char, CStr}, sync::LazyLock, time::Duration};
#[cfg(any(target_os = "macos", windows))]
use tokio::sync::watch;
#[cfg(target_os = "macos")]
use rustix::net::{sendmsg, SendAncillaryBuffer, SendAncillaryMessage, SendFlags};
#[cfg(target_os = "macos")]
use std::{io::IoSlice, mem::MaybeUninit, os::fd::AsFd};
#[cfg(target_os = "macos")]
use tokio::net::{UnixDatagram, UnixStream};

#[derive(Deserialize, Clone, Debug, PartialEq)]
pub struct Peer {
    pub ip: IpAddr,
    name: String,
    #[serde(default)]
    device: String,
    #[serde(default)]
    active: bool,
    #[serde(default)]
    direct: bool,
    #[serde(default)]
    dns: String,
}
#[derive(Default, Deserialize, Clone, Debug, PartialEq)]
#[serde(default)]
pub struct Network {
    pub only: bool,
    pub local: Option<IpAddr>,
    pub plugin: bool,
    pub socket: Option<String>,
    pub peers: Vec<Peer>,
}
#[cfg(any(target_os = "macos", windows))]
static NETWORK: LazyLock<watch::Sender<Network>> =
    LazyLock::new(|| watch::channel(Network::default()).0);
#[cfg(any(target_os = "macos", windows))]
pub fn current() -> Network {
    NETWORK.borrow().clone()
}

impl Network {
    pub fn peer(&self, ip: IpAddr) -> Option<&Peer> {
        self.peers.iter().find(|p| p.ip == ip)
    }
    pub fn address(&self, name: &str) -> Option<IpAddr> {
        if let Ok(ip) = name.parse() {
            return self.peer(ip).map(|p| p.ip);
        }
        // Never treat an OpenUU code, ticket or identity as an unpinned peer name.
        if crate::identity::normalize_device_code(name).len() == 9
            || name.starts_with(crate::wan::TICKET_PREFIX)
            || (name.len() == 64 && name.bytes().all(|b| b.is_ascii_hexdigit()))
            || uuid::Uuid::parse_str(name).is_ok()
        {
            return None;
        }
        let name = name.trim_end_matches('.');
        self.unique(|p| {
            !name.is_empty()
                && (p.name.eq_ignore_ascii_case(name)
                    || p.dns.trim_end_matches('.').eq_ignore_ascii_case(name))
        })
    }
    fn unique(&self, predicate: impl Fn(&Peer) -> bool) -> Option<IpAddr> {
        let mut iter = self.peers.iter().filter(|p| predicate(p));
        let first = iter.next()?.ip;
        iter.next().is_none().then_some(first)
    }
    pub fn candidate(&self, t: &OpenUUTicket) -> Option<SocketAddr> {
        if t.lan_quic_port == 0 || !hex64(&t.endpoint_id) {
            return None;
        }
        let ip = self
            .match_ip(&t.device_id, &t.endpoint_id, &t.device_name)
            .ok()?;
        Some(SocketAddr::new(ip, t.lan_quic_port))
    }
    pub fn pin(&self, id: &DeviceIdentity, ip: IpAddr) -> Option<String> {
        let peer = self.peer(ip)?;
        id.trusted_peers
            .get(&peer.device)
            .map(|p| p.cert_fingerprint.clone())
            .filter(|s| !s.is_empty())
    }
}

fn hex64(s: &str) -> bool {
    s.len() == 64 && s.bytes().all(|c| c.is_ascii_hexdigit())
}

// A display name is only a routing hint. It never replaces certificate validation.
fn host_label(name: &str) -> String {
    let lower = name.trim().trim_end_matches('.').to_lowercase();
    let short = lower.strip_suffix(".local").unwrap_or(&lower);
    short
        .split(|c: char| !c.is_alphanumeric())
        .filter(|part| !part.is_empty())
        .collect::<Vec<_>>()
        .join("-")
}

pub struct CodeTarget {
    pub addr: SocketAddr,
    pub fingerprint: String,
    pub device_id: String,
    pub endpoint_id: String,
    pub code: String,
    pub ticket: Option<String>,
}

pub const NOT_VISIBLE: &str = "Tailscale device not visible";
pub const AMBIGUOUS: &str = "Tailscale device match ambiguous";
pub const MISMATCH: &str = "Tailscale device identity mismatch";
#[cfg(any(target_os = "macos", windows))]
pub const NO_PEERS: &str = "Tailscale has no visible peers";
pub const LOOKUP_FAILED: &str = "Tailscale device code lookup failed";

impl Network {
    // Prefer a confirmed binding, then the plugin's endpoint-based name, then
    // a system client with the same machine name. Never pick the first of a tie.
    fn match_ip(&self, device: &str, endpoint: &str, name: &str) -> Result<IpAddr, &'static str> {
        let plugin = hex64(endpoint).then(|| format!("ou-{}", &endpoint[..32]));
        let label = host_label(name);
        let mut best = None;
        let mut score = 0;
        let mut tied = false;
        for peer in &self.peers {
            let dns = peer.dns.split('.').next().unwrap_or_default();
            let rank = if !device.is_empty() && peer.device == device {
                3
            } else if plugin
                .as_ref()
                .is_some_and(|p| peer.name.eq_ignore_ascii_case(p) || dns.eq_ignore_ascii_case(p))
            {
                2
            } else if !label.is_empty()
                && (host_label(&peer.name) == label || host_label(dns) == label)
            {
                1
            } else {
                continue;
            };
            if rank > score {
                best = Some(peer);
                tied = false;
                score = rank;
            } else if rank == score {
                tied = true;
            }
        }
        let peer = best.ok_or(NOT_VISIBLE)?;
        if tied || self.peers.iter().filter(|p| p.ip == peer.ip).count() != 1 {
            return Err(AMBIGUOUS);
        }
        if !peer.device.is_empty() && peer.device != device {
            return Err(MISMATCH);
        }
        Ok(peer.ip)
    }

    // Resolve identity only. No LAN, relay or public addresses in a coordinator
    // ticket may reach the Tailscale-only dial path.
    pub async fn resolve_code(
        &mut self,
        id: &DeviceIdentity,
        code: &str,
        password: &str,
        port: u16,
    ) -> Result<CodeTarget, &'static str> {
        use crate::wan::{
            coord_resolve_code, coord_resolve_endpoint, RATE_LIMIT_ERR, UNIFIED_AUTH_OR_CODE_ERR,
        };
        if code.len() != 9 || !code.bytes().all(|b| b.is_ascii_digit()) {
            return Err(UNIFIED_AUTH_OR_CODE_ERR);
        }
        #[cfg(any(target_os = "macos", windows))]
        if self.peers.is_empty() {
            return Err(NO_PEERS);
        }
        let mut matches = id
            .trusted_peers
            .values()
            .filter(|tp| tp.device_code == code);
        let known = matches.next();
        if matches.next().is_some() {
            return Err(AMBIGUOUS);
        }
        if let Some(tp) = known.filter(|tp| hex64(&tp.cert_fingerprint) && !tp.device_id.is_empty())
        {
            let cached = OpenUUTicket::decode(&tp.last_ticket).ok().filter(|t| {
                t.device_id == tp.device_id
                    && (tp.endpoint_id.is_empty() || t.endpoint_id == tp.endpoint_id)
            });
            let endpoint = if tp.endpoint_id.is_empty() {
                cached.as_ref().map_or("", |t| t.endpoint_id.as_str())
            } else {
                &tp.endpoint_id
            };
            #[cfg(any(target_os = "ios", target_os = "android"))]
            self.discover(endpoint, &tp.device_name).await?;
            match self.match_ip(&tp.device_id, endpoint, &tp.device_name) {
                Ok(ip) => {
                    let port = cached
                        .as_ref()
                        .map(|t| t.lan_quic_port)
                        .filter(|p| *p != 0)
                        .unwrap_or(port);
                    return Ok(CodeTarget {
                        addr: SocketAddr::new(ip, port),
                        fingerprint: tp.cert_fingerprint.clone(),
                        device_id: tp.device_id.clone(),
                        endpoint_id: endpoint.to_string(),
                        code: code.to_string(),
                        ticket: None,
                    });
                }
                Err(NOT_VISIBLE) => (),
                Err(e) => return Err(e),
            }
        }

        let cfg = &id.wan_config;
        if cfg.coord_url.trim().is_empty() {
            return Err(LOOKUP_FAILED);
        }
        let result = if let Some(tp) = known.filter(|tp| hex64(&tp.endpoint_id)) {
            coord_resolve_endpoint(&cfg.coord_url, cfg.allow_insecure_tls, &tp.endpoint_id).await
        } else {
            if password.is_empty() {
                return Err(UNIFIED_AUTH_OR_CODE_ERR);
            }
            coord_resolve_code(&cfg.coord_url, cfg.allow_insecure_tls, code, password).await
        };
        let info = result.map_err(|err| match err {
            crate::error::OpenUUError::PairingRejected(ref msg) if msg == RATE_LIMIT_ERR => {
                RATE_LIMIT_ERR
            }
            crate::error::OpenUUError::PairingRejected(_) => UNIFIED_AUTH_OR_CODE_ERR,
            _ => LOOKUP_FAILED,
        })?;
        self.match_lookup(id, code, known, info).await
    }

    async fn match_lookup(
        &mut self,
        id: &DeviceIdentity,
        code: &str,
        known: Option<&crate::identity::TrustedPeer>,
        info: crate::wan::CoordResolveResp,
    ) -> Result<CodeTarget, &'static str> {
        let t = OpenUUTicket::decode(&info.ticket).map_err(|_| MISMATCH)?;
        if !info.found
            || info.device_code != code
            || t.device_code != code
            || t.device_id.is_empty()
            || info.device_id != t.device_id
            || !hex64(&t.endpoint_id)
            || info.endpoint_id != t.endpoint_id
            || !hex64(&t.cert_fingerprint)
            || t.lan_quic_port == 0
            || known.is_some_and(|tp| tp.device_id != t.device_id)
        {
            return Err(MISMATCH);
        }
        if let Some(tp) = id.trusted_peers.get(&t.device_id) {
            if (!tp.cert_fingerprint.is_empty()
                && !tp
                    .cert_fingerprint
                    .eq_ignore_ascii_case(&t.cert_fingerprint))
                || (!tp.endpoint_id.is_empty() && tp.endpoint_id != t.endpoint_id)
            {
                return Err(MISMATCH);
            }
        }
        #[cfg(any(target_os = "ios", target_os = "android"))]
        self.discover(&t.endpoint_id, &t.device_name).await?;
        let ip = self.match_ip(&t.device_id, &t.endpoint_id, &t.device_name)?;
        Ok(CodeTarget {
            addr: SocketAddr::new(ip, t.lan_quic_port),
            fingerprint: t.cert_fingerprint,
            device_id: t.device_id,
            endpoint_id: t.endpoint_id,
            code: code.to_string(),
            ticket: Some(info.ticket),
        })
    }
}

#[cfg(any(target_os = "macos", windows))]
pub fn path(ip: IpAddr) -> Option<(crate::wan::LinkMode, crate::wan::LinkTransport)> {
    use crate::wan::{LinkMode, LinkTransport};
    // Sample both values under one snapshot. Keep conservative relay budgets
    // while waiting for the first active status from the helper or system CLI.
    NETWORK.borrow().peer(ip).map(|p| {
        if p.direct {
            (LinkMode::WanDirect, LinkTransport::Tailscale)
        } else if p.active {
            (LinkMode::WanRelay, LinkTransport::Tailscale)
        } else {
            (LinkMode::WanRelay, LinkTransport::TailscalePending)
        }
    })
}

#[cfg(any(target_os = "macos", windows))]
/// The desktop client passes only filtered local status. Empty snapshots clear stale routes.
#[no_mangle]
pub unsafe extern "C" fn openuu_set_tailscale_json(json: *const c_char) -> i32 {
    if json.is_null() {
        return -1;
    }
    let Ok(mut network) = serde_json::from_slice::<Network>(CStr::from_ptr(json).to_bytes()) else {
        return -2;
    };
    network.peers.retain(|p| ts_socket::tail_ip(p.ip));
    if !network.plugin {
        network.socket = None
    }
    NETWORK.send_if_modified(|n| {
        if *n != network {
            *n = network;
            true
        } else {
            false
        }
    });
    0
}

// Keep the control stream alive until the last QUIC socket reference drops.
// A separate connected datagram FD preserves message boundaries and backpressure.
#[cfg(target_os = "macos")]
pub async fn bind(
    path: &str,
    port: u16,
    server: Option<quinn::ServerConfig>,
) -> io::Result<Endpoint> {
    tokio::time::timeout(Duration::from_secs(4), async {
        let stream = UnixStream::connect(path).await?;
        let (pipe, peer) = UnixDatagram::pair()?;
        for fd in [&pipe, &peer] {
            socket2::SockRef::from(fd).set_recv_buffer_size(512 * 1024)?;
        }
        let mut buf = [MaybeUninit::uninit(); rustix::cmsg_space!(ScmRights(1))];
        let mut ancillary = SendAncillaryBuffer::new(&mut buf);
        let fd = [peer.as_fd()];
        if !ancillary.push(SendAncillaryMessage::ScmRights(&fd)) {
            return Err(io::Error::other("cannot attach tsnet socket"));
        }
        let [hi, lo] = port.to_be_bytes();
        stream.writable().await?;
        if sendmsg(
            &stream,
            &[IoSlice::new(&[1, hi, lo])],
            &mut ancillary,
            SendFlags::empty(),
        )? != 3
        {
            return Err(io::Error::other("short tsnet request"));
        }
        drop(peer);
        let mut data = [0; 64];
        let n = pipe.recv(&mut data).await?;
        let addr = ts_socket::address(&data);
        if n != 6
            || !ts_socket::tail_ip(addr.ip())
            || addr.port() == 0
            || (port != 0 && addr.port() != port)
        {
            return Err(io::Error::other("invalid Tailscale bind reply"));
        }
        ts_socket::endpoint(addr, pipe, stream, server)
    })
    .await?
}

#[cfg(windows)]
pub async fn bind(
    token: &str,
    port: u16,
    server: Option<quinn::ServerConfig>,
) -> io::Result<Endpoint> {
    use sha2::{Digest, Sha256};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::windows::named_pipe::ClientOptions;

    tokio::time::timeout(Duration::from_secs(4), async {
        let path = format!(r"\\.\pipe\OpenUU-ts-{:x}", Sha256::digest(token.as_bytes()));
        let mut pipe = loop {
            match ClientOptions::new().open(&path) {
                Ok(pipe) => break pipe,
                Err(e) if e.raw_os_error() == Some(231) => {
                    tokio::time::sleep(Duration::from_millis(20)).await;
                }
                Err(e) => return Err(e),
            }
        };
        let [hi, lo] = port.to_be_bytes();
        pipe.write_all(&[1, hi, lo]).await?;
        if pipe.read_u16().await? != 6 {
            return Err(io::Error::other("Tailscale bind failed"));
        }
        let mut reply = [0; 6];
        pipe.read_exact(&mut reply).await?;
        let addr = ts_socket::address(&reply);
        if !ts_socket::tail_ip(addr.ip()) || addr.port() == 0 || (port != 0 && addr.port() != port) {
            return Err(io::Error::other("invalid Tailscale bind reply"));
        }
        ts_socket::endpoint(addr, ts_socket::Pipe::new(pipe), (), server)
    })
    .await?
}

impl Network {
    // A pending dial must not silently switch providers when settings change.
    pub async fn endpoint(&self, ip: IpAddr) -> io::Result<Endpoint> {
        let unavailable = || io::Error::other("Tailscale peer unavailable");
        if self.peer(ip).is_none() {
            return Err(unavailable());
        }
        #[cfg(any(target_os = "macos", windows))]
        if self.plugin {
            return bind(self.socket.as_deref().ok_or_else(unavailable)?, 0, None).await;
        }
        let local = self
            .local
            .filter(|ip| crate::wan::tail_ip(*ip))
            .ok_or_else(unavailable)?;
        #[cfg(any(target_os = "ios", target_os = "android"))]
        if mobile::tunnel_source(ip) != Some(local) {
            return Err(unavailable());
        }
        Endpoint::client(SocketAddr::new(local, 0))
    }
}

#[cfg(any(target_os = "macos", windows))]
pub async fn client(ip: IpAddr) -> io::Result<Option<Endpoint>> {
    if !ts_socket::tail_ip(ip) {
        return Ok(None);
    }
    let n = current();
    if n.plugin || n.peer(ip).is_some() {
        return n.endpoint(ip).await.map(Some);
    }
    Ok(None)
}

#[cfg(any(target_os = "macos", windows))]
pub struct Host {
    changes: watch::Receiver<Network>,
    endpoint: Option<(String, Endpoint)>,
    identity: DeviceIdentity,
    port: u16,
}
#[cfg(any(target_os = "macos", windows))]
impl Host {
    pub fn new(identity: DeviceIdentity, port: u16) -> Self {
        Self {
            changes: NETWORK.subscribe(),
            endpoint: None,
            identity,
            port,
        }
    }
    pub async fn accept(&mut self) -> quinn::Incoming {
        loop {
            let path = self.changes.borrow_and_update().socket.clone();
            if self.endpoint.as_ref().map(|(p, _)| p) != path.as_ref() {
                if let Some((_, ep)) = self.endpoint.take() {
                    ep.close(0u32.into(), b"plugin stopped");
                }
                if let Some(path) = path {
                    if let Ok(mut cfg) = quinn_server_config(&self.identity) {
                        cfg.transport_config(crate::transport::wan_transport_config());
                        if let Ok(ep) = bind(&path, self.port, Some(cfg)).await {
                            self.endpoint = Some((path, ep));
                            continue;
                        }
                    }
                    tokio::select! { _=self.changes.changed()=>{}, _=tokio::time::sleep(Duration::from_secs(2))=>{} }
                    continue;
                }
            }
            tokio::select! {
               _=self.changes.changed()=>{},
               Some(incoming)=async{self.endpoint.as_ref()?.1.accept().await},if self.endpoint.is_some()=>return incoming,
            }
        }
    }
}
#[cfg(any(target_os = "macos", windows))]
impl Drop for Host {
    fn drop(&mut self) {
        if let Some((_, ep)) = &self.endpoint {
            ep.close(0u32.into(), b"host stopped");
        }
    }
}

impl Network {
    pub fn private_target(
        &self,
        id: &DeviceIdentity,
        target: &str,
        default_port: u16,
    ) -> Option<(SocketAddr, Option<String>)> {
        let (host, port) = crate::ffi::split_host_and_port(target, default_port);
        if let Some(ip) = self.address(&host) {
            return Some((SocketAddr::new(ip, port), self.pin(id, ip)));
        }
        let (device, addr, fp) = if let Ok(ticket) = OpenUUTicket::decode(target) {
            let addr = self.candidate(&ticket)?;
            (ticket.device_id, addr, ticket.cert_fingerprint)
        } else {
            let tp = id.find_trusted_by_code_or_id(target)?;
            #[cfg(any(target_os = "macos", windows))]
            let addr = self
                .unique(|p| p.device == tp.device_id)
                .map(|ip| SocketAddr::new(ip, default_port))
                .or_else(|| self.candidate(&OpenUUTicket::decode(&tp.last_ticket).ok()?))?;
            #[cfg(any(target_os = "ios", target_os = "android"))]
            let addr = {
                let ip = self.match_ip(&tp.device_id, &tp.endpoint_id, &tp.device_name).ok()?;
                let port = OpenUUTicket::decode(&tp.last_ticket).ok()
                    .filter(|t| t.device_id == tp.device_id && t.lan_quic_port != 0)
                    .map_or(default_port, |t| t.lan_quic_port);
                SocketAddr::new(ip, port)
            };
            (tp.device_id.clone(), addr, tp.cert_fingerprint.clone())
        };
        let pin = id
            .trusted_peers
            .get(&device)
            .map(|p| p.cert_fingerprint.clone())
            .filter(|v| !v.is_empty())
            .unwrap_or(fp);
        (pin.len() == 64 && pin.bytes().all(|b| b.is_ascii_hexdigit())).then_some((addr, Some(pin)))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn matches_system_plugin_and_confirmed_binding_without_guessing() {
        let mut n: Network = serde_json::from_str(
            r#"{"only":true,"peers":[
             {"name":"office-mac.local","ip":"100.64.0.1"},
             {"name":"other","ip":"100.64.0.2"}
            ]}"#,
        )
        .unwrap();
        let endpoint = "a".repeat(64);
        let resolve = |net: &Network| net.match_ip("host", &endpoint, "Office Mac");
        assert_eq!(resolve(&n), Ok(n.peers[0].ip));
        n.peers[1].dns = "office-mac.test.ts.net.".into();
        assert_eq!(resolve(&n), Err(AMBIGUOUS));
        n.peers[1].dns = format!("ou-{}.test.ts.net.", &endpoint[..32]);
        assert_eq!(resolve(&n), Ok(n.peers[1].ip));
        n.peers[1].device = "different".into();
        assert_eq!(resolve(&n), Err(MISMATCH));
        n.peers[0].device = "host".into();
        assert_eq!(resolve(&n), Ok(n.peers[0].ip));
        n.peers[1].device = "host".into();
        assert_eq!(resolve(&n), Err(AMBIGUOUS));
    }

    #[tokio::test]
    async fn trusted_code_without_ticket_stays_local_and_rejects_duplicates() {
        use crate::identity::TrustedPeer;
        let mut id = DeviceIdentity::ephemeral("Client").unwrap();
        id.wan_config.coord_url.clear();
        let host = DeviceIdentity::ephemeral("Host").unwrap();
        let code = host.device_code.clone();
        let mut tp = TrustedPeer {
            device_id: host.device_id.clone(),
            device_name: "Host".into(),
            cert_fingerprint: host.cert_fingerprint.clone(),
            endpoint_id: host.endpoint_id_str(),
            device_code: code.clone(),
            last_relay_url: String::new(),
            last_ticket: String::new(),
            last_connected_ms: 1,
            allow_inbound: false,
        };
        let mut net = Network::default();
        assert!(matches!(
            net.resolve_code(&id, &code, "", 39481).await,
            Err(NO_PEERS)
        ));
        net.peers.push(Peer {
            name: format!("ou-{}", &tp.endpoint_id[..32]),
            ip: "100.65.2.1".parse().unwrap(),
            device: String::new(),
            active: false,
            direct: false,
            dns: String::new(),
        });
        assert!(matches!(
            net.resolve_code(&id, &code, "", 39481).await,
            Err(LOOKUP_FAILED)
        ));
        id.trusted_peers.insert(tp.device_id.clone(), tp.clone());
        let found = net.resolve_code(&id, &code, "", 39481).await.unwrap();
        assert_eq!(found.addr.to_string(), "100.65.2.1:39481");
        assert_eq!(found.fingerprint, host.cert_fingerprint);
        tp.device_id = "another".into();
        id.trusted_peers.insert(tp.device_id.clone(), tp);
        assert!(matches!(
            net.resolve_code(&id, &code, "", 39481).await,
            Err(AMBIGUOUS)
        ));
    }

    #[tokio::test]
    async fn lookup_must_match_the_requested_code_and_certified_host() {
        let id = DeviceIdentity::ephemeral("Client").unwrap();
        let host = DeviceIdentity::ephemeral("Host").unwrap();
        let mut net: Network =
            serde_json::from_str(r#"{"peers":[{"name":"Host","ip":"100.80.0.1"}]}"#).unwrap();
        let mut t = OpenUUTicket {
            v: 1,
            endpoint_id: host.endpoint_id_str(),
            device_name: "Host".into(),
            device_id: host.device_id.clone(),
            device_code: host.device_code.clone(),
            cert_fingerprint: host.cert_fingerprint,
            lan_quic_port: 39481,
            direct_addrs: vec!["192.0.2.1:1234".parse().unwrap()],
            relay_urls: vec![],
        };
        let mut response: crate::wan::CoordResolveResp =
            serde_json::from_value(serde_json::json!({
                "found":true,"online":true,"device_code":t.device_code,"device_id":t.device_id,
                "endpoint_id":t.endpoint_id,"ticket":t.encode().unwrap()
            }))
            .unwrap();
        let code = t.device_code.clone();
        assert_eq!(
            net.match_lookup(&id, &code, None, response.clone()).await
                .unwrap()
                .addr
                .ip(),
            net.peers[0].ip
        );
        assert!(matches!(
            net.match_lookup(&id, "000000000", None, response.clone()).await,
            Err(MISMATCH)
        ));
        response.device_id = "wrong".into();
        assert!(matches!(
            net.match_lookup(&id, &code, None, response.clone()).await,
            Err(MISMATCH)
        ));
        response.device_id = t.device_id.clone();
        t.cert_fingerprint.clear();
        response.ticket = t.encode().unwrap();
        assert!(matches!(
            net.match_lookup(&id, &code, None, response).await,
            Err(MISMATCH)
        ));
    }

    #[test]
    fn selects_only_known_unique_peers() {
        let id = DeviceIdentity::ephemeral("Mac").unwrap();
        let mut n: Network = serde_json::from_str(
            r#"{"only":true,"peers":[{"name":"Mac","ip":"100.70.2.1","dns":"mac.demo.ts.net."}]}"#,
        )
        .unwrap();
        assert_eq!(
            n.private_target(&id, "Mac.demo.ts.net:2345", 39481)
                .unwrap()
                .0
                .to_string(),
            "100.70.2.1:2345"
        );
        for name in ["example.com", "100.64.0.1", "127.0.0.1", "123456789"] {
            assert!(n.private_target(&id, name, 39481).is_none());
        }
        let mut t = OpenUUTicket {
            v: 1,
            endpoint_id: id.endpoint_id_str(),
            device_id: id.device_id.clone(),
            device_code: id.device_code.clone(),
            device_name: "Mac".into(),
            cert_fingerprint: String::new(),
            direct_addrs: vec![],
            relay_urls: vec![],
            lan_quic_port: 39481,
        };
        n.peers[0].name = format!("ou-{}", &t.endpoint_id[..32]);
        assert!(n.private_target(&id, &t.encode().unwrap(), 39481).is_none());
        t.cert_fingerprint = id.cert_fingerprint.clone();
        assert_eq!(
            n.private_target(&id, &t.encode().unwrap(), 39481)
                .unwrap()
                .1
                .unwrap(),
            id.cert_fingerprint
        );
        n.peers.push(n.peers[0].clone());
        assert!(n.candidate(&t).is_none());
        assert!(n.address("mac.demo.ts.net").is_none());
    }
}
