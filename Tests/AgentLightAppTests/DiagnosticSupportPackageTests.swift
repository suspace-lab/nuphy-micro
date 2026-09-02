import AgentLightCore
import Foundation
import Testing
@testable import AgentLightApp

@Test("support package has the complete file set and closed privacy schema")
func diagnosticSupportPackageContents() throws {
    var trace = DiagnosticTrace(appSessionId: "SESSION", capacity: 10, retentionMs: 1_000)
    trace.append(DiagnosticEvent(
        appSessionId: "SESSION", wallClock: .init(timeIntervalSince1970: 0),
        monotonicMs: 1, stage: .source, kind: .sourceSnapshot,
        sourceGeneration: 7, sourceStates: [.unassigned, .thinking]
    ), nowMs: 1)
    let expected = try AgentDiagnosticState(
        states: Array(repeating: .off, count: 10), activeKeyCount: 6,
        features: [.slotLights], selectedKey: nil,
        synced: true, wireCapability: .safe5Bit
    )
    let package = DiagnosticSupportPackage(
        manifest: .init(
            createdAt: .init(timeIntervalSince1970: 0),
            appSessionId: trace.appSessionId,
            captureId: 37,
            appBuild: "test",
            firmwareBuildId: 1,
            firmwareBootId: 2,
            keyboardProductName: "NuPhy Air60 V2",
            connection: "bluetooth",
            wireCapability: .safe5Bit,
            diagnosticSchema: 1,
            faultInjection: .appNormalize
        ),
        trace: trace,
        sourceState: nil,
        expectedState: expected,
        firmwareState: nil,
        renderProof: nil,
        countersBefore: nil,
        countersAfter: nil,
        faultInjectionSlot: 4,
        injectedPipelineEvidence: nil,
        verdict: nil,
        systemLog: DiagnosticSystemLog.sanitizeForExport(
            "Diagnostic path=/Users/example/private owner@example.com"
        )
    )
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("NuphyBar-support-test-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    try package.write(to: directory)

    let expectedFiles = Set([
        "manifest.json", "verdict.json", "timeline.jsonl", "source-state.json",
        "expected-state.json", "firmware-state.json", "render-proof.json",
        "counters-before.json", "counters-after.json", "system-log.txt", "README.txt",
        "fault-injection.json",
    ])
    let actualFiles = try Set(FileManager.default.contentsOfDirectory(atPath: directory.path))
    #expect(actualFiles == expectedFiles)

    let combined = try actualFiles.sorted().map { name in
        try String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8)
    }.joined(separator: "\n")
    #expect(!combined.contains("secret task title"))
    #expect(!combined.contains("/Users/example"))
    #expect(!combined.contains("owner@example.com"))
    #expect(combined.contains("ordinaryKeyboardReports"))
    #expect(combined.contains("appNormalize"))
    let faultData = try Data(contentsOf: directory.appendingPathComponent("fault-injection.json"))
    let faultJSON = try #require(JSONSerialization.jsonObject(with: faultData) as? [String: Any])
    #expect(faultJSON["available"] as? Bool == true)
    let faultValue = try #require(faultJSON["value"] as? [String: Any])
    #expect(faultValue["fault"] as? String == "appNormalize")
    #expect(faultValue["slot"] as? Int == 4)

    #expect(throws: CocoaError.self) {
        try package.write(to: directory)
    }
}

@Test("support package never backfills a missing capture source from the prelude")
func diagnosticSupportPackageDoesNotBackfillSource() throws {
    var trace = DiagnosticTrace(appSessionId: "SESSION", capacity: 20, retentionMs: 1_000_000)
    trace.append(DiagnosticEvent(
        appSessionId: "SESSION", wallClock: .init(timeIntervalSince1970: 0),
        monotonicMs: 10, stage: .source, kind: .sourceSnapshot,
        sourceGeneration: 6, sourceStates: [.thinking]
    ), nowMs: 10)
    _ = trace.beginCapture(id: 37, nowMs: 20, startsRawBytes: false)
    trace.append(DiagnosticEvent(
        appSessionId: "SESSION", wallClock: .init(timeIntervalSince1970: 0),
        monotonicMs: 21, stage: .plan, kind: .diagnosticRequest
    ), nowMs: 21)

    let package = DiagnosticSupportPackage(
        manifest: .init(
            createdAt: .init(timeIntervalSince1970: 0), appSessionId: "SESSION",
            captureId: 37, appBuild: "test", firmwareBuildId: 1,
            firmwareBootId: 2, keyboardProductName: "NuPhy Air60 V2",
            connection: "bluetooth", wireCapability: .full8Bit,
            diagnosticSchema: 1
        ),
        trace: trace,
        sourceState: nil,
        expectedState: nil,
        firmwareState: nil,
        renderProof: nil,
        countersBefore: nil,
        countersAfter: nil,
        faultInjectionSlot: nil,
        injectedPipelineEvidence: nil,
        verdict: nil,
        systemLog: ""
    )
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("NuphyBar-support-source-test-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    try package.write(to: directory)

    let data = try Data(contentsOf: directory.appendingPathComponent("source-state.json"))
    let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(json["available"] as? Bool == false)
    #expect(json["reason"] as? String == "No source snapshot was recorded")
}

@Test("support package rejects an explicitly supplied source from another capture")
func diagnosticSupportPackageRejectsMismatchedSource() throws {
    let source = DiagnosticEvent(
        appSessionId: "SESSION", captureId: 36,
        wallClock: .init(timeIntervalSince1970: 0), monotonicMs: 10,
        stage: .source, kind: .sourceSnapshot,
        sourceGeneration: 6, sourceStates: [.thinking]
    )
    let package = DiagnosticSupportPackage(
        manifest: .init(
            createdAt: .init(timeIntervalSince1970: 0), appSessionId: "SESSION",
            captureId: 37, appBuild: "test", firmwareBuildId: 1,
            firmwareBootId: 2, keyboardProductName: "NuPhy Air60 V2",
            connection: "bluetooth", wireCapability: .full8Bit,
            diagnosticSchema: 1
        ),
        trace: DiagnosticTrace(appSessionId: "SESSION"),
        sourceState: source,
        expectedState: nil,
        firmwareState: nil,
        renderProof: nil,
        countersBefore: nil,
        countersAfter: nil,
        faultInjectionSlot: nil,
        injectedPipelineEvidence: nil,
        verdict: nil,
        systemLog: ""
    )
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("NuphyBar-support-source-test-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    try package.write(to: directory)

    let data = try Data(contentsOf: directory.appendingPathComponent("source-state.json"))
    let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(json["available"] as? Bool == false)
}

@Test("support package rejects an explicitly supplied source from another App session")
func diagnosticSupportPackageRejectsMismatchedSourceSession() throws {
    let source = DiagnosticEvent(
        appSessionId: "OTHER", captureId: 37,
        wallClock: .init(timeIntervalSince1970: 0), monotonicMs: 10,
        stage: .source, kind: .sourceSnapshot,
        sourceGeneration: 6, sourceStates: [.thinking]
    )
    let package = DiagnosticSupportPackage(
        manifest: .init(
            createdAt: .init(timeIntervalSince1970: 0), appSessionId: "SESSION",
            captureId: 37, appBuild: "test", firmwareBuildId: 1,
            firmwareBootId: 2, keyboardProductName: "NuPhy Air60 V2",
            connection: "bluetooth", wireCapability: .full8Bit,
            diagnosticSchema: 1
        ),
        trace: DiagnosticTrace(appSessionId: "SESSION"),
        sourceState: source,
        expectedState: nil,
        firmwareState: nil,
        renderProof: nil,
        countersBefore: nil,
        countersAfter: nil,
        faultInjectionSlot: nil,
        injectedPipelineEvidence: nil,
        verdict: nil,
        systemLog: ""
    )
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("NuphyBar-support-source-test-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    try package.write(to: directory)

    let data = try Data(contentsOf: directory.appendingPathComponent("source-state.json"))
    let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(json["available"] as? Bool == false)
}
