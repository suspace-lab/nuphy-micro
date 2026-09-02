import Foundation
import IOKit.hid

/// Owns an independently-created IOHIDDevice for input reports.
///
/// Devices delivered by an activated IOHIDManager are already activated on
/// macOS 15 and later. Registering an input report callback on those device
/// objects aborts the process. A fresh device created from the same IOService
/// lets us register the callback before activation, as required by IOHIDLib.
final class HIDInputReportMonitor: @unchecked Sendable {
    private let device: IOHIDDevice
    private let buffer: UnsafeMutablePointer<UInt8>
    private let bufferSize: Int
    private let reportHandler: @Sendable ([UInt8]) -> Void
    private var isCancelled = false

    static func start(
        sourceDevice: IOHIDDevice,
        queue: DispatchQueue,
        bufferSize: Int,
        reportHandler: @escaping @Sendable ([UInt8]) -> Void
    ) -> HIDInputReportMonitor? {
        let service = IOHIDDeviceGetService(sourceDevice)
        guard service != 0,
              let inputDevice = IOHIDDeviceCreate(kCFAllocatorDefault, service) else {
            return nil
        }

        let monitor = HIDInputReportMonitor(
            device: inputDevice,
            bufferSize: bufferSize,
            reportHandler: reportHandler
        )
        guard IOHIDDeviceOpen(inputDevice, IOOptionBits(kIOHIDOptionsTypeNone))
                == kIOReturnSuccess else {
            return nil
        }

        let retainedMonitor = Unmanaged.passRetained(monitor)
        IOHIDDeviceRegisterInputReportCallback(
            inputDevice,
            monitor.buffer,
            bufferSize,
            Self.inputReportCallback,
            retainedMonitor.toOpaque()
        )
        IOHIDDeviceSetDispatchQueue(inputDevice, queue)
        IOHIDDeviceSetCancelHandler(inputDevice) {
            _ = IOHIDDeviceClose(inputDevice, IOOptionBits(kIOHIDOptionsTypeNone))
            retainedMonitor.release()
        }
        IOHIDDeviceActivate(inputDevice)
        return monitor
    }

    private init(
        device: IOHIDDevice,
        bufferSize: Int,
        reportHandler: @escaping @Sendable ([UInt8]) -> Void
    ) {
        self.device = device
        self.bufferSize = bufferSize
        self.reportHandler = reportHandler
        buffer = .allocate(capacity: bufferSize)
        buffer.initialize(repeating: 0, count: bufferSize)
    }

    deinit {
        buffer.deallocate()
    }

    func cancel() {
        guard !isCancelled else { return }
        isCancelled = true
        IOHIDDeviceCancel(device)
    }

    private static let inputReportCallback: IOHIDReportCallback = {
        context, result, _, _, _, report, reportLength in
        guard result == kIOReturnSuccess, let context, reportLength > 0 else { return }
        let monitor = Unmanaged<HIDInputReportMonitor>
            .fromOpaque(context).takeUnretainedValue()
        guard reportLength <= monitor.bufferSize else { return }
        monitor.reportHandler(Array(UnsafeBufferPointer(start: report, count: reportLength)))
    }
}
