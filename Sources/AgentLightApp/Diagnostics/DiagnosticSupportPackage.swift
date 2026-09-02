import AgentLightCore
import AgentLightHID
import Foundation

struct DiagnosticPackageManifest: Codable, Equatable, Sendable {
    static let currentSchema = 2

    let schema: Int
    let createdAt: Date
    let appSessionId: String
    let captureId: UInt32?
    let appBuild: String
    let operatingSystem: String
    let firmwareBuildId: UInt32?
    let firmwareBootId: UInt16?
    let keyboardProductName: String?
    let connection: String
    let wireCapability: AgentDiagnosticWireCapability?
    let diagnosticSchema: UInt8?
    let faultInjection: DiagnosticFaultInjection
    let privacyOmissions: [String]

    init(
        createdAt: Date,
        appSessionId: String,
        captureId: UInt32?,
        appBuild: String,
        operatingSystem: String = ProcessInfo.processInfo.operatingSystemVersionString,
        firmwareBuildId: UInt32?,
        firmwareBootId: UInt16?,
        keyboardProductName: String?,
        connection: String,
        wireCapability: AgentDiagnosticWireCapability?,
        diagnosticSchema: UInt8?,
        faultInjection: DiagnosticFaultInjection = .none
    ) {
        schema = Self.currentSchema
        self.createdAt = createdAt
        self.appSessionId = appSessionId
        self.captureId = captureId
        self.appBuild = appBuild
        self.operatingSystem = operatingSystem
        self.firmwareBuildId = firmwareBuildId
        self.firmwareBootId = firmwareBootId
        self.keyboardProductName = keyboardProductName
        self.connection = connection
        self.wireCapability = wireCapability
        self.diagnosticSchema = diagnosticSchema
        self.faultInjection = faultInjection
        privacyOmissions = [
            "taskIds", "taskTitles", "prompts", "responseBodies",
            "usernames", "fullPaths", "ordinaryKeyboardReports",
        ]
    }
}

private struct DiagnosticEvidenceFile<Value: Codable>: Codable {
    let available: Bool
    let value: Value?
    let reason: String?

    init(_ value: Value?, missingReason: String) {
        available = value != nil
        self.value = value
        reason = value == nil ? missingReason : nil
    }
}

private struct DiagnosticFaultInjectionRecord: Codable {
    let fault: DiagnosticFaultInjection
    let slot: Int?
    let pipeline: DiagnosticInjectedPipelineEvidence?
}

struct DiagnosticSupportPackage {
    let manifest: DiagnosticPackageManifest
    let trace: DiagnosticTrace
    let sourceState: DiagnosticEvent?
    let expectedState: AgentDiagnosticState?
    let firmwareState: AgentDiagnosticStateProof?
    let renderProof: AgentDiagnosticRenderProof?
    let countersBefore: AgentDiagnosticCounters?
    let countersAfter: AgentDiagnosticCounters?
    let faultInjectionSlot: Int?
    let injectedPipelineEvidence: DiagnosticInjectedPipelineEvidence?
    let verdict: DiagnosticVerdict?
    let systemLog: String

    var suggestedDirectoryName: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let capture = manifest.captureId.map(String.init) ?? "none"
        return "NuphyMicro-Diagnostics-\(formatter.string(from: manifest.createdAt))-\(capture)"
    }

    func write(to packageURL: URL, fileManager: FileManager = .default) throws {
        guard !fileManager.fileExists(atPath: packageURL.path) else {
            throw CocoaError(.fileWriteFileExists)
        }
        try fileManager.createDirectory(
            at: packageURL,
            withIntermediateDirectories: false
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]

        try writeJSON(manifest, named: "manifest.json", to: packageURL, encoder: encoder)
        try writeJSON(
            DiagnosticEvidenceFile(verdict, missingReason: "No complete same-capture verdict"),
            named: "verdict.json", to: packageURL, encoder: encoder
        )
        let supportEvents = trace.supportEvents(captureId: manifest.captureId)
        try trace.jsonLines(events: supportEvents).write(
            to: packageURL.appendingPathComponent("timeline.jsonl"), options: .atomic
        )
        // Never backfill S0 from an unscoped prelude event. A source file that
        // does not carry the manifest capture ID would make a stale snapshot
        // look like same-capture evidence.
        let source = sourceState.flatMap { event in
            event.appSessionId == manifest.appSessionId &&
                event.captureId == manifest.captureId
                ? event : nil
        }
        try writeJSON(
            DiagnosticEvidenceFile(source, missingReason: "No source snapshot was recorded"),
            named: "source-state.json", to: packageURL, encoder: encoder
        )
        try writeJSON(
            DiagnosticEvidenceFile(expectedState, missingReason: "No normalized expected state"),
            named: "expected-state.json", to: packageURL, encoder: encoder
        )
        try writeJSON(
            DiagnosticEvidenceFile(firmwareState, missingReason: "No firmware State Proof"),
            named: "firmware-state.json", to: packageURL, encoder: encoder
        )
        try writeJSON(
            DiagnosticEvidenceFile(renderProof, missingReason: "No matching Render Proof"),
            named: "render-proof.json", to: packageURL, encoder: encoder
        )
        try writeJSON(
            DiagnosticEvidenceFile(countersBefore, missingReason: "Pre-capture counters incomplete"),
            named: "counters-before.json", to: packageURL, encoder: encoder
        )
        try writeJSON(
            DiagnosticEvidenceFile(countersAfter, missingReason: "Post-capture counters incomplete"),
            named: "counters-after.json", to: packageURL, encoder: encoder
        )
        try writeJSON(
            DiagnosticEvidenceFile(
                manifest.faultInjection == .none || faultInjectionSlot == nil
                    ? nil
                    : DiagnosticFaultInjectionRecord(
                        fault: manifest.faultInjection,
                        slot: faultInjectionSlot,
                        pipeline: injectedPipelineEvidence
                    ),
                missingReason: manifest.faultInjection == .none
                    ? "No engineering fault was selected"
                    : "The selected engineering fault was not executed"
            ),
            named: "fault-injection.json", to: packageURL, encoder: encoder
        )
        try Data(systemLog.utf8)
            .write(to: packageURL.appendingPathComponent("system-log.txt"), options: .atomic)
        try Data(Self.readme.utf8)
            .write(to: packageURL.appendingPathComponent("README.txt"), options: .atomic)
    }

    private func writeJSON<T: Encodable>(
        _ value: T,
        named name: String,
        to directory: URL,
        encoder: JSONEncoder
    ) throws {
        var data = try encoder.encode(value)
        data.append(0x0A)
        try data.write(to: directory.appendingPathComponent(name), options: .atomic)
    }

    private static let readme = """
    NuphyMicro diagnostic support package

    timeline.jsonl is the authoritative privacy-filtered event stream. Evidence files
    explicitly say when a proof is unavailable; missing evidence must never be treated
    as a successful comparison.

    This package intentionally excludes task identifiers, task titles, prompts,
    response bodies, usernames, full paths, ordinary keystrokes, and complete HID
    input reports.
    """
}
