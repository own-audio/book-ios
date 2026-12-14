import Foundation
import Testing

@testable import OwnAudioKit

@Suite("Member access")
struct MemberAccessTests {
    private let host = URL(string: "https://books.example.com")!

    private func access(_ policy: String?, _ grants: [(String, String)] = [], other: [(String, String)] = []) -> MemberAccess {
        MemberAccess(
            userId: "u",
            policies: policy.map { [.init(mediaKind: "music", policy: $0)] } ?? [],
            grants: grants.map { .init(mediaKind: "music", itemId: $0.0, effect: $0.1) }
                + other.map { .init(mediaKind: "audiobook", itemId: $0.0, effect: $0.1) }
        )
    }

    @Test("with no exceptions the group follows the default; no policy row means allow_all")
    func followsDefault() {
        #expect(access("allow_all").groupState(.music, ["a", "b"]) == .all)
        #expect(access(nil).groupState(.music, ["a", "b"]) == .all)
        #expect(access("deny_all").groupState(.music, ["a", "b"]) == .none)
    }

    @Test("exceptions that split the group make it some")
    func split() {
        #expect(access("deny_all", [("a", "allow")]).groupState(.music, ["a", "b"]) == .some)
        #expect(access("allow_all", [("a", "deny")]).groupState(.music, ["a", "b"]) == .some)
    }

    @Test("allowing under deny_all adds exceptions and keeps the others")
    func allowUnderDenyAll() {
        let out = access("deny_all", [("x", "allow")]).withGroup(.music, ["a", "b"], allow: true)
        #expect(out.allow == ["x", "a", "b"])
        #expect(out.deny == [])
    }

    @Test("allowing under allow_all drops denials instead of storing the default")
    func allowUnderAllowAll() {
        let out = access("allow_all", [("a", "deny"), ("x", "deny")]).withGroup(.music, ["a", "b"], allow: true)
        #expect(out.allow == [])
        #expect(out.deny == ["x"])
    }

    @Test("denying under allow_all stores denials; denying under deny_all drops allowances")
    func deny() {
        let stored = access("allow_all").withGroup(.music, ["a"], allow: false)
        #expect(stored.allow == [] && stored.deny == ["a"])
        let dropped = access("deny_all", [("a", "allow"), ("x", "allow")]).withGroup(.music, ["a"], allow: false)
        #expect(dropped.allow == ["x"] && dropped.deny == [])
    }

    @Test("another kind's exceptions are left out of this kind's lists")
    func otherKind() {
        let out = access("allow_all", other: [("book", "deny")]).withGroup(.music, ["a"], allow: false)
        #expect(out.deny == ["a"])
        #expect(out.allow == [])
    }

    @Test("access is read and grants are written under /api/v1")
    func requests() async throws {
        let answer = #"{"user_id":"m1","policies":[{"media_kind":"music","policy":"deny_all"}],"grants":[{"media_kind":"music","item_id":"t1","effect":"allow"}]}"#
        let mock = await MockURLProtocol.makeStubbedSession { request in
            request.httpMethod == "GET"
                ? .init(statusCode: 200, body: Data(answer.utf8), headers: ["Content-Type": "application/json"])
                : .init(statusCode: 204, body: Data(), headers: [:])
        }
        let tokens = TokenSession(Tokens(accessToken: "a", refreshToken: "r", expiresAt: .distantFuture, scope: ""))
        let client = OwnAudioClient(host: host, tokens: tokens, session: mock.urlSession)

        let read = try await client.memberAccess(userId: "m1")
        #expect(read.groupState(.music, ["t1"]) == .all)
        #expect(read.groupState(.music, ["t2"]) == .none)
        try await client.replaceGrants(userId: "m1", kind: .music, allow: ["t1"], deny: [])

        let log = await mock.requestLog()
        #expect(log.count == 2)
        #expect(log[0].url?.path == "/api/v1/family/members/m1/access")
        #expect(log[1].httpMethod == "PUT")
        #expect(log[1].url?.path == "/api/v1/family/members/m1/grants")
        let body = log[1].httpBody ?? log[1].httpBodyStream.map { stream -> Data in
            stream.open(); defer { stream.close() }
            var data = Data(); var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; data.append(buffer, count: n) }
            return data
        } ?? Data()
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["media_kind"] as? String == "music")
        #expect(json["allow"] as? [String] == ["t1"])
        #expect(json["deny"] as? [String] == [])
    }
}
