import Foundation
import Testing
@testable import MailCore

@Suite("ThreadAssigner Tests")
struct ThreadAssignerTests {

    private func message(
        _ id: String,
        account: String = "acc1",
        subject: String,
        internetMessageID: String? = nil,
        inReplyTo: String? = nil,
        references: [String] = [],
        receivedAt: Date
    ) -> ThreadAssigner.Incoming {
        ThreadAssigner.Incoming(
            messageID: id,
            accountID: account,
            subject: subject,
            internetMessageID: internetMessageID,
            inReplyTo: inReplyTo,
            references: references,
            receivedAt: receivedAt
        )
    }

    @Test("Nested replies group onto the root's thread")
    func nestedRepliesShareRootThread() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let root = message("m1", subject: "Kickoff", internetMessageID: "<root@x>", receivedAt: base)
        let reply = message("m2", subject: "Re: Kickoff", internetMessageID: "<r1@x>", inReplyTo: "<root@x>", receivedAt: base + 60)
        let nested = message("m3", subject: "Re: Re: Kickoff", internetMessageID: "<r2@x>", inReplyTo: "<r1@x>", receivedAt: base + 120)

        let result = ThreadAssigner.assign([root, reply, nested])

        let threads = Dictionary(uniqueKeysWithValues: result.assignments.map { ($0.messageID, $0.threadID) })
        #expect(threads["m1"] == "m1")
        #expect(threads["m2"] == "m1")
        #expect(threads["m3"] == "m1")
        #expect(result.assignments.first { $0.messageID == "m2" }?.joinedExistingThread == true)
        #expect(result.assignments.first { $0.messageID == "m3" }?.joinedExistingThread == true)
    }

    @Test("References chain links a reply whose In-Reply-To is missing")
    func referencesChainAdoptsParent() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let root = message("m1", subject: "Plan", internetMessageID: "<root@x>", receivedAt: base)
        let grandchild = message(
            "m3",
            subject: "Re: Plan",
            internetMessageID: "<r2@x>",
            references: ["<root@x>", "<lost@x>", "<r1@x>"],
            receivedAt: base + 120
        )

        let result = ThreadAssigner.assign([root, grandchild])

        let threads = Dictionary(uniqueKeysWithValues: result.assignments.map { ($0.messageID, $0.threadID) })
        #expect(threads["m3"] == "m1")
    }

    @Test("Identical subjects and Message-IDs in different accounts stay separate")
    func crossAccountSeparation() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let a1 = message("a1", account: "acc1", subject: "Budget", internetMessageID: "<same@x>", receivedAt: base)
        let a2 = message("a2", account: "acc2", subject: "Budget", internetMessageID: "<same@x>", receivedAt: base + 30)
        let reply = message("a3", account: "acc2", subject: "Re: Budget", internetMessageID: "<r@x>", inReplyTo: "<same@x>", receivedAt: base + 60)

        let result = ThreadAssigner.assign([a1, a2, reply])

        let threads = Dictionary(uniqueKeysWithValues: result.assignments.map { ($0.messageID, $0.threadID) })
        #expect(threads["a1"] == "a1")
        #expect(threads["a2"] == "a2")
        // The reply resolves to acc2's thread, never acc1's.
        #expect(threads["a3"] == "a2")
    }

    @Test("Orphan messages with no references start their own threads")
    func orphansStartOwnThreads() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let orphan = message("o1", subject: "Re: Gone", internetMessageID: "<o1@x>", inReplyTo: "<missing@x>", receivedAt: base)
        let lone = message("o2", subject: "Standalone", receivedAt: base + 30)

        let result = ThreadAssigner.assign([orphan, lone])

        let threads = Dictionary(uniqueKeysWithValues: result.assignments.map { ($0.messageID, $0.threadID) })
        // Orphan reply whose parent was never seen: own thread, not crashed, not misgrouped.
        #expect(threads["o1"] == "o1")
        #expect(threads["o2"] == "o2")
        #expect(result.assignments.first { $0.messageID == "o1" }?.joinedExistingThread == false)
    }

    @Test("Subject fallback groups replies when the provider strips Message-IDs")
    func subjectFallbackGroupsWithinAccount() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let root = message("s1", subject: "Quarterly numbers", receivedAt: base)
        let reply = message("s2", subject: "Re: Quarterly numbers", receivedAt: base + 90)

        let result = ThreadAssigner.assign([root, reply])

        let threads = Dictionary(uniqueKeysWithValues: result.assignments.map { ($0.messageID, $0.threadID) })
        #expect(threads["s2"] == "s1")
        #expect(result.assignments.first { $0.messageID == "s2" }?.joinedExistingThread == true)
    }

    @Test("Prior indexes adopt a late-arriving reply into the persisted thread")
    func priorIndexesBridgeBatches() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let first = ThreadAssigner.assign([
            message("m1", subject: "Kickoff", internetMessageID: "<root@x>", receivedAt: base)
        ])
        let late = ThreadAssigner.assign(
            [message("m2", subject: "Re: Kickoff", inReplyTo: "<root@x>", receivedAt: base + 60)],
            prior: first.indexes
        )

        #expect(late.assignments.first?.threadID == "m1")
        #expect(late.assignments.first?.joinedExistingThread == true)
    }

    @Test("Processing order is irrelevant: reply-first input still joins the root")
    func orderIrrelevance() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let root = message("m1", subject: "Kickoff", internetMessageID: "<root@x>", receivedAt: base)
        let reply = message("m2", subject: "Re: Kickoff", inReplyTo: "<root@x>", receivedAt: base + 60)

        let forward = ThreadAssigner.assign([root, reply])
        let backward = ThreadAssigner.assign([reply, root])

        #expect(Dictionary(uniqueKeysWithValues: forward.assignments.map { ($0.messageID, $0.threadID) })
            == Dictionary(uniqueKeysWithValues: backward.assignments.map { ($0.messageID, $0.threadID) }))
    }
}
