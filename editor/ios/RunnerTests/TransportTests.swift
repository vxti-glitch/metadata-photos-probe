// Swift 5 · TransportTests.swift · iOS 17 simulator · ephemeral non-network response streams
import Foundation
import XCTest
@testable import Runner

// Only this private scheme can be requested. A missing fixture handler cannot
// fall through to an internet request. The production URL is response data only.
private final class StreamFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.scheme == "fixture" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let host = request.url?.host else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let origin = ZlarpLicenseConfiguration.endpoint
        let reported = host == "changed" ? URL(string: "https://example.invalid/")! : origin
        let limit = LicenseNetwork.responseLimit
        let headers = host == "declared" ? ["Content-Length": String(limit + 1)] : [:]
        let status = host == "deferred" ? 429 : 200
        let response = HTTPURLResponse(url: reported, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if host == "interrupted" {
            client?.urlProtocol(self, didLoad: Data([15]))
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
        } else {
            if ["exact", "overflow", "deferred"].contains(host) {
                for _ in 0..<4 { client?.urlProtocol(self, didLoad: Data(repeating: 23, count: limit / 4)) }
                if host != "exact" { client?.urlProtocol(self, didLoad: Data([42])) }
            }
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}

final class TransportTests: XCTestCase {
    private func fixtureSession() -> URLSession {
        let config = LicenseNetwork.configuration()
        config.protocolClasses = [StreamFixture.self]
        return URLSession(configuration: config, delegate: ZlarpNoRedirectDelegate(), delegateQueue: nil)
    }

    func testProductionReaderEnforcesBothAnnouncedAndStreamedBounds() async throws {
        let session = fixtureSession()
        defer { session.invalidateAndCancel() }
        let (bytes, header) = try await session.bytes(from: URL(string: "fixture://exact/")!)
        let (body, http) = try await LicenseNetwork.read(bytes, response: header)
        XCTAssertEqual(http.statusCode, 200)
        XCTAssertEqual(body, Data(repeating: 23, count: LicenseNetwork.responseLimit))
        for host in ["changed", "declared", "overflow", "interrupted"] {
            do {
                let (stream, head) = try await session.bytes(from: URL(string: "fixture://\(host)/")!)
                _ = try await LicenseNetwork.read(stream, response: head)
                XCTFail("Accepted \(host)")
            } catch LicenseFailure.invalidResponse {
                XCTAssertNotEqual(host, "interrupted")
            } catch let error as URLError where error.code == .networkConnectionLost {
                XCTAssertEqual(host, "interrupted")
            }
        }
    }

    func testPublicServiceReaderDistinguishesBadDataFromReachability() async throws {
        let session = fixtureSession()
        defer { session.invalidateAndCancel() }
        for (host, result) in [("exact", 200), ("deferred", 429), ("changed", -1), ("declared", -1), ("overflow", -1), ("interrupted", -2)] {
            do {
                let (bytes, header) = try await session.bytes(from: URL(string: "fixture://\(host)/")!)
                let (code, body) = try await SupportNetwork.read(bytes, response: header, expected: ZlarpLicenseConfiguration.endpoint)
                XCTAssertEqual(code, result)
                XCTAssertEqual(body.count, result == 200 ? LicenseNetwork.responseLimit : 0)
            } catch let error as URLError {
                XCTAssertLessThan(result, 0)
                XCTAssertEqual(SupportNetwork.unavailable(error), result == -2 ? "offline" : "unexpected")
            }
        }
        XCTAssertEqual(SupportNetwork.unavailable(URLError(.timedOut)), "timeout")
        XCTAssertEqual(SupportNetwork.unavailable(URLError(.unsupportedURL)), "unavailable")
        XCTAssertEqual(SupportNetwork.unavailable(LicenseFailure.invalidResponse), "unavailable")
    }

    func testRedirectHandlerDeclinesEvenAnHTTPSDestination() {
        let session = fixtureSession()
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: URL(string: "fixture://unstarted/")!)
        defer { task.cancel() }
        let redirect = HTTPURLResponse(url: ZlarpLicenseConfiguration.endpoint, statusCode: 307, httpVersion: nil, headerFields: nil)!
        var count = 0
        ZlarpNoRedirectDelegate().urlSession(session, task: task, willPerformHTTPRedirection: redirect,
            newRequest: URLRequest(url: URL(string: "https://example.invalid/")!)) { follow in
                count += 1
                XCTAssertNil(follow)
            }
        XCTAssertEqual(count, 1)
        XCTAssertEqual(task.state, .suspended)
    }
}
