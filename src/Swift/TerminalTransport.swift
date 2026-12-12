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
    @objc(sendRequest:session:completion:)
    #endif
    public static func send(_ request: URLRequest, session: URLSession,
                            completion: @escaping @Sendable (NSDictionary?, NSError?) -> Void) {
        Task {
            let result: (Data, URLResponse)
            do {
                result = try await session.data(for: request)
            } catch {
                completion(nil, failure(-1, "网络不可用，稍后自动重试"))
                return
            }
            let status = (result.1 as? HTTPURLResponse)?.statusCode ?? 0
            do {
                completion(try decode(result.0, status: status), nil)
            } catch {
                completion(nil, error as NSError)
            }
        }
    }
}
