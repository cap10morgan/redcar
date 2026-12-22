import Foundation
import Network
import Security

enum LinkTLS {
    /// TLS 1.3 only, both ends authenticated by key. `accept` decides on the peer's key; there is
    /// no certificate authority and no name check, so it is the whole trust decision.
    static func parameters(
        identity: DeviceIdentity, queue: DispatchQueue, accept: @escaping @Sendable (Fingerprint) -> Bool
    ) throws -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_local_identity(options, try identity.tlsIdentity())
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv13)
        sec_protocol_options_set_peer_authentication_required(options, true)
        // A resumed session need not prove its key again, so it could outlive a removed device.
        sec_protocol_options_set_tls_resumption_enabled(options, false)
        sec_protocol_options_set_tls_tickets_enabled(options, false)
        // The certificate comes from the handshake itself. Asking the `sec_trust_t` for it would
        // first have the system judge the chain, which can take seconds and means nothing here.
        sec_protocol_options_set_verify_block(options, { metadata, _, complete in
            complete(peer(in: metadata).map(accept) ?? false)
        }, queue)

        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        // Notice a peer that vanished (sleep, lost Wi-Fi) in about 25 seconds.
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 3

        let parameters = NWParameters(tls: tls, tcp: tcp)
        // A dual-stack NWListener takes connections to the Mac's own Tailscale address but never
        // answers them (seen on macOS 27.3), so listeners use IPv4 only, and clients don't waste
        // time on anything else. Bonjour, MagicDNS names and 100.x addresses all work over IPv4.
        (parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
        return parameters
    }

    /// Whose key the finished handshake proved. Read it only once the connection is ready.
    static func peer(of connection: NWConnection) -> Fingerprint? {
        guard let tls = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata
        else { return nil }
        return peer(in: tls.securityProtocolMetadata)
    }

    private static func peer(in metadata: sec_protocol_metadata_t) -> Fingerprint? {
        var leaf: Fingerprint?
        var isFirst = true
        _ = sec_protocol_metadata_access_peer_certificate_chain(metadata) { certificate in
            if isFirst { leaf = fingerprint(of: sec_certificate_copy_ref(certificate).takeRetainedValue()) }
            isFirst = false
        }
        return leaf
    }

    private static func fingerprint(of certificate: SecCertificate) -> Fingerprint? {
        guard
            let key = SecCertificateCopyKey(certificate),
            let bytes = SecKeyCopyExternalRepresentation(key, nil) as Data?,
            bytes.count == 65, bytes.first == 4  // An uncompressed P-256 point. We issue nothing else.
        else { return nil }
        return Fingerprint(publicKey: bytes)
    }
}
