use std::{sync::Arc, time::Duration};

use rustls::{ClientConfig, pki_types::ServerName};
use rustls_platform_verifier::BuilderVerifierExt;
use tokio::{net::TcpStream, time::timeout};
use tokio_rustls::{TlsConnector, client::TlsStream};

use crate::{Fault, protocol::SignatureGate};

/// A client always authenticates the peer. No plaintext constructor, trust
/// callback or skip-verification flag crosses the application boundary.
pub struct Endpoint {
    host: String,
    port: u16,
    name: ServerName<'static>,
    connector: TlsConnector,
    pub(crate) signatures: SignatureGate,
}

impl Endpoint {
    pub fn new(
        host: String,
        port: u16,
        public_key: &str,
        require_signed: bool,
        fixture_ca_pem: Option<&[u8]>,
    ) -> Result<Self, Fault> {
        if port == 0 || host.len() > 255 {
            return Err(Fault::Invalid);
        }
        let name = ServerName::try_from(host.clone()).map_err(|_| Fault::Invalid)?;
        let signatures = SignatureGate::new(public_key, require_signed)?;
        let builder = ClientConfig::builder_with_provider(Arc::new(
            rustls::crypto::aws_lc_rs::default_provider(),
        ))
        .with_safe_default_protocol_versions()
        .map_err(|_| Fault::Tls)?;
        let config = match fixture_ca_pem {
            None => builder
                .with_platform_verifier()
                .map_err(|_| Fault::Tls)?
                .with_no_client_auth(),
            #[cfg(all(feature = "fixture-ca", debug_assertions))]
            Some(pem) if matches!(host.as_str(), "127.0.0.1" | "::1") && pem.len() <= 65536 => {
                use rustls::pki_types::{CertificateDer, pem::PemObject};
                // Explicit isolated test trust, scoped to this loopback connection.
                // Match host, validity, chain and TLS signature normally.
                let mut roots = rustls::RootCertStore::empty();
                for cert in CertificateDer::pem_slice_iter(pem) {
                    roots
                        .add(cert.map_err(|_| Fault::Tls)?)
                        .map_err(|_| Fault::Tls)?;
                }
                if roots.is_empty() {
                    return Err(Fault::Tls);
                }
                builder.with_root_certificates(roots).with_no_client_auth()
            }
            Some(_) => return Err(Fault::Invalid),
        };
        Ok(Self {
            host,
            port,
            name,
            connector: TlsConnector::from(Arc::new(config)),
            signatures,
        })
    }

    pub(crate) async fn connect(&self) -> Result<TlsStream<TcpStream>, Fault> {
        timeout(Duration::from_secs(15), async {
            let socket = TcpStream::connect((self.host.as_str(), self.port))
                .await
                .map_err(|_| Fault::Network)?;
            socket.set_nodelay(true).map_err(|_| Fault::Network)?;
            self.connector
                .connect(self.name.clone(), socket)
                .await
                .map_err(|_| Fault::Tls)
        })
        .await
        .map_err(|_| Fault::TimedOut)?
    }
}
