import Foundation

// Who in the household may hear what: each member has a default per kind (everything, or
// nothing) and item exceptions on top. Only a household admin reads or changes it, and only
// `/api/v1` has it — the server keeps per-member grants off `/api/v2` by design.

/// A member's rules, as `GET /api/v1/family/members/{id}/access` gives them.
public struct MemberAccess: Decodable, Sendable, Equatable {
    public struct Policy: Decodable, Sendable, Equatable {
        public let mediaKind: String
        /// `allow_all` or `deny_all`.
        public let policy: String

        public init(mediaKind: String, policy: String) {
            self.mediaKind = mediaKind
            self.policy = policy
        }
    }

    public struct Grant: Decodable, Sendable, Equatable {
        public let mediaKind: String
        public let itemId: String
        /// `allow` or `deny`.
        public let effect: String

        public init(mediaKind: String, itemId: String, effect: String) {
            self.mediaKind = mediaKind
            self.itemId = itemId
            self.effect = effect
        }
    }

    public let userId: String
    public let policies: [Policy]
    public let grants: [Grant]

    public init(userId: String, policies: [Policy], grants: [Grant]) {
        self.userId = userId
        self.policies = policies
        self.grants = grants
    }
}

/// What a grant covers: `music` grants are per track, `audiobook` per book, `podcast` per show.
public enum AccessKind: String, Sendable {
    case music, audiobook, podcast
}

/// How a member stands towards a group of items.
public enum GroupState: Sendable, Equatable {
    case all, some, none
}

extension MemberAccess {
    /// Whether the member's default for `kind` lets them hear everything; with no row, it does.
    func allowsByDefault(_ kind: AccessKind) -> Bool {
        (policies.first { $0.mediaKind == kind.rawValue }?.policy ?? "allow_all") == "allow_all"
    }

    /// What the rules say about each of `ids`: the item's own exception, else the default.
    public func groupState(_ kind: AccessKind, _ ids: [String]) -> GroupState {
        let byDefault = allowsByDefault(kind)
        var exceptions: [String: String] = [:]
        for grant in grants where grant.mediaKind == kind.rawValue { exceptions[grant.itemId] = grant.effect }
        let allowed = ids.filter { (exceptions[$0] ?? (byDefault ? "allow" : "deny")) == "allow" }.count
        if allowed == ids.count { return .all }
        return allowed == 0 ? .none : .some
    }

    /// The whole allow and deny lists to send once `ids` are all allowed or all denied. The
    /// member's other exceptions stay. Only exceptions to the default are kept: writing the
    /// default itself would freeze today's default into every item, and a later change of the
    /// default would then do nothing for them.
    public func withGroup(_ kind: AccessKind, _ ids: [String], allow: Bool) -> (allow: [String], deny: [String]) {
        let byDefault = allowsByDefault(kind)
        var order: [String] = []
        var effects: [String: String] = [:]
        for grant in grants where grant.mediaKind == kind.rawValue {
            if effects[grant.itemId] == nil { order.append(grant.itemId) }
            effects[grant.itemId] = grant.effect
        }
        for id in ids {
            if allow == byDefault {
                effects[id] = nil
            } else {
                if effects[id] == nil { order.append(id) }
                effects[id] = allow ? "allow" : "deny"
            }
        }
        var out: (allow: [String], deny: [String]) = ([], [])
        for id in order {
            switch effects[id] {
            case "allow": out.allow.append(id)
            case "deny": out.deny.append(id)
            default: break
            }
        }
        return out
    }
}

extension OwnAudioClient {
    /// A member's default and exceptions. Household admins only. `/api/v1` only, by design.
    public func memberAccess(userId: String) async throws -> MemberAccess {
        try await getV1("family/members/\(userId)/access")
    }

    /// Replaces all of the member's exceptions for `kind` — not an addition: an item left out
    /// stops being one. Read `memberAccess` just before, and send what `withGroup` makes of it.
    /// Household admins only. `/api/v1` only, by design.
    public func replaceGrants(userId: String, kind: AccessKind, allow: [String], deny: [String]) async throws {
        struct Body: Encodable { let mediaKind: String; let allow: [String]; let deny: [String] }
        _ = try await raw("PUT", "family/members/\(userId)/grants", query: [:], body: Body(mediaKind: kind.rawValue, allow: allow, deny: deny), idempotencyKey: nil, api: "api/v1")
    }
}
