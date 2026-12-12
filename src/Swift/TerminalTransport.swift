import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Keep the credential-bearing session supplied by LBAPI (no redirects).
// The caller owns ticket refresh, revision checks and main-queue delivery.
#if canImport(ObjectiveC)
@objc(LBTerminalTransport)
#endif
public final class LBTerminalTransport: NSObject {
    private static func failure(_ code: Int, _ text: String) -> NSError {
        NSError(domain: "LBAPI", code: code, userInfo: [NSLocalizedDescriptionKey: text])
    }

    static func decode(_ data: Data, status: Int) throws -> NSDictionary {
        guard status != 401 else { throw failure(401, "终端票据已失效，请重新操作") }
        guard data.count <= 2 * 1024 * 1024 else { throw failure(413, "服务器返回数据过大") }
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? NSDictionary else {
            throw failure(status, "服务器返回异常（\(status)）")
        }
        guard (200..<300).contains(status) else {
            throw failure(status, json["error"] as? String ?? "请求失败")
        }
        return json
    }

    #if canImport(ObjectiveC)
    @objc(sendRequest:session:revision:completion:)
    #endif
    public static func send(_ request: URLRequest, session: URLSession, revision: UInt,
                            completion: @escaping @Sendable (NSDictionary?, NSError?) -> Void) {
        Task {
            await TerminalRequests.shared.enqueue(request, session: session, revision: revision,
                                                   completion: completion)
        }
    }

    // Run JSON decoding and model construction outside the request actor.
    // Subscribers receive immutable JSON and each builds its own UI models.
    fileprivate static func deliver(_ response: (Data, URLResponse)?,
                                    to subscribers: [TerminalRequests.Completion]) async {
        guard let (data, response) = response else {
            let error = failure(-1, "网络不可用，稍后自动重试")
            for notify in subscribers { notify(nil, error) }
            return
        }
        do {
            let json = try decode(data, status: (response as? HTTPURLResponse)?.statusCode ?? 0)
            for notify in subscribers { notify(json, nil) }
        } catch {
            for notify in subscribers { notify(nil, error as NSError) }
        }
    }
}

// Only simultaneous reads share work. A ticket change, a new account or either
// edge of a write prevents subsequent reads from joining an old request.
actor TerminalRequests {
    typealias Completion = @Sendable (NSDictionary?, NSError?) -> Void
    static let shared = TerminalRequests()

    private struct ReadKey: Hashable {
        let session: ObjectIdentifier
        let revision: UInt
        let epoch: UInt
        let url: URL
        let headers: [String: String]
    }

    private var epoch: UInt = 0
    private var pending: [ReadKey: [Completion]] = [:]

    func enqueue(_ request: URLRequest, session: URLSession, revision: UInt,
                 completion: @escaping Completion) {
        let key: ReadKey?
        if request.httpMethod == "GET", request.httpBody == nil, request.httpBodyStream == nil,
           let url = request.url {
            let read = ReadKey(session: ObjectIdentifier(session), revision: revision, epoch: epoch,
                               url: url, headers: request.allHTTPHeaderFields ?? [:])
            if pending[read] != nil {
                pending[read]?.append(completion)
                return
            }
            pending[read] = [completion]
            key = read
        } else {
            epoch &+= 1
            key = nil
        }

        Task {
            let response = try? await session.data(for: request)
            let subscribers: [Completion]
            if let key {
                subscribers = pending.removeValue(forKey: key) ?? [completion]
            } else {
                epoch &+= 1
                subscribers = [completion]
            }
            await LBTerminalTransport.deliver(response, to: subscribers)
        }
    }
}
