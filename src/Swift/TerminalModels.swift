import Foundation
import CoreFoundation

// The API and the plist cache share one wire format. Validate before bridging
// to mutable UI models. In particular, JSON booleans are also NSNumbers.
private let maxTimestamp: Int64 = 9_007_199_254_740_991

private func integer(_ value: Any?, _ range: ClosedRange<Int64>) -> Int64? {
    guard let number = value as? NSNumber,
          CFGetTypeID(number) != CFBooleanGetTypeID(),
          number.doubleValue.isFinite,
          number.doubleValue == Double(number.int64Value),
          range.contains(number.int64Value) else { return nil }
    return number.int64Value
}

private func identifier(_ value: Any?) -> String? {
    guard let text = value as? String, text.utf8.count == 32,
          text.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
    else { return nil }
    return text
}

#if canImport(ObjectiveC)
@objc(LBMessage) @objcMembers
#endif
public final class LBMessage: NSObject {
    public var mid = ""
    public var sender = ""
    public var text = ""
    public var createdAt: Int64 = 0
    public var sequence = 0
    public var pending = false
    public var failed = false
    public var fromVisitor: Bool { sender == "user" }

    public override init() { super.init() }

    #if canImport(ObjectiveC)
    @objc(fromJSON:)
    #endif
    public static func fromJSON(_ value: Any?) -> LBMessage? {
        guard let row = value as? NSDictionary,
              let mid = identifier(row["id"]),
              let sender = row["sender"] as? String, sender == "user" || sender == "author",
              let text = row["text"] as? String, (1...500).contains(text.utf16.count),
              let created = integer(row["createdAt"], 1...maxTimestamp),
              let sequence = integer(row["sequence"], 1...200) else { return nil }
        let message = LBMessage()
        message.mid = mid
        message.sender = sender
        message.text = text
        message.createdAt = created
        message.sequence = Int(sequence)
        return message
    }
}

#if canImport(ObjectiveC)
@objc(LBSession) @objcMembers
#endif
public final class LBSession: NSObject {
    public var sessionId = ""
    public var createdAt: Int64 = 0
    public var expiresAt: Int64 = 0
    public var archived = false
    public var archivedAt: Int64 = 0
    public var archiveExpiresAt: Int64 = 0
    public var sequence = 0
    public var lastUserSequence = 0
    public var last: LBMessage?
    public var shortId: String { String(sessionId.prefix(8)) }

    #if canImport(ObjectiveC)
    @objc(fromJSON:)
    #endif
    public static func fromJSON(_ value: Any?) -> LBSession? {
        guard let row = value as? NSDictionary,
              let sid = identifier(row["sessionId"]),
              let created = integer(row["createdAt"], 1...maxTimestamp),
              let expires = integer(row["expiresAt"], 1...maxTimestamp),
              expires > created, expires - created <= 72 * 3_600_000,
              let sequence = integer(row["sequence"], 1...200),
              let visitor = integer(row["lastUserSequence"], 0...sequence),
              let last = LBMessage.fromJSON(row["last"]), last.sequence == sequence else { return nil }
        let session = LBSession()
        session.sessionId = sid
        session.createdAt = created
        session.expiresAt = expires
        session.sequence = Int(sequence)
        session.lastUserSequence = Int(visitor)
        session.last = last
        session.archived = (row["archived"] as? NSNumber)?.boolValue ?? false
        if session.archived {
            // Explicit null means permanent. A missing deadline is invalid.
            if !(row["archiveExpiresAt"] is NSNull) {
                guard let deadline = integer(row["archiveExpiresAt"], 1...maxTimestamp),
                      deadline > expires else { return nil }
                session.archiveExpiresAt = deadline
            }
            session.archivedAt = integer(row["archivedAt"], 1...maxTimestamp) ?? expires
        }
        return session
    }
}
