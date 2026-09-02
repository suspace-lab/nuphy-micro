import Darwin
import Foundation

enum CodexMicroShimServerError: Error, LocalizedError, Equatable {
    case socketPathTooLong
    case systemCall(String, String)
    case notConnected

    var errorDescription: String? {
        switch self {
        case .socketPathTooLong:
            "Codex Micro socket path is too long"
        case let .systemCall(operation, message):
            "Codex Micro \(operation) failed: \(message)"
        case .notConnected:
            "ChatGPT has not opened the synthetic Codex Micro"
        }
    }
}

/// A single-client synthetic HID endpoint. ChatGPT writes output reports to
/// this socket through the process-local node-hid shim; responses and optional
/// Agent Key reports travel back over the same fixed-size stream.
final class CodexMicroShimDeviceServer: @unchecked Sendable {
    let socketPath: String
    var onConnectionChanged: (@Sendable (Bool) -> Void)?
    var onReport: (@Sendable ([UInt8]) -> Void)?
    var onKeyBrightnessChanged: (@Sendable (Int) -> Void)?

    private let stateLock = NSLock()
    private let writeLock = NSLock()
    private let queue = DispatchQueue(label: "com.qiaosu.NuphyMicro.codex-micro-shim")
    private var listeningDescriptor: Int32 = -1
    private var clientDescriptor: Int32 = -1
    private var running = false
    private var deviceStatus = CodexMicroDeviceStatus()

    init(socketPath: String) {
        self.socketPath = socketPath
    }

    deinit {
        stop()
    }

    func start() throws {
        let directory = URL(fileURLWithPath: socketPath).deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        _ = Darwin.unlink(socketPath)

        let pathBytes = Array(socketPath.utf8CString)
        var address = sockaddr_un()
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard pathBytes.count <= capacity else { throw CodexMicroShimServerError.socketPathTooLong }

        let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw systemError("socket") }
        var noSigPipe: Int32 = 1
        _ = withUnsafePointer(to: &noSigPipe) {
            setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, $0, socklen_t(MemoryLayout<Int32>.size))
        }

        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutablePointer(to: &address.sun_path) { tuplePointer in
            tuplePointer.withMemoryRebound(to: CChar.self, capacity: capacity) { pointer in
                for (index, byte) in pathBytes.enumerated() { pointer[index] = byte }
            }
        }
        let offset = MemoryLayout<sockaddr_un>.offset(of: \sockaddr_un.sun_path) ?? 0
        let length = socklen_t(offset + pathBytes.count)
        let bindResult = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(descriptor, $0, length)
            }
        }
        guard bindResult == 0 else {
            let error = systemError("bind")
            Darwin.close(descriptor)
            throw error
        }
        guard Darwin.listen(descriptor, 1) == 0 else {
            let error = systemError("listen")
            Darwin.close(descriptor)
            throw error
        }
        _ = Darwin.chmod(socketPath, S_IRUSR | S_IWUSR)

        stateLock.withLock {
            listeningDescriptor = descriptor
            running = true
        }
        queue.async { [weak self] in self?.acceptLoop() }
    }

    func stop() {
        let descriptors = stateLock.withLock { () -> (Int32, Int32) in
            guard running || listeningDescriptor >= 0 || clientDescriptor >= 0 else {
                return (-1, -1)
            }
            running = false
            let values = (listeningDescriptor, clientDescriptor)
            listeningDescriptor = -1
            clientDescriptor = -1
            return values
        }
        if descriptors.1 >= 0 {
            Darwin.shutdown(descriptors.1, SHUT_RDWR)
            Darwin.close(descriptors.1)
        }
        if descriptors.0 >= 0 {
            Darwin.shutdown(descriptors.0, SHUT_RDWR)
            Darwin.close(descriptors.0)
        }
        _ = Darwin.unlink(socketPath)
    }

    func sendAgentKey(slot: Int) throws {
        try send(try CodexMicroShimFrameEncoder.agentKey(slot: slot))
    }

    func updateDeviceStatus(_ status: CodexMicroDeviceStatus) {
        stateLock.withLock { deviceStatus = status }
    }

    private func acceptLoop() {
        while stateLock.withLock({ running }) {
            let listener = stateLock.withLock { listeningDescriptor }
            guard listener >= 0 else { return }
            let accepted = Darwin.accept(listener, nil, nil)
            if accepted < 0 {
                if errno == EINTR { continue }
                return
            }
            var noSigPipe: Int32 = 1
            _ = withUnsafePointer(to: &noSigPipe) {
                setsockopt(accepted, SOL_SOCKET, SO_NOSIGPIPE, $0, socklen_t(MemoryLayout<Int32>.size))
            }
            let previous = stateLock.withLock { () -> Int32 in
                let value = clientDescriptor
                clientDescriptor = accepted
                return value
            }
            if previous >= 0 { Darwin.close(previous) }
            onConnectionChanged?(true)
            serve(descriptor: accepted)
            let wasCurrent = stateLock.withLock { () -> Bool in
                guard clientDescriptor == accepted else { return false }
                clientDescriptor = -1
                return true
            }
            Darwin.close(accepted)
            if wasCurrent { onConnectionChanged?(false) }
        }
    }

    private func serve(descriptor: Int32) {
        var received = Data()
        var decoder = CodexMicroShimRequestDecoder()
        var bytes = [UInt8](repeating: 0, count: 4_096)

        while stateLock.withLock({ running && clientDescriptor == descriptor }) {
            let count = Darwin.recv(descriptor, &bytes, bytes.count, 0)
            if count < 0 {
                if errno == EINTR { continue }
                return
            }
            guard count > 0 else { return }
            received.append(contentsOf: bytes.prefix(count))
            while received.count >= 64 {
                let frame = Array(received.prefix(64))
                received.removeFirst(64)
                onReport?(frame)
                guard let requests = try? decoder.feed(frame) else {
                    decoder.reset()
                    continue
                }
                for request in requests {
                    if let brightness = request.keyBrightnessPercent {
                        onKeyBrightnessChanged?(brightness)
                    }
                    let status = stateLock.withLock { deviceStatus }
                    guard let response = try? CodexMicroShimFrameEncoder.response(
                        to: request,
                        status: status
                    ) else {
                        continue
                    }
                    try? send(response)
                }
            }
        }
    }

    private func send(_ data: Data) throws {
        try writeLock.withLock {
            let descriptor = stateLock.withLock { clientDescriptor }
            guard descriptor >= 0 else { throw CodexMicroShimServerError.notConnected }
            try data.withUnsafeBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress else { return }
                var offset = 0
                while offset < rawBuffer.count {
                    let count = Darwin.send(
                        descriptor,
                        base.advanced(by: offset),
                        rawBuffer.count - offset,
                        0
                    )
                    if count < 0 {
                        if errno == EINTR { continue }
                        throw systemError("write")
                    }
                    guard count > 0 else { throw CodexMicroShimServerError.notConnected }
                    offset += count
                }
            }
        }
    }

    private func systemError(_ operation: String) -> CodexMicroShimServerError {
        .systemCall(operation, String(cString: strerror(errno)))
    }
}

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
