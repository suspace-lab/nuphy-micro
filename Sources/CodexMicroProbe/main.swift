import AgentLightCore
import Foundation
import IOKit.hid

struct DeviceDescription: Codable {
    let registryID: UInt64
    let vendorID: Int?
    let productID: Int?
    let manufacturer: String?
    let product: String?
    let transport: String?
    let primaryUsagePage: Int?
    let primaryUsage: Int?
    let maxInputReportSize: Int?
    let maxOutputReportSize: Int?
    let maxFeatureReportSize: Int?
}

enum ProbeError: LocalizedError {
    case managerOpenFailed(IOReturn)
    case captureTooLarge
    case invalidHexLine(Int)

    var errorDescription: String? {
        switch self {
        case .managerOpenFailed(let status):
            "Could not open IOHIDManager (0x\(String(UInt32(bitPattern: status), radix: 16)))"
        case .captureTooLarge:
            "Capture is larger than the 5 MB safety limit"
        case .invalidHexLine(let line):
            "Capture line \(line) is not one 63/64-byte hexadecimal report"
        }
    }
}

private func decodeHex(_ text: Substring, lineNumber: Int) throws -> [UInt8] {
    let compact = text.filter { !$0.isWhitespace }
    guard compact.count == 126 || compact.count == 128 else {
        throw ProbeError.invalidHexLine(lineNumber)
    }
    var bytes: [UInt8] = []
    bytes.reserveCapacity(compact.count / 2)
    var index = compact.startIndex
    while index < compact.endIndex {
        let next = compact.index(index, offsetBy: 2)
        guard let byte = UInt8(compact[index..<next], radix: 16) else {
            throw ProbeError.invalidHexLine(lineNumber)
        }
        bytes.append(byte)
        index = next
    }
    return bytes
}

private func decodeCapture(at path: String) throws {
    let url = URL(filePath: path)
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    if let size = attributes[.size] as? NSNumber, size.intValue > 5 * 1024 * 1024 {
        throw ProbeError.captureTooLarge
    }
    let text = try String(contentsOf: url, encoding: .utf8)
    var decoder = CodexMicroReportDecoder()
    var snapshots: [CodexMicroSnapshot] = []
    var previousSnapshot: CodexMicroSnapshot?
    var generation: UInt32 = 1
    for (offset, rawLine) in text.split(whereSeparator: \.isNewline).enumerated() {
        let line = rawLine.trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty, !line.hasPrefix("#") else { continue }
        for message in try decoder.feed(try decodeHex(line[...], lineNumber: offset + 1)) {
            guard let snapshot = try CodexMicroThreadStatusDecoder.snapshot(
                from: message,
                generation: generation,
                previous: previousSnapshot
            ) else { continue }
            snapshots.append(snapshot)
            previousSnapshot = snapshot
            generation = generation == UInt32.max ? 1 : generation + 1
        }
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    FileHandle.standardOutput.write(try encoder.encode(snapshots))
    FileHandle.standardOutput.write(Data("\n".utf8))
}

private func integerProperty(_ key: String, of device: IOHIDDevice) -> Int? {
    (IOHIDDeviceGetProperty(device, key as CFString) as? NSNumber)?.intValue
}

private func stringProperty(_ key: String, of device: IOHIDDevice) -> String? {
    IOHIDDeviceGetProperty(device, key as CFString) as? String
}

private func describe(_ device: IOHIDDevice) -> DeviceDescription {
    var registryID: UInt64 = 0
    IORegistryEntryGetRegistryEntryID(IOHIDDeviceGetService(device), &registryID)
    return DeviceDescription(
        registryID: registryID,
        vendorID: integerProperty(kIOHIDVendorIDKey, of: device),
        productID: integerProperty(kIOHIDProductIDKey, of: device),
        manufacturer: stringProperty(kIOHIDManufacturerKey, of: device),
        product: stringProperty(kIOHIDProductKey, of: device),
        transport: stringProperty(kIOHIDTransportKey, of: device),
        primaryUsagePage: integerProperty(kIOHIDPrimaryUsagePageKey, of: device),
        primaryUsage: integerProperty(kIOHIDPrimaryUsageKey, of: device),
        maxInputReportSize: integerProperty(kIOHIDMaxInputReportSizeKey, of: device),
        maxOutputReportSize: integerProperty(kIOHIDMaxOutputReportSizeKey, of: device),
        maxFeatureReportSize: integerProperty(kIOHIDMaxFeatureReportSizeKey, of: device)
    )
}

private func run() throws {
    let arguments = Array(CommandLine.arguments.dropFirst())
    if arguments.contains("--help") || arguments.contains("-h") {
        print("Usage: codex-micro-probe [--filter product-substring]")
        print("       codex-micro-probe --decode-hex-file capture.txt")
        print("Lists visible HID descriptors as JSON. It never opens a device directly or sends reports.")
        print("Decode mode reads one 63/64-byte hexadecimal Report 6 frame per line and emits sanitized snapshots.")
        return
    }
    if let index = arguments.firstIndex(of: "--decode-hex-file"),
       arguments.indices.contains(index + 1) {
        try decodeCapture(at: arguments[index + 1])
        return
    }
    let filter: String?
    if let index = arguments.firstIndex(of: "--filter"), arguments.indices.contains(index + 1) {
        filter = arguments[index + 1]
    } else {
        filter = nil
    }

    let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    IOHIDManagerSetDeviceMatching(manager, nil)
    let status = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    guard status == kIOReturnSuccess else { throw ProbeError.managerOpenFailed(status) }
    defer { IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone)) }

    let devices = (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>) ?? []
    let descriptions = devices.map(describe).filter { device in
        guard let filter else { return true }
        return device.product?.localizedCaseInsensitiveContains(filter) == true
            || device.manufacturer?.localizedCaseInsensitiveContains(filter) == true
    }.sorted { lhs, rhs in
        (lhs.product ?? "", lhs.registryID) < (rhs.product ?? "", rhs.registryID)
    }

    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data = try encoder.encode(descriptions)
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write(Data("\n".utf8))
}

do {
    try run()
} catch {
    FileHandle.standardError.write(Data("codex-micro-probe: \(error.localizedDescription)\n".utf8))
    exit(EXIT_FAILURE)
}
