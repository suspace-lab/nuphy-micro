import Foundation
import AgentLightHID

/// Immutable evidence pair; no task titles, IDs, ordinary input or prompt text.
struct PhysicalDiagnosticCapture: Encodable {
    let schema = 1
    let requestedAt: Date
    let receivedAt: Date
    let transport: String
    let firmwareBootID: UInt16?
    let firmwareBuildID: UInt32?
    let expectedPacket: [UInt8]?
    let wireFrame: [UInt8]
    let actualPacket: [UInt8]
    let revision: UInt16
    let active: Bool
    let key: Int
    let enhancementRGB: [UInt8]?
    let factoryRGBObserved = false
}
