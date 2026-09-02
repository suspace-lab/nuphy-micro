import Foundation
import Testing
@testable import AgentLightApp

private final class CcamURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            guard let handler = Self.handler else { throw URLError(.cannotConnectToHost) }
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

@Suite("External CCAM source", .serialized)
struct CcamMonitorSourceTests {
    private func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CcamURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    @Test("running external CCAM is consumed through its loopback API")
    func externalSourceAvailable() async throws {
        CcamURLProtocol.handler = { request in
            #expect(request.url?.host == "127.0.0.1")
            #expect(request.url?.path == "/api/sessions")
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil
            )!
            let body = #"{"sessions":[{"provider":"codex","id":"session-1","status":"active","updated_at":"2026-09-01T00:00:00.000Z","metadata":{}}]}"#
            return (response, Data(body.utf8))
        }
        defer { CcamURLProtocol.handler = nil }

        let source = CcamMonitorSource(
            configuration: .init(
                baseURL: URL(string: "http://127.0.0.1:4820")!,
                token: nil,
                pollInterval: .seconds(60),
                terminalRetention: .greatestFiniteMagnitude
            ),
            session: makeSession()
        )
        var snapshots = source.snapshots.makeAsyncIterator()

        await source.refreshOnce()

        let status = await source.status
        #expect(status == .available)
        let snapshot = await snapshots.next()
        #expect(snapshot?.map(\.sessionID) == ["session-1"])
    }

    @Test("missing external CCAM stays unavailable without throwing")
    func externalSourceUnavailable() async {
        CcamURLProtocol.handler = { _ in throw URLError(.cannotConnectToHost) }
        defer { CcamURLProtocol.handler = nil }

        let source = CcamMonitorSource(
            configuration: .init(
                baseURL: URL(string: "http://127.0.0.1:4820")!,
                token: nil,
                pollInterval: .seconds(60),
                terminalRetention: 30
            ),
            session: makeSession()
        )

        await source.refreshOnce()

        let status = await source.status
        #expect(status == .unavailable)
    }

    @Test("external CCAM can recover after becoming available again")
    func externalSourceRecovers() async throws {
        CcamURLProtocol.handler = { _ in throw URLError(.cannotConnectToHost) }
        defer { CcamURLProtocol.handler = nil }
        let source = CcamMonitorSource(
            configuration: .init(
                baseURL: URL(string: "http://127.0.0.1:4820")!,
                token: nil,
                pollInterval: .seconds(60),
                terminalRetention: 30
            ),
            session: makeSession()
        )
        var snapshots = source.snapshots.makeAsyncIterator()
        await source.refreshOnce()
        #expect(await source.status == .unavailable)

        CcamURLProtocol.handler = { request in
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil
            )!
            let body = #"{"sessions":[{"provider":"claude","id":"recovered","status":"active","updated_at":"2026-09-01T00:00:00.000Z","metadata":{}}]}"#
            return (response, Data(body.utf8))
        }
        await source.refreshOnce()

        #expect(await source.status == .available)
        #expect(await snapshots.next()?.map(\.sessionID) == ["recovered"])
    }
}
