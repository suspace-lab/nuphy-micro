import Foundation
import IOKit.hid

public enum VIAUSBConnectionState: Equatable, Sendable {
    case disconnected
    case connected(productName: String)
}

public final class VIAUSBTransport: VIAReportTransport, @unchecked Sendable {
    public static let usagePage = 0xFF60
    public static let usage = 0x61

    public let connectionStates: AsyncStream<VIAUSBConnectionState>

    private struct PendingRequest {
        let report: [UInt8]
        let timeout: Duration
        let continuation: CheckedContinuation<[UInt8], Error>
    }

    private let definition: VIADeviceDefinition
    private let queue = DispatchQueue(label: "com.qiaosu.NuphyMicro.VIAKit.usb")
    private let stateContinuation: AsyncStream<VIAUSBConnectionState>.Continuation
    private let inputBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: VIAFrame.size)
    private var manager: IOHIDManager?
    private var device: IOHIDDevice?
    private var requests: [PendingRequest] = []
    private var activeRequest: PendingRequest?
    private var timeoutWorkItem: DispatchWorkItem?
    private var stopped = false

    public init(definition: VIADeviceDefinition = .air60V2) {
        self.definition = definition
        let stream = AsyncStream<VIAUSBConnectionState>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )
        connectionStates = stream.stream
        stateContinuation = stream.continuation
        queue.sync { start() }
    }

    deinit {
        stateContinuation.finish()
        queue.sync { stop() }
        inputBuffer.deallocate()
    }

    public func request(_ report: [UInt8], timeout: Duration) async throws -> [UInt8] {
        guard report.count == VIAFrame.size else {
            throw VIAError.malformedResponse(command: report.first ?? 0)
        }
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [weak self] in
                guard let self, !stopped else {
                    continuation.resume(throwing: VIAError.deviceNotConnected)
                    return
                }
                requests.append(PendingRequest(
                    report: report, timeout: timeout, continuation: continuation
                ))
                sendNextIfPossible()
            }
        }
    }

    public func refresh() {
        queue.async { [weak self] in
            self?.stop()
            self?.stopped = false
            self?.start()
        }
    }

    static func matchingProperties(for definition: VIADeviceDefinition) -> [String: Any] {
        [
            kIOHIDVendorIDKey as String: definition.vendorID,
            kIOHIDProductIDKey as String: definition.productID,
            kIOHIDDeviceUsagePageKey as String: usagePage,
            kIOHIDDeviceUsageKey as String: usage,
            kIOHIDTransportKey as String: "USB",
        ]
    }

    private func start() {
        guard manager == nil else { return }
        stateContinuation.yield(.disconnected)
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(
            manager, Self.matchingProperties(for: definition) as CFDictionary
        )
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, Self.matched, context)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, Self.removed, context)
        IOHIDManagerSetDispatchQueue(manager, queue)
        self.manager = manager
        let result = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerActivate(manager)
        if result != kIOReturnSuccess { stateContinuation.yield(.disconnected) }
    }

    private func stop() {
        stopped = true
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        failAll(with: .deviceNotConnected)
        device = nil
        if let manager {
            IOHIDManagerCancel(manager)
            _ = IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        manager = nil
    }

    private func handleMatched(_ candidate: IOHIDDevice) {
        guard device == nil else { return }
        device = candidate
        IOHIDDeviceRegisterInputReportCallback(
            candidate, inputBuffer, VIAFrame.size, Self.input, Unmanaged.passUnretained(self).toOpaque()
        )
        let name = IOHIDDeviceGetProperty(candidate, kIOHIDProductKey as CFString) as? String
            ?? definition.name
        stateContinuation.yield(.connected(productName: name))
        sendNextIfPossible()
    }

    private func handleRemoved(_ candidate: IOHIDDevice) {
        guard let device, CFEqual(device, candidate) else { return }
        self.device = nil
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        failAll(with: .deviceNotConnected)
        stateContinuation.yield(.disconnected)
    }

    private func handleInput(_ pointer: UnsafeMutablePointer<UInt8>, length: CFIndex) {
        guard length == VIAFrame.size, let activeRequest else { return }
        let response = Array(UnsafeBufferPointer(start: pointer, count: VIAFrame.size))
        guard VIAFrame.responseMatches(response, request: activeRequest.report) else { return }
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        self.activeRequest = nil
        activeRequest.continuation.resume(returning: response)
        sendNextIfPossible()
    }

    private func sendNextIfPossible() {
        guard activeRequest == nil, let device, !requests.isEmpty else { return }
        let request = requests.removeFirst()
        activeRequest = request
        let result = request.report.withUnsafeBufferPointer { buffer in
            IOHIDDeviceSetReport(
                device, kIOHIDReportTypeOutput, 0, buffer.baseAddress!, VIAFrame.size
            )
        }
        guard result == kIOReturnSuccess else {
            activeRequest = nil
            request.continuation.resume(throwing: VIAError.transportFailed(result))
            sendNextIfPossible()
            return
        }

        let timeout = DispatchWorkItem { [weak self] in
            guard let self, let active = activeRequest,
                  active.report == request.report else { return }
            activeRequest = nil
            active.continuation.resume(throwing: VIAError.timedOut)
            sendNextIfPossible()
        }
        timeoutWorkItem = timeout
        queue.asyncAfter(deadline: .now() + request.timeout.timeInterval, execute: timeout)
    }

    private func failAll(with error: VIAError) {
        if let activeRequest { activeRequest.continuation.resume(throwing: error) }
        activeRequest = nil
        let queued = requests
        requests.removeAll(keepingCapacity: false)
        for request in queued { request.continuation.resume(throwing: error) }
    }

    private static let matched: IOHIDDeviceCallback = { context, result, _, device in
        guard result == kIOReturnSuccess, let context else { return }
        Unmanaged<VIAUSBTransport>.fromOpaque(context).takeUnretainedValue()
            .handleMatched(device)
    }

    private static let removed: IOHIDDeviceCallback = { context, _, _, device in
        guard let context else { return }
        Unmanaged<VIAUSBTransport>.fromOpaque(context).takeUnretainedValue()
            .handleRemoved(device)
    }

    private static let input: IOHIDReportCallback = {
        context, result, _, _, _, report, length in
        guard result == kIOReturnSuccess, let context else { return }
        Unmanaged<VIAUSBTransport>.fromOpaque(context).takeUnretainedValue()
            .handleInput(report, length: length)
    }
}

private extension Duration {
    var timeInterval: TimeInterval {
        let components = self.components
        return TimeInterval(components.seconds)
            + TimeInterval(components.attoseconds) / 1_000_000_000_000_000_000
    }
}
