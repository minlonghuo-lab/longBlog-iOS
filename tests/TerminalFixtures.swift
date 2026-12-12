import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private final class FixtureProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url,
              let authorization = request.value(forHTTPHeaderField: "Authorization"),
              ["Bearer fixture", "Bearer refreshed"].contains(authorization) else {
            fatalError("request headers changed")
        }
        if url.path == "/offline" {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let status = Int(url.lastPathComponent)!
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let body = #"{"success":true,"error":"fixture","id":"\#(UUID().uuidString)"}"#
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@main
enum TerminalFixtures {
    // Submit one batch in a single actor turn so the test never depends on
    // whether a particular machine can race a URLProtocol response.
    static func batch(on queue: isolated TerminalRequests, client: URLSession,
                      other: URLSession) -> AsyncStream<(Int, String)> {
        let events = AsyncStream<(Int, String)>.makeStream()
        func submit(_ index: Int, url: String = "https://unit.invalid/200", method: String = "GET",
                    ticket: String = "fixture", revision: UInt = 1, session: URLSession? = nil) {
            var request = URLRequest(url: URL(string: url)!)
            request.setValue("Bearer " + ticket, forHTTPHeaderField: "Authorization")
            request.httpMethod = method
            queue.enqueue(request, session: session ?? client, revision: revision) { json, error in
                precondition(error == nil)
                events.continuation.yield((index, json?["id"] as! String))
            }
        }
        submit(0)
        submit(1)
        submit(2, revision: 2)
        submit(3, ticket: "refreshed")
        submit(4, session: other)
        submit(5, url: "https://unit.invalid/200?cursor=10")
        submit(6, method: "POST")
        submit(7, method: "POST")
        submit(8)
        submit(9)
        return events.stream
    }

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
                LBTerminalTransport.send(request, session: client, revision: 1) { json, error in
                    if error == nil { precondition(json?["success"] as? Bool == true) }
                    if error?.code == 503 { precondition(error?.localizedDescription == "fixture") }
                    continuation.resume(returning: error?.code ?? 0)
                }
            }
            precondition(code == expected)
        }
        let other = URLSession(configuration: config)
        defer { other.invalidateAndCancel() }
        let queue = TerminalRequests()
        var prior = Set<String>()
        for _ in 0..<2 {
            var responses = [Int: String]()
            for await (index, id) in await batch(on: queue, client: client, other: other) {
                precondition(responses[index] == nil)
                responses[index] = id
                if responses.count == 10 { break }
            }
            let unique = Set(responses.values)
            precondition(responses[0] == responses[1] && responses[8] == responses[9])
            precondition(unique.count == 8 && prior.isDisjoint(with: unique))
            prior = unique
        }
        print("Terminal model, cache, async transport and request isolation fixtures passed")
    }
}
