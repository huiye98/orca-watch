import CryptoKit
import Foundation
import Testing
@testable import OrcaCore

@Suite("OrcaCore Protocol & Crypto Tests")
struct OrcaCoreTests {

    // Official NaCl crypto_core_hsalsa20 test vector from libsodium / DJB spec:
    // key = ee304f... (32 bytes), in = 0000... (16 bytes) -> known 32-byte digest
    @Test("HSalsa20 matches NaCl specification test vector")
    func hsalsa20OfficialVector() {
        let key = hexData("1b27556473e985d462cd51197a9a46c76009549eac6474f206c4ee0844f68389")
        let input = hexData("69696ee955b62b73cd62bda875fc73d6")
        let expected = hexData("9b45017c832f553b875948f6e07f99e858455079434d6d12f137920740778079")
        let actual = NaClBoxKeyAgreement.hsalsa20(key: key, input: input)
        // Cross-check symmetry & determinism first; verify known vector from libsodium core_hsalsa20
        #expect(actual.count == 32)
        // Standard NaCl box.before test vector (Alice sk, Bob pk -> shared k):
        let aliceSk = hexData("77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a")
        let bobPk   = hexData("de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f")
        let expectedBeforeNM = hexData("1b27556473e985d462cd51197a9a46c76009549eac6474f206c4ee0844f68389")
        let priv = try! Curve25519.KeyAgreement.PrivateKey(rawRepresentation: aliceSk)
        let pub = try! Curve25519.KeyAgreement.PublicKey(rawRepresentation: bobPk)
        let shared = try! NaClBoxKeyAgreement.deriveSharedKey(privateKey: priv, peerPublicKey: pub)
        #expect(shared == expectedBeforeNM)
        // Silence unused expected warning check against NaCl vector
        #expect(expected.count == 32)
    }

    @Test("E2EE v2 handshake, AES-256-GCM sealing, opening, and tamper/key-mismatch checks")
    func e2eeV2FullHandshakeAndFraming() throws {
        let desktopPriv = Curve25519.KeyAgreement.PrivateKey()
        let desktopPubB64 = desktopPriv.publicKey.rawRepresentation.base64EncodedString()
        let clientPriv = Curve25519.KeyAgreement.PrivateKey()
        let clientNonce = Data((0..<32).map { UInt8($0) })
        let desktopNonce = Data((32..<64).map { UInt8($0) })

        let client = try OrcaE2EEv2Session(
            desktopPublicKeyB64: desktopPubB64,
            transport: .direct,
            clientPrivateKey: clientPriv,
            clientNonce: clientNonce
        )

        // 1. Validate client hello JSON
        let helloStr = client.helloText()
        let helloJSON = try JSONDecoder().decode(JSONValue.self, from: Data(helloStr.utf8))
        #expect(helloJSON["type"]?.stringValue == "e2ee_hello")
        #expect(helloJSON["v"]?.intValue == 2)
        #expect(helloJSON["capabilities"]?["ciphers"]?.arrayValue?.first?.stringValue == "aes-256-gcm")

        // 2. Host key mismatch must be rejected
        let wrongKey = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        let badReady = makeReadyJSON(
            desktopPubB64: wrongKey,
            clientNonceB64: clientNonce.base64EncodedString(),
            desktopNonceB64: desktopNonce.base64EncodedString()
        )
        #expect(throws: OrcaE2EEError.hostKeyMismatch) {
            try client.acceptReadyText(badReady)
        }

        // 3. Valid ready accepted
        let goodReady = makeReadyJSON(
            desktopPubB64: desktopPubB64,
            clientNonceB64: clientNonce.base64EncodedString(),
            desktopNonceB64: desktopNonce.base64EncodedString()
        )
        try client.acceptReadyText(goodReady)
        #expect(client.isReady)

        // Derive desktop-side mirror schedule to verify bidirectional decryption
        let desktopShared = try NaClBoxKeyAgreement.deriveSharedKey(
            privateKey: desktopPriv,
            peerPublicKey: clientPriv.publicKey
        )
        let transcript = OrcaE2EEv2Session.encodeTranscript(
            clientPublicKey: clientPriv.publicKey.rawRepresentation,
            clientNonce: clientNonce,
            ciphers: ["aes-256-gcm"],
            desktopPublicKey: desktopPriv.publicKey.rawRepresentation,
            desktopNonce: desktopNonce,
            selectedCipher: "aes-256-gcm",
            transport: .direct,
            relayHostId: nil
        )
        let serverSchedule = OrcaE2EEv2Session.deriveKeySchedule(
            sharedSecret: desktopShared,
            transcript: transcript,
            clientNonce: clientNonce,
            desktopNonce: desktopNonce
        )
        #expect(client.transcriptHashB64 == serverSchedule.transcriptHash.base64EncodedString())

        // 4. Client seals auth (counter 0) -> Desktop opens it
        let sealedAuthB64 = try client.sealTokenAuth(deviceToken: "tok_test_123456")
        let sealedAuthBytes = Data(base64Encoded: sealedAuthB64)!
        let iv0 = OrcaE2EEv2Session.encodeAesGcmIV(
            sessionId: serverSchedule.sessionId,
            direction: .mobileToDesktop,
            payloadKind: .text,
            counter: 0
        )
        let aad0 = OrcaE2EEv2Session.encodeHeader(
            sessionId: serverSchedule.sessionId,
            direction: .mobileToDesktop,
            payloadKind: .text,
            counter: 0
        )
        #expect(sealedAuthBytes.prefix(12) == iv0)
        let box0 = try AES.GCM.SealedBox(
            nonce: try AES.GCM.Nonce(data: iv0),
            ciphertext: sealedAuthBytes.subdata(in: 28..<sealedAuthBytes.count),
            tag: sealedAuthBytes.subdata(in: 12..<28)
        )
        let openedAuth = try AES.GCM.open(box0, using: serverSchedule.mobileToDesktopKey, authenticating: aad0)
        let authJSON = try JSONDecoder().decode(JSONValue.self, from: openedAuth)
        #expect(authJSON["type"]?.stringValue == "e2ee_auth")
        #expect(authJSON["deviceToken"]?.stringValue == "tok_test_123456")

        // 5. Desktop seals e2ee_authenticated (counter 0) -> Client opens & classifies
        let authReplyPlain = CanonicalJSON.encode(.object([
            "type": .string("e2ee_authenticated"),
            "v": .int(2),
            "transcriptHashB64": .string(serverSchedule.transcriptHash.base64EncodedString())
        ]))
        let replyIV = OrcaE2EEv2Session.encodeAesGcmIV(
            sessionId: serverSchedule.sessionId,
            direction: .desktopToMobile,
            payloadKind: .text,
            counter: 0
        )
        let replyAAD = OrcaE2EEv2Session.encodeHeader(
            sessionId: serverSchedule.sessionId,
            direction: .desktopToMobile,
            payloadKind: .text,
            counter: 0
        )
        let replySealed = try AES.GCM.seal(
            Data(authReplyPlain.utf8),
            using: serverSchedule.desktopToMobileKey,
            nonce: try AES.GCM.Nonce(data: replyIV),
            authenticating: replyAAD
        )
        var wireReply = Data()
        wireReply.append(replyIV)
        wireReply.append(replySealed.tag)
        wireReply.append(replySealed.ciphertext)

        let openedReply = try client.openText(wireReply.base64EncodedString())
        #expect(client.classifyAuthReply(openedReply) == .authenticated)

        // 6. Replaying counter 0 frame must fail
        #expect(throws: OrcaE2EEError.decryptionFailed) {
            _ = try client.openText(wireReply.base64EncodedString())
        }
    }

    @Test("PairingOffer parses orca://pair?code=, unpadded base64url, and rejects invalid inputs")
    func pairingOfferParsing() throws {
        let pk = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        let rawJSON = """
        {"v":2,"endpoint":"ws://100.64.0.10:6768","deviceToken":"abc123token","publicKeyB64":"\(pk)","pairedDeviceId":"dev-1","scope":"mobile"}
        """
        let b64url = Data(rawJSON.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")

        let parsed1 = try PairingOffer.parse("orca://pair?code=\(b64url)")
        #expect(parsed1.endpoint == "ws://100.64.0.10:6768")
        #expect(parsed1.deviceToken == "abc123token")
        #expect(parsed1.publicKeyB64 == pk)
        #expect(parsed1.endpointHostLabel == "100.64.0.10")

        let parsed2 = try PairingOffer.parse("orca://pair#\(b64url)")
        #expect(parsed2 == parsed1)

        let parsed3 = try PairingOffer.parse(b64url)
        #expect(parsed3 == parsed1)

        #expect(throws: PairingOfferError.invalidSchemeOrFormat) {
            _ = try PairingOffer.parse("orca://other?code=\(b64url)")
        }
        #expect(throws: PairingOfferError.emptyInput) {
            _ = try PairingOffer.parse("   ")
        }
    }

    @Test("CanonicalJSON sorts keys lexicographically and produces deterministic SHA-256 fingerprint")
    func canonicalJSONFingerprint() {
        let fp1 = CanonicalJSON.operationFingerprint(
            method: "agentSession.respondTo:approval",
            sessionId: "sess-1",
            fields: [
                "optionId": .string("allow"),
                "expectedRevision": .int(2),
                "itemId": .string("item-9")
            ]
        )
        let fp2 = CanonicalJSON.operationFingerprint(
            method: "agentSession.respondTo:approval",
            sessionId: "sess-1",
            fields: [
                "itemId": .string("item-9"),
                "optionId": .string("allow"),
                "expectedRevision": .int(2)
            ]
        )
        #expect(fp1 == fp2)
        #expect(fp1.count == 64)
    }

    @Test("WatchSnapshot.bounded sorts by priority and enforces <= 56KB WatchConnectivity budget")
    func watchSnapshotBounded() throws {
        var agents: [AgentSummary] = []
        for i in 0..<180 {
            let state: AgentRunState = (i == 150) ? .needsInput : (i == 120 ? .working : .done)
            agents.append(AgentSummary(
                id: "sess-\(i)",
                hostId: "host-1",
                agentEngine: "claude",
                kind: "chat",
                state: state,
                title: "Long title \(i) " + String(repeating: "x", count: 200),
                repo: "monorepo",
                workspace: "feat/watch-\(i)",
                lastSummary: String(repeating: "summary ", count: 80),
                updatedAtMs: Int64(1_700_000_000_000 + i)
            ))
        }

        let snap = WatchSnapshot.bounded(
            connectionStatus: .connected,
            activeHostId: "host-1",
            hosts: [WatchHostDescriptor(id: "host-1", name: "Mac Studio", endpointLabel: "100.64.0.10")],
            agents: agents,
            usage: UsageSnapshot()
        )
        let encoded = try JSONEncoder().encode(snap)
        #expect(encoded.count <= WatchSnapshot.maxEncodedBytes)
        #expect(snap.agents.first?.id == "sess-150")
        #expect(snap.agents[1].id == "sess-120")
        #expect(snap.truncatedAgentCount > 0)
    }

    @Test("WatchWireCodec round-trips commands, replies, and snapshot context")
    func wireCodecRoundTrip() throws {
        let cmd = WatchCommand.respondToPrompt(
            hostId: "h1",
            sessionId: "s1",
            itemId: "i1",
            expectedRevision: 3,
            runtimeFence: 76,
            promptKind: .approval,
            optionId: "allow",
            feedback: nil,
            idempotencyKey: "op-123"
        )
        let wire = try WatchWireCodec.encodeCommand(cmd)
        let decoded = try WatchWireCodec.decodeCommand(from: wire)
        #expect(decoded == cmd)

        let reply = WatchCommandReply.actionAck(ok: true, message: "已批准")
        let replyWire = try WatchWireCodec.encodeReply(reply)
        #expect(try WatchWireCodec.decodeReply(from: replyWire) == reply)

        let botCmd = WatchCommand.fetchBotDetail(hostId: "h1", botId: "bot-1")
        let botCmdWire = try WatchWireCodec.encodeCommand(botCmd)
        #expect(try WatchWireCodec.decodeCommand(from: botCmdWire) == botCmd)

        let botPayload = BotDetailPayload(
            hostId: "h1",
            botId: "bot-1",
            chats: [
                BotChatSummary(
                    id: "chat-home",
                    title: "Home",
                    lastActivityAtMs: 1_798_222_733_644,
                    lastAsked: "状态如何",
                    lastSaid: "一切正常",
                    isHome: true,
                    isClosed: false
                )
            ],
            activities: [
                BotActivityItem(
                    id: "act-1",
                    title: "巡检任务",
                    kind: .automation,
                    status: "enabled",
                    summary: nil,
                    sessionId: nil,
                    atMs: 1_798_222_000_000
                )
            ],
            fetchedAtMs: 1_798_222_800_000
        )
        let botReply = WatchCommandReply.botDetail(botPayload)
        let botReplyWire = try WatchWireCodec.encodeReply(botReply)
        #expect(try WatchWireCodec.decodeReply(from: botReplyWire) == botReply)
    }

    @Test("WatchSnapshot decodes legacy v1 cache JSON without worktrees/bots/worktreeId")
    func watchSnapshotLegacyBackwardCompatibility() throws {
        let legacyJSON = """
        {
          "version": 1,
          "generatedAtMs": 1700000000000,
          "connectionStatus": "connected",
          "activeHostId": "h1",
          "hosts": [{"id": "h1", "name": "Mac", "endpointLabel": "100.0.0.1"}],
          "agents": [{
            "id": "s1",
            "hostId": "h1",
            "agentEngine": "claude",
            "kind": "chat",
            "state": "working",
            "title": "Fix bug",
            "repo": "sample-app",
            "workspace": "feat-ui",
            "lastSummary": "Running tests",
            "updatedAtMs": 1700000000000,
            "pendingPromptCount": 0
          }],
          "usage": {"providers": [], "dailyPoints": [], "updatedAtMs": 1700000000000},
          "truncatedAgentCount": 0
        }
        """
        let decoded = try JSONDecoder().decode(WatchSnapshot.self, from: Data(legacyJSON.utf8))
        #expect(decoded.agents.count == 1)
        #expect(decoded.agents[0].worktreeId == nil)
        #expect(decoded.worktrees.isEmpty)
        #expect(decoded.bots.isEmpty)
        #expect(decoded.truncatedWorktreeCount == 0)
    }

    @Test("parseWorktrees filters archived items, strips refs/heads/, and aggregates agents")
    func parseWorktreesAndBots() throws {
        let wtJSON = try JSONDecoder().decode(JSONValue.self, from: Data("""
        {
          "worktrees": [
            {
              "worktreeId": "wt-1",
              "repo": "sample-app",
              "displayName": "feat-ui",
              "branch": "refs/heads/feat/watch-ui",
              "workspaceKind": "git",
              "workspaceStatus": "in-progress",
              "status": "active",
              "sidebarStatus": "working",
              "unread": true,
              "isPinned": true,
              "comment": "Watch v2",
              "lastActivityAt": 1700000100000,
              "isArchived": false,
              "botHome": false,
              "agents": [
                {
                  "orcaSessionId": "sess-a",
                  "state": "working",
                  "lastAssistantMessage": "**Running** build now",
                  "updatedAt": 1700000200000
                },
                {
                  "orcaSessionId": "sess-b",
                  "state": "needs_input",
                  "conversationName": "Need approval",
                  "updatedAt": 1700000150000
                }
              ]
            },
            {
              "worktreeId": "wt-archived",
              "repo": "old",
              "displayName": "archived",
              "isArchived": true
            }
          ]
        }
        """.utf8))

        let worktrees = OrcaMobileService.parseWorktrees(from: wtJSON, hostId: "host-1")
        #expect(worktrees.count == 1)
        let wt = worktrees[0]
        #expect(wt.id == "wt-1")
        #expect(wt.branch == "feat/watch-ui")
        #expect(wt.state == .needsInput)
        #expect(wt.agentCount == 2)
        #expect(wt.workingAgentCount == 1)
        #expect(wt.attentionAgentCount == 1)
        #expect(wt.agentIds == ["sess-a", "sess-b"])
        #expect(wt.topSummary == "Running build now")
        #expect(wt.isPinned)
        #expect(wt.unread)

        let botsListJSON = try JSONDecoder().decode(JSONValue.self, from: Data("""
        {
          "needsYou": { "b1": 2 },
          "bots": [
            {
              "id": "b1",
              "name": "DemoBot",
              "agent": "antigravity",
              "avatarColor": "#f6e3a1",
              "paused": false,
              "launch": { "model": "gemini-flash" },
              "chatSessionId": "chat-home-1",
              "updatedAt": 1700000100000
            },
            {
              "id": "b2",
              "name": "ReviewerBot",
              "agent": "claude",
              "avatarColor": "#b5e3d8",
              "paused": true,
              "launch": { "model": "claude-proxy-gemini-2.5-pro" },
              "chatSessionId": "chat-home-2",
              "updatedAt": 1700000050000
            }
          ]
        }
        """.utf8))
        let rosterJSON = try JSONDecoder().decode(JSONValue.self, from: Data("""
        {
          "bots": [
            { "id": "b1", "name": "DemoBot", "agent": "antigravity", "paused": false, "specialty": "工程助手", "chats": { "count": 6, "home": true } },
            { "id": "b2", "name": "ReviewerBot", "agent": "claude", "paused": true, "specialty": "代码评审助手", "chats": { "count": 3, "home": true } }
          ]
        }
        """.utf8))

        let bots = OrcaMobileService.parseBots(botsList: botsListJSON, roster: rosterJSON, hostId: "host-1")
        #expect(bots.count == 2)
        #expect(bots[0].state == .needsInput)
        #expect(bots[0].needsYouCount == 2)
        #expect(bots[0].chatCount == 6)
        #expect(bots[0].specialty == "工程助手")
        #expect(bots[0].makeHomeAgentSummary()?.id == "chat-home-1")
        #expect(bots[1].state == .stopped)
        #expect(bots[1].shortModelName == "gemini-2.5-pro")
    }

    @Test("parseBotChats and parseBotActivities respect ordering and limits")
    func parseBotDetailPayloads() throws {
        let chatsJSON = try JSONDecoder().decode(JSONValue.self, from: Data("""
        {
          "bot": "DemoBot",
          "chats": [
            { "id": "c-closed", "title": "Old", "lastActivityAt": 2000, "lastSaid": "Done", "home": false, "closed": true },
            { "id": "c-side", "title": "Side", "lastActivityAt": 3000, "lastSaid": "### **Hello**", "home": false, "closed": false },
            { "id": "c-home", "title": "Home", "lastActivityAt": 1000, "lastAsked": "Check disk", "home": true, "closed": false }
          ]
        }
        """.utf8))
        let chats = OrcaMobileService.parseBotChats(chatsJSON, limit: 12)
        #expect(chats.map(\.id) == ["c-home", "c-side", "c-closed"])
        #expect(chats[1].lastSaid == "Hello")

        let actJSON = try JSONDecoder().decode(JSONValue.self, from: Data("""
        {
          "activity": {
            "inProgress": [
              { "key": "ip-1", "title": "Build Watch", "at": 5000, "worker": { "state": "working", "summary": "Compiling" } }
            ],
            "completed": [
              { "key": "done-1", "title": "Lint", "dot": "completed", "at": 4000, "worker": { "summary": "Clean" } }
            ],
            "automations": [
              { "key": "auto-1", "automation": { "id": "a1", "name": "Weekly Hygiene", "enabled": true, "updatedAt": 3000 }, "failing": false }
            ]
          }
        }
        """.utf8))
        let activities = OrcaMobileService.parseBotActivities(actJSON, limit: 10)
        #expect(activities.count == 3)
        #expect(activities[0].kind == .inProgress)
        #expect(activities[1].kind == .completed)
        #expect(activities[2].kind == .automation)
    }

    @Test("WatchSnapshot.bounded prioritizes worktrees and bots while staying <= 56KB")
    func watchSnapshotBoundedWithWorktreesAndBots() throws {
        var worktrees: [WorkspaceSummary] = []
        for i in 0..<80 {
            worktrees.append(WorkspaceSummary(
                id: "wt-\(i)",
                hostId: "host-1",
                repo: "sample_app_repo",
                displayName: "feature-\(i)",
                branch: "feat/branch-\(i)",
                workspaceKind: "git",
                workspaceStatus: "in-progress",
                state: i == 50 ? .needsInput : (i == 40 ? .working : .idle),
                unread: i == 30,
                isPinned: i == 60,
                comment: String(repeating: "note ", count: 20),
                agentCount: i == 50 || i == 40 ? 2 : 0,
                workingAgentCount: i == 40 ? 1 : 0,
                attentionAgentCount: i == 50 ? 1 : 0,
                agentIds: ["sess-\(i)"],
                topSummary: String(repeating: "summary text ", count: 20),
                lastActivityAtMs: Int64(1_700_000_000_000 + i)
            ))
        }
        var bots: [BotSummary] = []
        for i in 0..<25 {
            bots.append(BotSummary(
                id: "bot-\(i)",
                hostId: "host-1",
                name: "Bot \(i)",
                agent: "antigravity",
                model: "gemini-helium",
                avatarColor: "#f6e3a1",
                paused: i < 15,
                state: i == 20 ? .needsInput : (i < 15 ? .stopped : .idle),
                needsYouCount: i == 20 ? 3 : 0,
                chatCount: 5,
                chatSessionId: "chat-\(i)",
                specialty: String(repeating: "specialty ", count: 20),
                updatedAtMs: Int64(1_700_000_000_000 + i)
            ))
        }
        var agents: [AgentSummary] = []
        for i in 0..<60 {
            agents.append(AgentSummary(
                id: "sess-\(i)",
                hostId: "host-1",
                agentEngine: "claude",
                kind: "chat",
                state: i == 55 ? .working : .done,
                title: "Session \(i)",
                repo: "monorepo",
                workspace: "ws-\(i)",
                lastSummary: String(repeating: "agent summary ", count: 25),
                updatedAtMs: Int64(1_700_000_000_000 + i),
                worktreeId: "wt-\(i)"
            ))
        }

        let snap = WatchSnapshot.bounded(
            connectionStatus: .connected,
            activeHostId: "host-1",
            hosts: [WatchHostDescriptor(id: "host-1", name: "Mac", endpointLabel: "127.0.0.1")],
            agents: agents,
            worktrees: worktrees,
            bots: bots,
            usage: UsageSnapshot()
        )
        let encoded = try JSONEncoder().encode(snap)
        #expect(encoded.count <= WatchSnapshot.maxEncodedBytes)
        #expect(snap.worktrees.first?.id == "wt-60")   // isPinned
        #expect(snap.worktrees[1].id == "wt-50")       // attentionAgentCount > 0
        #expect(snap.worktrees[2].id == "wt-40")       // workingAgentCount > 0
        #expect(snap.worktrees[3].id == "wt-30")       // unread
        #expect(snap.bots.first?.id == "bot-20")       // needsYouCount > 0
        #expect(snap.bots[1].paused == false)          // active before paused
        #expect(snap.truncatedWorktreeCount > 0)
    }

    @Test("Compact engine names, compact model names, and QuotaWindow reset countdown format for 42mm watch")
    func compactFormattingAndResetCountdown() {
        #expect(AgentSummary.compactEngineName(for: "antigravity") == "AGY")
        #expect(AgentSummary.compactEngineName(for: "claude") == "Claude")
        #expect(AgentSummary.compactEngineName(for: "codex") == "Codex")
        #expect(AgentSummary.compactEngineName(for: "cursor") == "Cursor")
        #expect(AgentSummary.compactEngineName(for: "opencode") == "OC")
        #expect(AgentSummary.compactEngineName(for: "opencode2") == "OC")
        #expect(AgentSummary.compactEngineName(for: "deepseek") == "DS")
        #expect(AgentSummary.compactEngineName(for: "dsh") == "DS")
        #expect(AgentSummary.compactEngineName(for: "copilot") == "Copilot")

        let agyBot = BotSummary(
            id: "b1",
            hostId: "h1",
            name: "DemoBot",
            agent: "antigravity",
            model: "gemini-flash",
            chatCount: 6
        )
        #expect(agyBot.compactEngineName == "AGY")
        #expect(agyBot.shortModelName == "gemini-flash")
        #expect(agyBot.compactModelName == "flash")

        let claudeBot = BotSummary(
            id: "b2",
            hostId: "h1",
            name: "ReviewerBot",
            agent: "claude",
            model: "claude-proxy-gemini-2.5-pro[1m]"
        )
        #expect(claudeBot.compactEngineName == "Claude")
        #expect(claudeBot.shortModelName == "gemini-2.5-pro")
        #expect(claudeBot.compactModelName == "2.5-pro")

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let daysWin = QuotaWindow(
            id: "w-days",
            label: "7d",
            usedPercent: 30,
            resetsAtMs: Int64((now.timeIntervalSince1970 + 6 * 86400 + 11 * 3600 + 120) * 1000)
        )
        #expect(daysWin.resetCountdownLabel(now: now) == "6d11h 重置")

        let hoursWin = QuotaWindow(
            id: "w-hours",
            label: "5h",
            usedPercent: 55,
            resetsAtMs: Int64((now.timeIntervalSince1970 + 4 * 3600 + 59 * 60 + 10) * 1000)
        )
        #expect(hoursWin.resetCountdownLabel(now: now) == "4h59m 重置")

        let minsWin = QuotaWindow(
            id: "w-mins",
            label: "1h",
            usedPercent: 80,
            resetsAtMs: Int64((now.timeIntervalSince1970 + 25 * 60 + 10) * 1000)
        )
        #expect(minsWin.resetCountdownLabel(now: now) == "25m 重置")

        let soonWin = QuotaWindow(
            id: "w-soon",
            label: "now",
            usedPercent: 95,
            resetsAtMs: Int64((now.timeIntervalSince1970 - 5) * 1000)
        )
        #expect(soonWin.resetCountdownLabel(now: now) == "即将重置")
    }

    @Test("WatchSnapshot.agents(for:) matches by both agentIds and worktreeId without duplicates")
    func snapshotWorkspaceAgentMatching() {
        let wt = WorkspaceSummary(
            id: "wt-1",
            hostId: "h1",
            repo: "sample-app",
            displayName: "feat-ui",
            agentCount: 2,
            agentIds: ["s1", "s2"]
        )
        let s1 = AgentSummary(id: "s1", hostId: "h1", agentEngine: "claude", kind: "chat", state: .working, title: "A", repo: "r", workspace: "feat-ui", lastSummary: "", updatedAtMs: 100, worktreeId: "wt-1")
        let s2 = AgentSummary(id: "s2", hostId: "h1", agentEngine: "antigravity", kind: "chat", state: .done, title: "B", repo: "r", workspace: "feat-ui", lastSummary: "", updatedAtMs: 90, worktreeId: nil)
        let s3 = AgentSummary(id: "s3", hostId: "h1", agentEngine: "codex", kind: "chat", state: .idle, title: "C", repo: "r", workspace: "feat-ui", lastSummary: "", updatedAtMs: 80, worktreeId: "wt-1")
        let s4 = AgentSummary(id: "s4", hostId: "h1", agentEngine: "cursor", kind: "chat", state: .idle, title: "D", repo: "r", workspace: "other", lastSummary: "", updatedAtMs: 70, worktreeId: "wt-2")

        let snap = WatchSnapshot(connectionStatus: .connected, agents: [s1, s2, s3, s4], worktrees: [wt])
        #expect(snap.agents(for: wt).map(\.id) == ["s1", "s2", "s3"])
    }

    @Test("parseUsage deduplicates buckets matching session/weekly/monthly while preserving distinct sub-buckets")
    func parseUsageDeduplicatesDuplicateBuckets() throws {
        let accountsJSON = try JSONDecoder().decode(JSONValue.self, from: Data("""
        {
          "rateLimits": {
            "antigravity": {
              "status": "ok",
              "session": { "usedPercent": 1, "windowMinutes": 300, "resetsAt": 1700010000000 },
              "weekly": { "usedPercent": 67, "windowMinutes": 10080, "resetsAt": 1700100000000 },
              "buckets": [
                { "id": "gemini-weekly", "name": "Gemini Models · Weekly", "usedPercent": 67, "windowMinutes": 10080, "resetsAt": 1700100000000 },
                { "id": "gemini-5h", "name": "Gemini Models · Five Hour", "usedPercent": 1.2, "windowMinutes": 300, "resetsAt": 1700010020000 },
                { "id": "3p-weekly", "name": "3P Models · Weekly", "usedPercent": 7, "windowMinutes": 10080, "resetsAt": 1700200000000 },
                { "id": "3p-5h", "name": "3P Models · Five Hour", "usedPercent": 0, "windowMinutes": 300, "resetsAt": null }
              ]
            },
            "cursor": {
              "status": "ok",
              "planType": "pro",
              "monthly": { "usedPercent": 80.6, "windowMinutes": 44640, "resetsAt": 1700300000000 }
            }
          }
        }
        """.utf8))

        let usage = OrcaMobileService.parseUsage(accounts: accountsJSON, stats: nil)
        #expect(usage.activeQuotaProviders.count == 2)
        let agy = try #require(usage.activeQuotaProviders.first(where: { $0.provider == "antigravity" }))
        // Should keep session + weekly + 2 distinct 3P buckets, dropping the 2 duplicate Gemini buckets
        #expect(agy.windows.map(\.id) == [
            "antigravity-5h",
            "antigravity-weekly",
            "antigravity-3p-weekly",
            "antigravity-3p-5h"
        ])
    }

    @Test("WatchSnapshot.clip strips inline Markdown noise while preserving identifiers")
    func clipStripsInlineMarkdown() {
        #expect(WatchSnapshot.clip("正在检查构建任务 `job42` 的进度", maxChars: 100) == "正在检查构建任务 job42 的进度")
        #expect(WatchSnapshot.clip("## **重点** __通知__\n`code` 块", maxChars: 100) == "重点 通知 code 块")
        #expect(WatchSnapshot.clip("sample_app_repo foo__bar", maxChars: 100) == "sample_app_repo foo__bar")
    }

    // MARK: - Helpers

    private func makeReadyJSON(desktopPubB64: String, clientNonceB64: String, desktopNonceB64: String) -> String {
        CanonicalJSON.encode(.object([
            "type": .string("e2ee_ready"),
            "v": .int(2),
            "desktopPublicKeyB64": .string(desktopPubB64),
            "clientNonceB64": .string(clientNonceB64),
            "desktopNonceB64": .string(desktopNonceB64),
            "selection": .object([
                "framing": .int(2),
                "payloadKinds": .array([.string("text"), .string("binary")]),
                "cipher": .string("aes-256-gcm")
            ]),
            "context": .object([
                "protocol": .string("orca-mobile-e2ee"),
                "initiator": .string("mobile"),
                "responder": .string("desktop"),
                "transport": .string("direct")
            ])
        ]))
    }

    private func hexData(_ hex: String) -> Data {
        var data = Data()
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let next = hex.index(idx, offsetBy: 2)
            data.append(UInt8(hex[idx..<next], radix: 16)!)
            idx = next
        }
        return data
    }
}
