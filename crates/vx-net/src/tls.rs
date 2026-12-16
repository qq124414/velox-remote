use std::sync::Arc;
use std::time::Duration;

use quinn::crypto::rustls::{QuicClientConfig, QuicServerConfig};
use rustls::client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier};
use rustls::crypto::{verify_tls12_signature, verify_tls13_signature, CryptoProvider};
use rustls::pki_types::{CertificateDer, PrivateKeyDer, PrivatePkcs8KeyDer, ServerName, UnixTime};
use rustls::{DigitallySignedStruct, Error as TlsError, SignatureScheme};
use vx_protocol::ALPN_VELOX;

use crate::{NetError, Result};

#[allow(deprecated)]
fn ring_provider() -> Arc<CryptoProvider> {
    Arc::new(rustls::crypto::ring::default_provider())
}

/// Shared low-latency QUIC transport configuration tuned for 4K@120Hz / 2K@170Hz streaming.
pub fn build_transport_config() -> Arc<quinn::TransportConfig> {
    let mut transport = quinn::TransportConfig::default();
    transport.datagram_receive_buffer_size(Some(4 * 1024 * 1024));
    transport.datagram_send_buffer_size(4 * 1024 * 1024);
    transport.initial_mtu(1350);
    transport.min_mtu(1280);
    transport.keep_alive_interval(Some(Duration::from_secs(3)));
    if let Ok(timeout) = Duration::from_secs(15).try_into() {
        transport.max_idle_timeout(Some(timeout));
    }
    transport.congestion_controller_factory(Arc::new(quinn::congestion::BbrConfig::default()));
    Arc::new(transport)
}

/// Generate an ephemeral ECDSA P-256 self-signed X.509 certificate using `ring` and build
/// a `quinn::ServerConfig` with ALPN `velox-remote/1`.
pub fn build_server_config(device_id: &str) -> Result<quinn::ServerConfig> {
    let key_pair = rcgen::KeyPair::generate_for(&rcgen::PKCS_ECDSA_P256_SHA256)
        .map_err(|e| NetError::Tls(e.to_string()))?;

    let mut params = rcgen::CertificateParams::new(vec![
        "velox.local".to_string(),
        "localhost".to_string(),
        format!("{device_id}.velox.local"),
    ])
    .map_err(|e| NetError::Tls(e.to_string()))?;
    params
        .distinguished_name
        .push(rcgen::DnType::CommonName, format!("Velox-{device_id}"));

    let cert = params
        .self_signed(&key_pair)
        .map_err(|e| NetError::Tls(e.to_string()))?;

    let cert_der = CertificateDer::from(cert.der().to_vec());
    let key_der = PrivateKeyDer::Pkcs8(PrivatePkcs8KeyDer::from(key_pair.serialize_der()));

    let mut server_crypto = rustls::ServerConfig::builder_with_provider(ring_provider())
        .with_safe_default_protocol_versions()
        .map_err(|e| NetError::Tls(e.to_string()))?
        .with_no_client_auth()
        .with_single_cert(vec![cert_der], key_der)
        .map_err(|e| NetError::Tls(e.to_string()))?;
    server_crypto.alpn_protocols = vec![ALPN_VELOX.to_vec()];
    server_crypto.max_early_data_size = 0;

    let quic_server =
        QuicServerConfig::try_from(server_crypto).map_err(|e| NetError::Tls(e.to_string()))?;
    let mut cfg = quinn::ServerConfig::with_crypto(Arc::new(quic_server));
    cfg.transport_config(build_transport_config());
    Ok(cfg)
}

/// Build a `quinn::ClientConfig` backed by `ring` TLS 1.3 for peer-to-peer Velox sessions.
/// Peer authenticity is enforced via the encrypted Velox PIN / trust-token handshake.
pub fn build_client_config() -> Result<quinn::ClientConfig> {
    let provider = ring_provider();
    let verifier = Arc::new(VeloxPeerCertVerifier {
        provider: Arc::clone(&provider),
    });

    let mut client_crypto = rustls::ClientConfig::builder_with_provider(provider)
        .with_safe_default_protocol_versions()
        .map_err(|e| NetError::Tls(e.to_string()))?
        .dangerous()
        .with_custom_certificate_verifier(verifier)
        .with_no_client_auth();
    client_crypto.alpn_protocols = vec![ALPN_VELOX.to_vec()];

    let quic_client =
        QuicClientConfig::try_from(client_crypto).map_err(|e| NetError::Tls(e.to_string()))?;
    let mut cfg = quinn::ClientConfig::new(Arc::new(quic_client));
    cfg.transport_config(build_transport_config());
    Ok(cfg)
}

#[derive(Debug)]
struct VeloxPeerCertVerifier {
    provider: Arc<CryptoProvider>,
}

impl ServerCertVerifier for VeloxPeerCertVerifier {
    fn verify_server_cert(
        &self,
        end_entity: &CertificateDer<'_>,
        _intermediates: &[CertificateDer<'_>],
        _server_name: &ServerName<'_>,
        _ocsp_response: &[u8],
        _now: UnixTime,
    ) -> std::result::Result<ServerCertVerified, TlsError> {
        // Ensure a non-empty DER certificate was presented; identity & PIN are authenticated
        // inside the encrypted QUIC control handshake.
        if end_entity.as_ref().is_empty() {
            return Err(TlsError::InvalidCertificate(
                rustls::CertificateError::BadEncoding,
            ));
        }
        Ok(ServerCertVerified::assertion())
    }

    fn verify_tls12_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> std::result::Result<HandshakeSignatureValid, TlsError> {
        verify_tls12_signature(
            message,
            cert,
            dss,
            &self.provider.signature_verification_algorithms,
        )
    }

    fn verify_tls13_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> std::result::Result<HandshakeSignatureValid, TlsError> {
        verify_tls13_signature(
            message,
            cert,
            dss,
            &self.provider.signature_verification_algorithms,
        )
    }

    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        self.provider
            .signature_verification_algorithms
            .supported_schemes()
    }
}
