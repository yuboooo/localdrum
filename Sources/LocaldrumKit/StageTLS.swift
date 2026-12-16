import CryptoKit
import Foundation
import Network

/// Connection parameters for the stage: WebSocket over TLS with a pre-shared key derived from the pairing code —
/// the pattern of Apple's "Building a custom peer-to-peer protocol" sample (Network.framework). Only devices that
/// know the code complete the handshake; the code itself never travels. Local network (and Wi-Fi peer-to-peer)
/// only.
public enum StageTLS {
    public static func parameters(code: String) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let key = SymmetricKey(data: Data(code.utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: Data("localdrum-stage".utf8), using: key)
        let psk = mac.withUnsafeBytes { DispatchData(bytes: $0) }
        let identity = Data("localdrum-stage".utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(tls.securityProtocolOptions, psk as __DispatchData, identity as __DispatchData)
        sec_protocol_options_append_tls_ciphersuite(tls.securityProtocolOptions, tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
        let params = NWParameters(tls: tls)
        params.includePeerToPeer = true
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        ws.maximumMessageSize = 8 << 20
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        return params
    }
}
