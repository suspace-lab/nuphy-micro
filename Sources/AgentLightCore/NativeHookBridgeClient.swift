import Darwin
import Foundation

public enum NativeHookBridgeResult: Equatable, Sendable {
    case delivered
    case invalidPayload
    case unavailable
}

/// Short-lived hook-side client. It only validates/enriches the provider
/// envelope and forwards one bounded JSON line to the local Unix socket.
public enum NativeHookBridgeClient {
    public static let maximumPayloadSize = 1_048_576

    public static func forward(
        provider: AgentProviderID,
        eventName: String?,
        payload: Data,
        socketPath: String = NuphyMicroPaths.nativeHookSocketPath,
        now: Date = Date()
    ) -> NativeHookBridgeResult {
        guard !payload.isEmpty, payload.count <= maximumPayloadSize,
              let event = try? NativeHookEnvelope.decode(
                  provider: provider,
                  fallbackEventName: eventName,
                  payload: payload,
                  now: now
              ),
              var encoded = try? JSONEncoder().encode(event)
        else { return .invalidPayload }
        encoded.append(0x0a)

        let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return .unavailable }
        defer { Darwin.close(descriptor) }
        var noSigPipe: Int32 = 1
        _ = withUnsafePointer(to: &noSigPipe) {
            setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, $0, socklen_t(MemoryLayout<Int32>.size))
        }
        var timeout = timeval(tv_sec: 0, tv_usec: 150_000)
        _ = withUnsafePointer(to: &timeout) {
            setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, $0, socklen_t(MemoryLayout<timeval>.size))
        }

        let pathBytes = Array(socketPath.utf8CString)
        var address = sockaddr_un()
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard pathBytes.count <= capacity else { return .unavailable }
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutablePointer(to: &address.sun_path) { tuplePointer in
            tuplePointer.withMemoryRebound(to: CChar.self, capacity: capacity) { pointer in
                for (index, byte) in pathBytes.enumerated() { pointer[index] = byte }
            }
        }
        let offset = MemoryLayout<sockaddr_un>.offset(of: \sockaddr_un.sun_path) ?? 0
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(offset + pathBytes.count))
            }
        }
        guard connected == 0 else { return .unavailable }

        let sent = encoded.withUnsafeBytes { buffer -> Bool in
            guard let base = buffer.baseAddress else { return false }
            var position = 0
            while position < buffer.count {
                let count = Darwin.send(descriptor, base.advanced(by: position), buffer.count - position, 0)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return false }
                position += count
            }
            return true
        }
        return sent ? .delivered : .unavailable
    }
}
