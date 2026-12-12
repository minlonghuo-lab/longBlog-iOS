import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private final class FixtureProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url,
              request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture" else {
            fatalError("request headers changed")
        }
        if url.path == "/offline" {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let status = Int(url.lastPathComponent)!
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"success":true,"error":"fixture"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@main
enum TerminalFixtures {
    static func main() async throws {
        let id = String(repeating: "a1", count: 16)
        let message: [String: Any] = ["id": id, "sequence": 2, "createdAt": 11, "sender": "user", "text": "你好"]
        let session: [String: Any] = ["sessionId": id, "sequence": 2, "createdAt": 10, "expiresAt": 20,
                                      "lastUserSequence": 2, "last": message]
        let bytes = try PropertyListSerialization.data(fromPropertyList: session, format: .binary, options: 0)
        let cached = try PropertyListSerialization.propertyList(from: bytes, format: nil)
        let row = LBSession.fromJSON(cached)
        precondition(row?.shortId == "a1a1a1a1" && row?.last?.fromVisitor == true)
        let valid = LBMessage.fromJSON(message)
        valid?.pending = true
        precondition(valid?.pending == true && valid?.failed == false)
        for bad in [true, 0, -1, 2.1, 201, "2", NSNull()] as [Any] {
            var input = message
            input["sequence"] = bad
            precondition(LBMessage.fromJSON(input) == nil)
        }
        for bad in [id.uppercased(), id + "\n", "abc"] {
            var input = message
            input["id"] = bad
            precondition(LBMessage.fromJSON(input) == nil)
        }
        for n in [0, 250, 251] {
            var input = message
            input["text"] = String(repeating: "🌙", count: n)
            precondition((LBMessage.fromJSON(input) != nil) == (n == 250))
        }
        for invalid in [["sequence": 1], ["lastUserSequence": 3], ["expiresAt": 10],
                        ["expiresAt": 259_200_011], ["archived": true], ["last": NSNull()]] as [[String: Any]] {
            precondition(LBSession.fromJSON(session.merging(invalid) { _, new in new }) == nil)
        }
        var archive = session
        archive["archived"] = true
        archive["archiveExpiresAt"] = NSNull()
        precondition(LBSession.fromJSON(archive)?.archiveExpiresAt == 0)
        archive["archiveExpiresAt"] = 20
        precondition(LBSession.fromJSON(archive) == nil)
        archive["archiveExpiresAt"] = 21
        precondition(LBSession.fromJSON(archive)?.archivedAt == 20)

        for (body, status, code) in [(Data("[]".utf8), 200, 200), (Data(), 401, 401),
                                     (Data(count: 2_097_153), 200, 413)] {
            do {
                _ = try LBTerminalTransport.decode(body, status: status)
                fatalError("Invalid response accepted")
            } catch {
                precondition((error as NSError).domain == "LBAPI" && (error as NSError).code == code)
            }
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureProtocol.self]
        let client = URLSession(configuration: config)
        defer { client.invalidateAndCancel() }
        for (path, expected) in [("200", 0), ("401", 401), ("503", 503), ("offline", -1)] {
            var request = URLRequest(url: URL(string: "https://unit.invalid/" + path)!)
            request.setValue("Bearer fixture", forHTTPHeaderField: "Authorization")
            let code: Int = await withCheckedContinuation { continuation in
                LBTerminalTransport.send(request, session: client) { json, error in
                    if error == nil { precondition(json?["success"] as? Bool == true) }
                    if error?.code == 503 { precondition(error?.localizedDescription == "fixture") }
                    continuation.resume(returning: error?.code ?? 0)
                }
            }
            precondition(code == expected)
        }
        print("Terminal model, cache and async transport fixtures passed")
    }
}
