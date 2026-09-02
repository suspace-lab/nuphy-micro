import Foundation

public actor VIAClient {
    public let definition: VIADeviceDefinition
    private let transport: any VIAReportTransport
    private let timeout: Duration

    public init(
        transport: any VIAReportTransport,
        definition: VIADeviceDefinition = .air60V2,
        timeout: Duration = .milliseconds(800)
    ) {
        self.transport = transport
        self.definition = definition
        self.timeout = timeout
    }

    public func capabilities() async throws -> VIACapabilities {
        let versionResponse = try await command([VIACommand.getProtocolVersion])
        let version = UInt16(versionResponse[1]) << 8 | UInt16(versionResponse[2])
        guard version >= 8 else { throw VIAError.unsupportedProtocol(version) }

        let layers = Int(try await command([VIACommand.getLayerCount])[1])
        let macroCount = Int(try await command([VIACommand.macroGetCount])[1])
        let sizeResponse = try await command([VIACommand.macroGetBufferSize])
        let macroSize = Int(sizeResponse[1]) << 8 | Int(sizeResponse[2])
        return VIACapabilities(
            protocolVersion: version,
            layerCount: layers,
            macroCount: macroCount,
            macroBufferSize: macroSize
        )
    }

    public func readKeymap(layerCount: Int? = nil) async throws -> VIAKeymap {
        let layers: Int
        if let layerCount {
            layers = layerCount
        } else {
            layers = Int(try await command([VIACommand.getLayerCount])[1])
        }
        let keycodeCount = layers * definition.matrixRows * definition.matrixColumns
        let bytes = try await readBuffer(command: VIACommand.getKeymapBuffer, byteCount: keycodeCount * 2)
        var keycodes: [UInt16] = []
        keycodes.reserveCapacity(keycodeCount)
        for offset in stride(from: 0, to: bytes.count, by: 2) {
            keycodes.append(UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1]))
        }
        return try VIAKeymap(definition: definition, layerCount: layers, keycodes: keycodes)
    }

    public func readKeycode(layer: Int, row: Int, column: Int) async throws -> UInt16 {
        let response = try await command([
            VIACommand.getKeycode, UInt8(layer), UInt8(row), UInt8(column),
        ])
        return UInt16(response[4]) << 8 | UInt16(response[5])
    }

    public func setKeycode(layer: Int, row: Int, column: Int, keycode: UInt16) async throws {
        _ = try await command([
            VIACommand.setKeycode, UInt8(layer), UInt8(row), UInt8(column),
            UInt8(keycode >> 8), UInt8(keycode & 0xFF),
        ])
    }

    public func writeKeymap(_ keymap: VIAKeymap) async throws {
        guard keymap.definition == definition else {
            throw VIAError.invalidKeymapSize(expected: 0, actual: keymap.keycodes.count)
        }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(keymap.keycodes.count * 2)
        for keycode in keymap.keycodes {
            bytes.append(UInt8(keycode >> 8))
            bytes.append(UInt8(keycode & 0xFF))
        }
        try await writeBuffer(command: VIACommand.setKeymapBuffer, bytes: bytes)
    }

    public func readMacroBuffer() async throws -> [UInt8] {
        let response = try await command([VIACommand.macroGetBufferSize])
        let size = Int(response[1]) << 8 | Int(response[2])
        return try await readBuffer(command: VIACommand.macroGetBuffer, byteCount: size)
    }

    public func writeMacroBuffer(_ data: [UInt8]) async throws {
        let response = try await command([VIACommand.macroGetBufferSize])
        let size = Int(response[1]) << 8 | Int(response[2])
        guard data.count <= size else {
            throw VIAError.macroBufferTooLarge(maximum: size, actual: data.count)
        }
        guard size > 0 else { return }

        var buffer = data + Array(repeating: 0, count: size - data.count)
        buffer[size - 1] = 0
        try await writeBuffer(
            command: VIACommand.macroSetBuffer,
            bytes: [0xFF],
            startingAt: size - 1
        )
        do {
            try await writeBuffer(command: VIACommand.macroSetBuffer, bytes: buffer)
        } catch {
            // VIA uses the last byte as a write-in-progress marker. Make a
            // best-effort clear so a failed transfer does not leave every
            // macro disabled until the next successful full write.
            try? await writeBuffer(
                command: VIACommand.macroSetBuffer,
                bytes: [0],
                startingAt: size - 1
            )
            throw error
        }
    }

    public func resetMacros() async throws {
        _ = try await command([VIACommand.macroReset])
    }

    public func readRGB() async throws -> VIARGBState {
        let brightness = try await customGet(value: 1)
        let effect = try await customGet(value: 2)
        let speed = try await customGet(value: 3)
        let color = try await customGet(value: 4)
        guard !brightness.isEmpty, !effect.isEmpty, !speed.isEmpty, color.count >= 2 else {
            throw VIAError.malformedResponse(command: VIACommand.customGet)
        }
        return VIARGBState(
            brightness: brightness[0], effect: effect[0], speed: speed[0],
            hue: color[0], saturation: color[1]
        )
    }

    public func writeRGB(_ state: VIARGBState, save: Bool = true) async throws {
        try await customSet(value: 1, data: [state.brightness])
        try await customSet(value: 2, data: [state.effect])
        try await customSet(value: 3, data: [state.speed])
        try await customSet(value: 4, data: [state.hue, state.saturation])
        if save { _ = try await command([VIACommand.customSave, VIAFrame.rgbMatrixChannel]) }
    }

    private func customGet(value: UInt8) async throws -> [UInt8] {
        let response = try await command([
            VIACommand.customGet, VIAFrame.rgbMatrixChannel, value,
        ])
        return Array(response[3...])
    }

    private func customSet(value: UInt8, data: [UInt8]) async throws {
        _ = try await command([
            VIACommand.customSet, VIAFrame.rgbMatrixChannel, value,
        ] + data)
    }

    private func readBuffer(command: UInt8, byteCount: Int) async throws -> [UInt8] {
        var result: [UInt8] = []
        result.reserveCapacity(byteCount)
        var offset = 0
        while offset < byteCount {
            let count = min(VIAFrame.maximumBufferPayload, byteCount - offset)
            let response = try await self.command(
                VIAFrame.bufferRequest(command, offset: offset, count: count)
            )
            result.append(contentsOf: response[4..<(4 + count)])
            offset += count
        }
        return result
    }

    private func writeBuffer(
        command: UInt8,
        bytes: [UInt8],
        startingAt initialOffset: Int = 0
    ) async throws {
        var dataOffset = 0
        while dataOffset < bytes.count {
            let count = min(VIAFrame.maximumBufferPayload, bytes.count - dataOffset)
            let chunk = Array(bytes[dataOffset..<(dataOffset + count)])
            _ = try await self.command(
                VIAFrame.bufferCommand(command, offset: initialOffset + dataOffset, bytes: chunk)
            )
            dataOffset += count
        }
    }

    private func command(_ bytes: [UInt8]) async throws -> [UInt8] {
        let request = VIAFrame.make(bytes)
        let response = try await transport.request(request, timeout: timeout)
        guard VIAFrame.responseMatches(response, request: request) else {
            throw VIAError.malformedResponse(command: request[0])
        }
        if response[0] == VIACommand.unhandled {
            throw VIAError.unsupportedCommand(request[0])
        }
        return response
    }
}
