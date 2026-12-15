// SPDX-License-Identifier: AGPL-3.0-or-later
//! SRV для явно введённого имени. Конфигурация DNS берётся с устройства.
use hickory_resolver::TokioResolver;
use serde::Serialize;
use std::time::Duration;

#[derive(Debug, Serialize)]
pub(crate) struct Target {
    host: String,
    port: u16,
    priority: u16,
    weight: u16,
}

fn query_name(domain: &str) -> Option<String> {
    let domain = domain.strip_suffix('.').unwrap_or(domain);
    if domain.len() > 238
        || domain.parse::<std::net::IpAddr>().is_ok()
        || !domain.split('.').all(|label| {
            (1..=63).contains(&label.len())
                && !label.starts_with('-')
                && !label.ends_with('-')
                && label
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b == b'-')
        })
    {
        return None;
    }
    Some(format!("_kitsulan._tcp.{domain}."))
}

#[tauri::command]
pub(crate) async fn instance_srv(domain: String) -> Result<Vec<Target>, ()> {
    let name = query_name(&domain).ok_or(())?;
    let mut builder = TokioResolver::builder_tokio().map_err(|_| ())?;
    builder.options_mut().timeout = Duration::from_secs(2);
    builder.options_mut().attempts = 1;
    lookup(builder.build(), name).await
}

async fn lookup(resolver: TokioResolver, name: String) -> Result<Vec<Target>, ()> {
    let records = resolver.srv_lookup(name).await.map_err(|_| ())?;
    Ok(records
        .iter()
        .map(|record| Target {
            host: record.target().to_ascii(),
            port: record.port(),
            priority: record.priority(),
            weight: record.weight(),
        })
        .collect())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn resolves_srv_over_udp() {
        use hickory_resolver::{
            config::{NameServerConfig, ResolverConfig},
            name_server::TokioConnectionProvider,
            proto::xfer::Protocol,
        };
        let socket = std::net::UdpSocket::bind("127.0.0.1:0").unwrap();
        socket
            .set_read_timeout(Some(Duration::from_secs(3)))
            .unwrap();
        let mut config = ResolverConfig::new();
        config.add_name_server(NameServerConfig::new(
            socket.local_addr().unwrap(),
            Protocol::Udp,
        ));
        let dns = std::thread::spawn(move || {
            let mut packet = [0; 1024];
            let (len, peer) = socket.recv_from(&mut packet).unwrap();
            let question = b"\x09_kitsulan\x04_tcp\x04play\x04test\x00\x00\x21\x00\x01";
            assert!(packet[12..len].starts_with(question));
            let mut reply = packet[..2].to_vec();
            reply.extend(b"\x81\x80\x00\x01\x00\x01\x00\x00\x00\x00");
            reply.extend(question);
            // SRV, TTL 60, priority 1, weight 5, port 8443, chat.test.
            reply.extend(b"\xc0\x0c\x00\x21\x00\x01\x00\x00\x00\x3c\x00\x11\x00\x01\x00\x05\x20\xfb\x04chat\x04test\x00");
            socket.send_to(&reply, peer).unwrap();
        });
        let result = tauri::async_runtime::block_on(async {
            let resolver =
                TokioResolver::builder_with_config(config, TokioConnectionProvider::default())
                    .build();
            lookup(resolver, query_name("play.test").unwrap()).await
        });
        dns.join().unwrap();
        let targets = result.unwrap();
        assert_eq!(targets.len(), 1);
        let t = &targets[0];
        assert_eq!(
            (t.host.as_str(), t.port, t.priority, t.weight),
            ("chat.test.", 8443, 1, 5)
        );
    }

    #[test]
    fn only_absolute_kitsulan_queries() {
        assert_eq!(
            query_name("play.lan.").as_deref(),
            Some("_kitsulan._tcp.play.lan.")
        );
        for bad in [
            "",
            "127.0.0.1",
            "::1",
            "-test.org",
            "foo..org",
            "a:443",
            "https://a.org",
            "_other._tcp.example.org",
            &"x".repeat(64),
        ] {
            assert_eq!(query_name(bad), None);
        }
    }
}
