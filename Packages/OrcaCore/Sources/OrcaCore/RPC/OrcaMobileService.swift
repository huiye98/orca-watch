import Foundation

public struct HostStatusInfo: Equatable, Sendable {
    public let runtimeId: String
    public let machineName: String
    public let appVersion: String?
    public let machineModel: String?
}

public struct PairHostOutcome: Equatable, Sendable {
    public let status: HostStatusInfo
    public let directEndpoints: [String]
    public let relay: StoredRelayConfig?
    public let transportKind: ActiveTransportKind
}

public struct HostConnectionUpdate: Equatable, Sendable {
    public let hostId: String
    public let transportKind: ActiveTransportKind
    public let directEndpoints: [String]?
    public let relay: StoredRelayConfig?
    public let preferRelay: Bool
}

public struct ConnectionTestOutcome: Equatable, Sendable {
    public let status: HostStatusInfo
    public let transportKind: ActiveTransportKind
    public let latencyMs: Int
}

/// High-level Orca Mobile RPC service converting live Orca RPC responses into compact Watch models.
public actor OrcaMobileService {
    private var client: OrcaRPCClient?
    private var activeProfileId: String?
    private var activeTransportKind: ActiveTransportKind?
    private var ensuringTask: (hostId: String, generation: UInt64, task: Task<OrcaRPCClient, Error>)?
    private var ensureGeneration: UInt64 = 0
    private var handledIdempotencyKeys: [String: Date] = [:]
    private var onConnectionUpdate: (@Sendable (HostConnectionUpdate) -> Void)?
    private var lastRelayConfirmAt: [String: Date] = [:]
    private var autoProvisionAttemptedHostIds: Set<String> = []

    public init() {}

    public func setConnectionUpdateHandler(_ handler: (@Sendable (HostConnectionUpdate) -> Void)?) {
        self.onConnectionUpdate = handler
    }

    public var currentTransportKind: ActiveTransportKind? {
        activeTransportKind
    }

    public func connect(to profile: PairedHostProfile) async throws -> HostStatusInfo {
        let rpc = try await ensureClient(for: profile)
        return try await fetchHostStatus(using: rpc, fallbackName: profile.name)
    }

    /// Forces a fresh connection attempt and reports live host status, chosen transport, and latency.
    public func testConnection(for profile: PairedHostProfile) async throws -> ConnectionTestOutcome {
        await disconnect()
        let start = Date()
        let rpc = try await ensureClient(for: profile)
        let status = try await fetchHostStatus(using: rpc, fallbackName: profile.name)
        let latencyMs = max(1, Int(Date().timeIntervalSince(start) * 1000))
        return ConnectionTestOutcome(
            status: status,
            transportKind: activeTransportKind ?? .direct,
            latencyMs: latencyMs
        )
    }

    public func disconnect() async {
        ensureGeneration &+= 1
        let inFlight = ensuringTask?.task
        ensuringTask = nil
        inFlight?.cancel()

        let existing = client
        client = nil
        activeProfileId = nil
        activeTransportKind = nil
        await existing?.disconnect()
    }

    /// Probes an `orca://pair` offer before saving it, returning the host's live machine metadata.
    public func verifyPairingOffer(_ offer: PairingOffer) async throws -> HostStatusInfo {
        try await verifyAndPairOffer(offer).status
    }

    /// Probes an `orca://pair` offer via Direct LAN (3.5s) or Orca Cloud Relay (`inviteToken`),
    /// then fetches live host status, direct LAN endpoints, and installs a long-lived Relay resume credential.
    public func verifyAndPairOffer(_ offer: PairingOffer) async throws -> PairHostOutcome {
        let (probe, usedTransport) = try await connectOfferProbe(offer)
        defer {
            Task { await probe.disconnect() }
        }

        let status = try await fetchHostStatus(using: probe, fallbackName: offer.endpointHostLabel)
        let directEndpoints = (try? await fetchDirectEndpoints(using: probe)) ?? []
        let storedRelay = try? await provisionRelayCredential(using: probe, expectedCurrentHash: nil)

        return PairHostOutcome(
            status: status,
            directEndpoints: directEndpoints,
            relay: storedRelay,
            transportKind: usedTransport
        )
    }

    /// Fetches a fresh bounded `WatchSnapshot` (Agents + Workspaces + Bots + Usage + Stats) from the active Orca host.
    public func fetchSnapshot(
        activeHost: PairedHostProfile,
        allHosts: [PairedHostProfile],
        forceUsageRefresh: Bool = false
    ) async throws -> WatchSnapshot {
        try await executeReadWithFailover(for: activeHost) { rpc, transport, retryInPlace in
            async let agentsResult: JSONValue = rpc.call(
                method: "agent.list",
                params: [:],
                retryOnReconnect: retryInPlace
            )
            async let worktreesResult: JSONValue? = try? rpc.call(
                method: "worktree.ps",
                params: ["limit": .int(50)],
                timeoutSeconds: 7.0,
                retryOnReconnect: retryInPlace
            )
            async let botsListResult: JSONValue? = try? rpc.call(
                method: "bots.list",
                params: [:],
                timeoutSeconds: 7.0,
                retryOnReconnect: retryInPlace
            )
            async let botsRosterResult: JSONValue? = try? rpc.call(
                method: "bots.roster",
                params: [:],
                timeoutSeconds: 7.0,
                retryOnReconnect: retryInPlace
            )
            async let accountsResult: JSONValue? = try? rpc.call(
                method: "accounts.list",
                params: ["refreshUsage": .bool(forceUsageRefresh)],
                timeoutSeconds: forceUsageRefresh ? 5.5 : 4.5,
                retryOnReconnect: retryInPlace
            )
            async let statsResult: JSONValue? = try? rpc.call(
                method: "stats.summary",
                params: nil,
                timeoutSeconds: 6.0,
                retryOnReconnect: retryInPlace
            )

            let rawAgents = try await agentsResult
            let rawWorktrees = await worktreesResult
            let rawBotsList = await botsListResult
            let rawBotsRoster = await botsRosterResult
            let rawAccounts = await accountsResult
            let rawStats = await statsResult

            let parsedAgents = Self.parseAgents(from: rawAgents, hostId: activeHost.id)
            let parsedWorktrees = Self.parseWorktrees(from: rawWorktrees, hostId: activeHost.id)
            let parsedBots = Self.parseBots(
                botsList: rawBotsList,
                roster: rawBotsRoster,
                hostId: activeHost.id,
                agents: parsedAgents,
                rawWorktrees: rawWorktrees
            )
            let usage = Self.parseUsage(accounts: rawAccounts, stats: rawStats)

            return WatchSnapshot.bounded(
                connectionStatus: .connected,
                statusMessage: nil,
                activeHostId: activeHost.id,
                hosts: allHosts.map(\.watchDescriptor),
                agents: parsedAgents,
                worktrees: parsedWorktrees,
                bots: parsedBots,
                usage: usage,
                transportKind: transport
            )
        }
    }

    /// Fetches on-demand chats and recent activities for a single Bot (`bots.chats` + `bots.activity`).
    public func fetchBotDetail(
        host: PairedHostProfile,
        botId: String
    ) async throws -> BotDetailPayload {
        try await executeReadWithFailover(for: host) { rpc, _, retryInPlace in
            async let chatsResult: Result<JSONValue, Error> = {
                do {
                    return .success(try await rpc.call(
                        method: "bots.chats",
                        params: ["botId": .string(botId)],
                        retryOnReconnect: retryInPlace
                    ))
                } catch {
                    return .failure(error)
                }
            }()
            async let activityResult: Result<JSONValue, Error> = {
                do {
                    return .success(try await rpc.call(
                        method: "bots.activity",
                        params: ["botId": .string(botId)],
                        retryOnReconnect: retryInPlace
                    ))
                } catch {
                    return .failure(error)
                }
            }()

            let chatsOutcome = await chatsResult
            let activityOutcome = await activityResult

            let rawChats = try? chatsOutcome.get()
            let rawActivity = try? activityOutcome.get()

            if rawChats == nil && rawActivity == nil {
                if case .failure(let err) = chatsOutcome { throw err }
                if case .failure(let err) = activityOutcome { throw err }
            }

            let chats = Self.parseBotChats(rawChats, limit: 12)
            let activities = Self.parseBotActivities(rawActivity, limit: 10)

            return BotDetailPayload(
                hostId: host.id,
                botId: botId,
                chats: chats,
                activities: activities
            )
        }
    }

    /// Fetches recent messages/tool progress and any active pending approvals/questions for one agent.
    public func fetchAgentDetail(
        host: PairedHostProfile,
        sessionId: String,
        limit: Int = 14
    ) async throws -> AgentDetailPayload {
        let prefixedId = sessionId.hasPrefix("orca_session_id:") ? sessionId : "orca_session_id:\(sessionId)"
        let boundedLimit = max(1, min(limit, 30))

        return try await executeReadWithFailover(for: host) { rpc, _, retryInPlace in
            async let readResult: Result<JSONValue, Error> = {
                do {
                    return .success(try await rpc.call(
                        method: "agent.read",
                        params: [
                            "id": .string(prefixedId),
                            "limit": .int(Int64(boundedLimit))
                        ],
                        retryOnReconnect: retryInPlace
                    ))
                } catch {
                    return .failure(error)
                }
            }()
            async let historyResult: Result<JSONValue, Error> = {
                do {
                    return .success(try await rpc.call(
                        method: "agentSession.history",
                        params: [
                            "sessionId": .string(sessionId),
                            "direction": .string("tail"),
                            "limit": .int(20)
                        ],
                        retryOnReconnect: retryInPlace
                    ))
                } catch {
                    return .failure(error)
                }
            }()

            let readOutcome = await readResult
            let historyOutcome = await historyResult

            let rawRead = try? readOutcome.get()
            let rawHistory = try? historyOutcome.get()

            if rawRead == nil && rawHistory == nil {
                if case .failure(let err) = readOutcome { throw err }
                if case .failure(let err) = historyOutcome { throw err }
            }

            let (entriesFromRead, stateFromRead) = Self.parseAgentRead(rawRead)
            let (fence, working, prompts, entriesFromHistory) = Self.parseStructuredHistory(
                rawHistory,
                hostId: host.id,
                sessionId: sessionId
            )

            let entries = !entriesFromRead.isEmpty ? entriesFromRead : entriesFromHistory
            let finalState: AgentRunState
            if !prompts.isEmpty {
                finalState = .needsInput
            } else if working {
                finalState = .working
            } else {
                finalState = stateFromRead
            }

            return AgentDetailPayload(
                hostId: host.id,
                sessionId: sessionId,
                state: finalState,
                runtimeFence: fence,
                isWorking: working,
                entries: Array(entries.suffix(limit)),
                pendingPrompts: prompts
            )
        }
    }

    /// Builds exact wire params for mobile-native `agentSession.send` including `payloadFingerprint`.
    public static func buildSendMessageParams(
        sessionId: String,
        text: String,
        steerNow: Bool,
        runtimeFence: Int?,
        idempotencyKey: String
    ) -> [String: JSONValue] {
        let body: JSONValue = .object([
            "kind": .string("message"),
            "role": .string("user"),
            "blocks": .array([
                .object([
                    "type": .string("text"),
                    "text": .string(text)
                ])
            ])
        ])

        var fields: [String: JSONValue] = ["body": body]
        if !steerNow {
            fields["delivery"] = .string("queue-if-active")
        }

        let fingerprint = CanonicalJSON.operationFingerprint(
            method: "agentSession.send",
            sessionId: sessionId,
            fields: fields
        )

        let envelope: JSONValue = .object([
            "sessionId": .string(sessionId),
            "clientOperationId": .string(idempotencyKey),
            "expectedRuntimeFence": runtimeFence.map { .int(Int64($0)) } ?? .null,
            "payloadFingerprint": .string(fingerprint)
        ])

        var params = fields
        params["envelope"] = envelope
        return params
    }

    /// Sends a message or voice reply to a chat agent via mobile-native `agentSession.send`
    /// (with idempotency deduplication and no duplicate write retries).
    public func sendMessage(
        host: PairedHostProfile,
        sessionId: String,
        text: String,
        steerNow: Bool,
        runtimeFence: Int? = nil,
        idempotencyKey: String
    ) async throws {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            throw OrcaRPCError.rpcFailure(code: "empty_message", message: "消息不能为空")
        }
        if isDuplicateKey(idempotencyKey) {
            return
        }
        let rpc = try await ensureClient(for: host)
        let params = Self.buildSendMessageParams(
            sessionId: sessionId,
            text: cleaned,
            steerNow: steerNow,
            runtimeFence: runtimeFence,
            idempotencyKey: idempotencyKey
        )
        _ = try await rpc.call(method: "agentSession.send", params: params, retryOnReconnect: false)
        recordKey(idempotencyKey)
    }

    /// Answers a pending permission approval or AskUserQuestion bound to `(sessionId, itemId, revision)`.
    public func respondToPrompt(
        host: PairedHostProfile,
        sessionId: String,
        itemId: String,
        expectedRevision: Int,
        runtimeFence: Int?,
        promptKind: PendingPrompt.PromptKind,
        optionId: String,
        feedback: String?,
        idempotencyKey: String
    ) async throws {
        if isDuplicateKey(idempotencyKey) {
            return
        }
        let rpc = try await ensureClient(for: host)

        var fields: [String: JSONValue] = [
            "itemId": .string(itemId),
            "expectedRevision": .int(Int64(expectedRevision)),
            "optionId": .string(optionId)
        ]
        if let feedback, !feedback.isEmpty {
            fields["feedback"] = .string(feedback)
        }

        let fingerprint = CanonicalJSON.operationFingerprint(
            method: "agentSession.respondTo:\(promptKind.rawValue)",
            sessionId: sessionId,
            fields: fields
        )

        let envelope: JSONValue = .object([
            "sessionId": .string(sessionId),
            "clientOperationId": .string(idempotencyKey),
            "expectedRuntimeFence": runtimeFence.map { .int(Int64($0)) } ?? .null,
            "payloadFingerprint": .string(fingerprint)
        ])

        var params = fields
        params["envelope"] = envelope

        let rpcMethod = promptKind == .approval
            ? "agentSession.respondToApproval"
            : "agentSession.respondToQuestion"
        _ = try await rpc.call(method: rpcMethod, params: params, retryOnReconnect: false)
        recordKey(idempotencyKey)
    }

    /// Cancels/interrupts the active turn of a structured chat agent.
    public func cancelAgent(
        host: PairedHostProfile,
        sessionId: String,
        runtimeFence: Int?,
        idempotencyKey: String
    ) async throws {
        if isDuplicateKey(idempotencyKey) {
            return
        }
        let rpc = try await ensureClient(for: host)
        let fingerprint = CanonicalJSON.operationFingerprint(
            method: "agentSession.cancel",
            sessionId: sessionId,
            fields: [:]
        )
        let envelope: JSONValue = .object([
            "sessionId": .string(sessionId),
            "clientOperationId": .string(idempotencyKey),
            "expectedRuntimeFence": runtimeFence.map { .int(Int64($0)) } ?? .null,
            "payloadFingerprint": .string(fingerprint)
        ])
        _ = try await rpc.call(
            method: "agentSession.cancel",
            params: ["envelope": envelope],
            retryOnReconnect: false
        )
        recordKey(idempotencyKey)
    }

    // MARK: - Dual-Transport Connection, Failover & Relay Provisioning

    /// Runs a read-only RPC block and, when a transport error occurs (e.g. Wi-Fi -> 5G switch
    /// killing an existing `.direct` socket), fails over once to the alternate transport path.
    private func executeReadWithFailover<T: Sendable>(
        for profile: PairedHostProfile,
        _ body: (OrcaRPCClient, ActiveTransportKind?, Bool) async throws -> T
    ) async throws -> T {
        let firstRpc = try await ensureClient(for: profile)
        let firstTransport = activeTransportKind
        let alternatePreferRelay = Self.failoverPreferRelay(after: firstTransport, profile: profile)
        // When an alternate transport is available, skip dead-path in-place reconnect so
        // Wi-Fi -> 5G switches fail over immediately instead of waiting on a dead LAN socket.
        let retryInPlaceOnFirstAttempt = (alternatePreferRelay == nil)

        do {
            return try await body(firstRpc, firstTransport, retryInPlaceOnFirstAttempt)
        } catch {
            guard Self.shouldFailoverRead(after: error),
                  let nextPreferRelay = alternatePreferRelay else {
                throw error
            }
            await disconnect()
            let fallbackRpc = try await ensureClient(for: profile, overridePreferRelay: nextPreferRelay)
            let fallbackTransport = activeTransportKind
            return try await body(fallbackRpc, fallbackTransport, true)
        }
    }

    public static func shouldFailoverRead(after error: Error) -> Bool {
        guard let rpcErr = error as? OrcaRPCError else { return false }
        switch rpcErr {
        case .connectionClosed, .handshakeTimeout, .requestTimeout, .notConnected:
            return true
        case .relayRejected(let code, _):
            return code != 4401
        case .authenticationRejected, .rpcFailure, .invalidEndpoint, .invalidResponse:
            return false
        }
    }

    public static func failoverPreferRelay(
        after failedTransport: ActiveTransportKind?,
        profile: PairedHostProfile,
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) -> Bool? {
        switch failedTransport {
        case .direct:
            guard let relay = profile.relay, !relay.isExpired(nowMs: nowMs) else { return nil }
            return true
        case .relay:
            let hasDirect = !deduplicatedDirectEndpoints(
                primary: profile.endpoint,
                extras: profile.directEndpoints
            ).isEmpty
            return hasDirect ? false : nil
        case nil:
            return nil
        }
    }

    private func ensureClient(
        for profile: PairedHostProfile,
        overridePreferRelay: Bool? = nil
    ) async throws -> OrcaRPCClient {
        if overridePreferRelay == nil,
           activeProfileId == profile.id,
           let existing = client,
           await existing.connected {
            return existing
        }

        if overridePreferRelay == nil,
           let inFlight = ensuringTask,
           inFlight.hostId == profile.id {
            return try await inFlight.task.value
        }

        await disconnect()

        ensureGeneration &+= 1
        let gen = ensureGeneration
        let task = Task {
            try await self.performEnsureClient(
                for: profile,
                overridePreferRelay: overridePreferRelay,
                generation: gen
            )
        }
        ensuringTask = (hostId: profile.id, generation: gen, task: task)
        defer {
            if ensuringTask?.generation == gen {
                ensuringTask = nil
            }
        }
        return try await task.value
    }

    private func performEnsureClient(
        for profile: PairedHostProfile,
        overridePreferRelay: Bool?,
        generation: UInt64
    ) async throws -> OrcaRPCClient {
        let hasUsableRelay = profile.relay.map { !$0.isExpired() } ?? false
        let shouldPreferRelay = overridePreferRelay ?? profile.preferRelay
        let chosenClient: OrcaRPCClient
        let chosenTransport: ActiveTransportKind
        var updatedRelay: StoredRelayConfig? = profile.relay

        if shouldPreferRelay && hasUsableRelay, let relayConfig = profile.relay {
            do {
                let (relayClient, resolvedRelay) = try await connectViaRelayResume(
                    profile: profile,
                    relay: relayConfig,
                    timeoutSeconds: 8.0
                )
                chosenClient = relayClient
                chosenTransport = .relay
                updatedRelay = resolvedRelay
            } catch let err as OrcaRPCError {
                if case .authenticationRejected = err {
                    throw err
                }
                chosenClient = try await connectViaDirectEndpoints(profile: profile, timeoutSeconds: 2.5)
                chosenTransport = .direct
            } catch {
                chosenClient = try await connectViaDirectEndpoints(profile: profile, timeoutSeconds: 2.5)
                chosenTransport = .direct
            }
        } else {
            do {
                chosenClient = try await connectViaDirectEndpoints(profile: profile, timeoutSeconds: 2.5)
                chosenTransport = .direct
            } catch let directErr {
                if let rpcErr = directErr as? OrcaRPCError, case .authenticationRejected = rpcErr {
                    throw rpcErr
                }
                guard hasUsableRelay, let relayConfig = profile.relay else {
                    throw directErr
                }
                let (relayClient, resolvedRelay) = try await connectViaRelayResume(
                    profile: profile,
                    relay: relayConfig,
                    timeoutSeconds: 8.0
                )
                chosenClient = relayClient
                chosenTransport = .relay
                updatedRelay = resolvedRelay
            }
        }

        guard self.ensureGeneration == generation, !Task.isCancelled else {
            await chosenClient.disconnect()
            throw OrcaRPCError.connectionClosed("superseded")
        }

        self.client = chosenClient
        self.activeProfileId = profile.id
        self.activeTransportKind = chosenTransport

        emitConnectionUpdate(HostConnectionUpdate(
            hostId: profile.id,
            transportKind: chosenTransport,
            directEndpoints: nil,
            relay: updatedRelay,
            preferRelay: chosenTransport == .relay
        ))

        if chosenTransport == .relay, let relayForConfirm = updatedRelay {
            let hostId = profile.id
            Task { [weak self] in
                await self?.confirmAndMaybeRotateRelay(using: chosenClient, hostId: hostId, relay: relayForConfirm)
            }
        } else if chosenTransport == .direct && profile.relay == nil && !autoProvisionAttemptedHostIds.contains(profile.id) {
            autoProvisionAttemptedHostIds.insert(profile.id)
            let hostId = profile.id
            Task { [weak self] in
                await self?.bestEffortRefreshEndpointsAndProvisionRelay(using: chosenClient, hostId: hostId)
            }
        }

        return chosenClient
    }

    private func connectOfferProbe(_ offer: PairingOffer) async throws -> (OrcaRPCClient, ActiveTransportKind) {
        let directProbe = OrcaRPCClient(
            target: .direct(endpoint: offer.endpoint),
            deviceToken: offer.deviceToken,
            serverPublicKeyB64: offer.publicKeyB64
        )
        do {
            try await directProbe.connect(timeoutSeconds: 3.5)
            return (directProbe, .direct)
        } catch let directErr {
            await directProbe.disconnect()
            if let rpcErr = directErr as? OrcaRPCError, case .authenticationRejected = rpcErr {
                throw rpcErr
            }
            guard let relayOffer = offer.relay, !relayOffer.isExpired() else {
                throw directErr
            }

            let relayClient = try await connectRelayInvite(
                offer: offer,
                relay: relayOffer,
                timeoutSeconds: 8.0
            )
            return (relayClient, .relay)
        }
    }

    private func connectRelayInvite(
        offer: PairingOffer,
        relay: PairingRelayOffer,
        timeoutSeconds: TimeInterval
    ) async throws -> OrcaRPCClient {
        let initial = OrcaRPCClient(
            target: .relay(
                cellUrl: relay.cellUrl,
                directorUrl: relay.directorUrl,
                relayHostId: relay.relayHostId,
                credential: relay.inviteToken,
                expectedKind: .invite
            ),
            deviceToken: offer.deviceToken,
            serverPublicKeyB64: offer.publicKeyB64
        )
        do {
            try await initial.connect(timeoutSeconds: timeoutSeconds)
            return initial
        } catch let rpcErr as OrcaRPCError where rpcErr.isRelayMovableRejection {
            await initial.disconnect()
            let moved = try await OrcaRPCClient.resolveRelayDirector(
                directorUrl: relay.directorUrl,
                relayHostId: relay.relayHostId,
                credential: relay.inviteToken,
                currentEpoch: relay.assignmentEpoch,
                timeoutSeconds: 6.0
            )
            let retried = OrcaRPCClient(
                target: .relay(
                    cellUrl: moved.cellUrl,
                    directorUrl: relay.directorUrl,
                    relayHostId: relay.relayHostId,
                    credential: relay.inviteToken,
                    expectedKind: .invite
                ),
                deviceToken: offer.deviceToken,
                serverPublicKeyB64: offer.publicKeyB64
            )
            do {
                try await retried.connect(timeoutSeconds: timeoutSeconds)
                return retried
            } catch {
                await retried.disconnect()
                throw error
            }
        } catch {
            await initial.disconnect()
            throw error
        }
    }

    private func connectViaDirectEndpoints(
        profile: PairedHostProfile,
        timeoutSeconds: TimeInterval
    ) async throws -> OrcaRPCClient {
        let endpoints = Self.deduplicatedDirectEndpoints(primary: profile.endpoint, extras: profile.directEndpoints)
        var lastError: Error = OrcaRPCError.handshakeTimeout

        for endpoint in endpoints {
            let candidate = OrcaRPCClient(
                target: .direct(endpoint: endpoint),
                deviceToken: profile.deviceToken,
                serverPublicKeyB64: profile.publicKeyB64
            )
            do {
                try await candidate.connect(timeoutSeconds: timeoutSeconds)
                return candidate
            } catch let rpcErr as OrcaRPCError {
                await candidate.disconnect()
                if case .authenticationRejected = rpcErr {
                    throw rpcErr
                }
                lastError = rpcErr
            } catch {
                await candidate.disconnect()
                lastError = error
            }
        }

        throw lastError
    }

    private func connectViaRelayResume(
        profile: PairedHostProfile,
        relay: StoredRelayConfig,
        timeoutSeconds: TimeInterval
    ) async throws -> (OrcaRPCClient, StoredRelayConfig) {
        var activeRelay = relay
        let initial = OrcaRPCClient(
            target: .relay(
                cellUrl: activeRelay.cellUrl,
                directorUrl: activeRelay.directorUrl,
                relayHostId: activeRelay.relayHostId,
                credential: activeRelay.resumeToken,
                expectedKind: .resume
            ),
            deviceToken: profile.deviceToken,
            serverPublicKeyB64: profile.publicKeyB64
        )

        do {
            try await initial.connect(timeoutSeconds: timeoutSeconds)
            return (initial, activeRelay)
        } catch let rpcErr as OrcaRPCError where rpcErr.isRelayMovableRejection {
            await initial.disconnect()
            let moved = try await OrcaRPCClient.resolveRelayDirector(
                directorUrl: activeRelay.directorUrl,
                relayHostId: activeRelay.relayHostId,
                credential: activeRelay.resumeToken,
                currentEpoch: activeRelay.assignmentEpoch,
                timeoutSeconds: 6.0
            )
            activeRelay.cellUrl = moved.cellUrl
            activeRelay.assignmentEpoch = moved.assignmentEpoch

            let retried = OrcaRPCClient(
                target: .relay(
                    cellUrl: activeRelay.cellUrl,
                    directorUrl: activeRelay.directorUrl,
                    relayHostId: activeRelay.relayHostId,
                    credential: activeRelay.resumeToken,
                    expectedKind: .resume
                ),
                deviceToken: profile.deviceToken,
                serverPublicKeyB64: profile.publicKeyB64
            )
            do {
                try await retried.connect(timeoutSeconds: timeoutSeconds)
                return (retried, activeRelay)
            } catch {
                await retried.disconnect()
                throw error
            }
        } catch {
            await initial.disconnect()
            throw error
        }
    }

    private func fetchDirectEndpoints(using rpc: OrcaRPCClient) async throws -> [String] {
        let res = try await rpc.call(method: "pairing.getDirectEndpoints", params: [:], timeoutSeconds: 5.0)
        return res["endpoints"]?.arrayValue?.compactMap(\.stringValue).filter { !$0.isEmpty } ?? []
    }

    private func provisionRelayCredential(
        using rpc: OrcaRPCClient,
        expectedCurrentHash: String?
    ) async throws -> StoredRelayConfig? {
        let minted = RelayCredential.mintResumeCredential()
        var provisionParams: [String: JSONValue] = [
            "reqId": .string(minted.reqId),
            "newResumeTokenHash": .string(minted.hash)
        ]
        if let expectedCurrentHash {
            provisionParams["expectedCurrentHash"] = .string(expectedCurrentHash)
        }

        _ = try await rpc.call(
            method: "pairing.provisionRelay",
            params: provisionParams,
            timeoutSeconds: 8.0,
            retryOnReconnect: false
        )

        let endpointsRes = try await rpc.call(
            method: "pairing.getEndpoints",
            params: ["installReqId": .string(minted.reqId)],
            timeoutSeconds: 6.0,
            retryOnReconnect: false
        )

        guard let installStatus = endpointsRes["installStatus"],
              installStatus["state"]?.stringValue == "committed",
              let result = installStatus["result"],
              let relayObj = endpointsRes["relay"],
              let directorUrl = relayObj["directorUrl"]?.stringValue,
              let cellUrl = relayObj["cellUrl"]?.stringValue,
              let relayHostId = relayObj["relayHostId"]?.stringValue,
              RelayCredential.canonicalHTTPSOrigin(directorUrl) != nil,
              RelayCredential.canonicalHTTPSOrigin(cellUrl) != nil,
              RelayCredential.isValidBase64URL(relayHostId, expectedLength: RelayCredential.relayHostIdLength),
              let assignmentEpoch = relayObj["assignmentEpoch"]?.intValue,
              let currentVersion = result["currentVersion"]?.intValue,
              let resumeExpiresAtMs = result["resumeExpiresAt"]?.int64Value else {
            return nil
        }

        return StoredRelayConfig(
            directorUrl: directorUrl,
            cellUrl: cellUrl,
            assignmentEpoch: assignmentEpoch,
            relayHostId: relayHostId,
            resumeToken: minted.token,
            resumeTokenHash: minted.hash,
            resumeVersion: currentVersion,
            resumeExpiresAtMs: resumeExpiresAtMs
        )
    }

    private func confirmAndMaybeRotateRelay(
        using rpc: OrcaRPCClient,
        hostId: String,
        relay: StoredRelayConfig
    ) async {
        let now = Date()
        if let last = lastRelayConfirmAt[hostId], now.timeIntervalSince(last) < 300 {
            return
        }
        lastRelayConfirmAt[hostId] = now

        var current = relay
        let confirmReqId = RelayCredential.makeRequestId(prefix: "confirm")
        if let res = try? await rpc.call(
            method: "pairing.getEndpoints",
            params: ["resumeConfirmReqId": .string(confirmReqId)],
            timeoutSeconds: 6.0,
            retryOnReconnect: false
        ) {
            if let relayObj = res["relay"] {
                if let d = relayObj["directorUrl"]?.stringValue, RelayCredential.canonicalHTTPSOrigin(d) != nil {
                    current.directorUrl = d
                }
                if let c = relayObj["cellUrl"]?.stringValue, RelayCredential.canonicalHTTPSOrigin(c) != nil {
                    current.cellUrl = c
                }
                if let epoch = relayObj["assignmentEpoch"]?.intValue {
                    current.assignmentEpoch = epoch
                }
            }
            if let confirm = res["resumeConfirmation"] {
                if let ver = confirm["currentVersion"]?.intValue {
                    current.resumeVersion = ver
                }
                if let expires = confirm["resumeExpiresAt"]?.int64Value {
                    current.resumeExpiresAtMs = expires
                }
            }
            if current != relay {
                emitConnectionUpdate(HostConnectionUpdate(
                    hostId: hostId,
                    transportKind: .relay,
                    directEndpoints: nil,
                    relay: current,
                    preferRelay: true
                ))
            }
        }

        // Rotate resume credential if within 7 days of expiry
        if current.needsRotation() {
            if let rotated = try? await provisionRelayCredential(
                using: rpc,
                expectedCurrentHash: current.resumeTokenHash
            ) {
                emitConnectionUpdate(HostConnectionUpdate(
                    hostId: hostId,
                    transportKind: .relay,
                    directEndpoints: nil,
                    relay: rotated,
                    preferRelay: true
                ))
            }
        }
    }

    private func bestEffortRefreshEndpointsAndProvisionRelay(
        using rpc: OrcaRPCClient,
        hostId: String
    ) async {
        let endpoints = try? await fetchDirectEndpoints(using: rpc)
        let provisioned = try? await provisionRelayCredential(using: rpc, expectedCurrentHash: nil)
        guard (endpoints?.isEmpty == false) || provisioned != nil else { return }
        emitConnectionUpdate(HostConnectionUpdate(
            hostId: hostId,
            transportKind: .direct,
            directEndpoints: endpoints,
            relay: provisioned,
            preferRelay: false
        ))
    }

    private func emitConnectionUpdate(_ update: HostConnectionUpdate) {
        onConnectionUpdate?(update)
    }

    public static func deduplicatedDirectEndpoints(primary: String, extras: [String]) -> [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        for candidate in [primary] + extras {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !seen.contains(trimmed) else { continue }
            seen.insert(trimmed)
            ordered.append(trimmed)
        }
        return ordered
    }

    private func fetchHostStatus(using rpc: OrcaRPCClient, fallbackName: String) async throws -> HostStatusInfo {
        let res = try await rpc.call(method: "status.get", params: nil)
        let runtimeId = res["runtimeId"]?.stringValue ?? UUID().uuidString
        let machineName = res["machineName"]?.stringValue
            ?? res["hostMachine"]?["model"]?.stringValue
            ?? fallbackName
        let appVersion = res["appVersion"]?.stringValue
        let model = res["hostMachine"]?["model"]?.stringValue
        return HostStatusInfo(
            runtimeId: runtimeId,
            machineName: machineName,
            appVersion: appVersion,
            machineModel: model
        )
    }

    private func isDuplicateKey(_ key: String) -> Bool {
        pruneOldKeys()
        return handledIdempotencyKeys[key] != nil
    }

    private func recordKey(_ key: String) {
        pruneOldKeys()
        handledIdempotencyKeys[key] = Date()
    }

    private func pruneOldKeys() {
        let cutoff = Date().addingTimeInterval(-300)
        handledIdempotencyKeys = handledIdempotencyKeys.filter { $0.value > cutoff }
    }

    // MARK: - Response Parsers

    public static func parseAgents(from json: JSONValue, hostId: String) -> [AgentSummary] {
        guard let list = json["agents"]?.arrayValue else { return [] }
        return list.compactMap { item -> AgentSummary? in
            guard let sessionId = item["orcaSessionId"]?.stringValue, !sessionId.isEmpty else {
                return nil
            }
            let engine = item["agent"]?.stringValue ?? "agent"
            let kind = item["kind"]?.stringValue ?? "chat"
            let state = AgentRunState.from(
                rawState: item["state"]?.stringValue,
                mainAgentState: item["mainAgentState"]?.stringValue
            )
            let repo = item["repo"]?.stringValue ?? ""
            let workspace = item["workspace"]?.stringValue ?? ""
            let rawTitle = item["title"]?.stringValue ?? ""
            let title = rawTitle.isEmpty ? (workspace.isEmpty ? repo : workspace) : rawTitle
            let summary = item["lastAssistantMessage"]?.stringValue ?? ""
            let updatedAt = item["updatedAt"]?.int64Value ?? 0
            let worktreeId = item["worktreeId"]?.stringValue
            return AgentSummary(
                id: sessionId,
                hostId: hostId,
                agentEngine: engine,
                kind: kind,
                state: state,
                title: title,
                repo: repo,
                workspace: workspace,
                lastSummary: summary,
                updatedAtMs: updatedAt,
                worktreeId: worktreeId
            )
        }
    }

    public static func parseWorktrees(from json: JSONValue?, hostId: String) -> [WorkspaceSummary] {
        guard let list = json?["worktrees"]?.arrayValue else { return [] }
        return list.compactMap { item -> WorkspaceSummary? in
            if item["isArchived"]?.boolValue == true {
                return nil
            }
            guard let worktreeId = item["worktreeId"]?.stringValue, !worktreeId.isEmpty else {
                return nil
            }
            let repo = item["repo"]?.stringValue ?? ""
            let branch = WorkspaceSummary.cleanBranchName(item["branch"]?.stringValue ?? "")
            let rawDisplay = item["displayName"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let displayName = !rawDisplay.isEmpty ? rawDisplay : (!branch.isEmpty ? branch : repo)
            let workspaceKind = item["workspaceKind"]?.stringValue ?? "git"
            let workspaceStatus = item["workspaceStatus"]?.stringValue ?? ""
            let unread = item["unread"]?.boolValue ?? false
            let isPinned = item["isPinned"]?.boolValue ?? false
            let rawComment = item["comment"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            let comment = (rawComment?.isEmpty == false) ? rawComment : nil
            let isBotHome = item["botHome"]?.boolValue ?? false

            let rawAgents = item["agents"]?.arrayValue ?? []
            var agentIds: [String] = []
            var workingCount = 0
            var attentionCount = 0
            var hasNeedsInput = false
            var hasFailed = false
            var bestChildState: AgentRunState?
            var latestAgentUpdatedAt: Int64 = 0
            var topSummaryCandidate: (priority: Int, updatedAt: Int64, text: String)?

            for agentObj in rawAgents {
                if let sid = agentObj["orcaSessionId"]?.stringValue, !sid.isEmpty {
                    agentIds.append(sid)
                }
                let childState = AgentRunState.from(
                    rawState: agentObj["state"]?.stringValue,
                    mainAgentState: agentObj["mainAgent"]?["state"]?.stringValue
                )
                if childState == .needsInput {
                    attentionCount += 1
                    hasNeedsInput = true
                } else if childState == .failed {
                    attentionCount += 1
                    hasFailed = true
                } else if childState == .working {
                    workingCount += 1
                }
                if let existing = bestChildState {
                    if childState.sortRank < existing.sortRank {
                        bestChildState = childState
                    }
                } else if childState != .unknown {
                    bestChildState = childState
                }

                let aUpdated = agentObj["updatedAt"]?.int64Value ?? 0
                if aUpdated > latestAgentUpdatedAt {
                    latestAgentUpdatedAt = aUpdated
                }

                let msg = agentObj["lastAssistantMessage"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let titleText = [
                    agentObj["conversationName"]?.stringValue,
                    agentObj["displayName"]?.stringValue,
                    agentObj["taskTitle"]?.stringValue,
                    agentObj["prompt"]?.stringValue
                ].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty } ?? ""

                let chosenText = !msg.isEmpty ? msg : titleText
                let prio = !msg.isEmpty ? 2 : (!titleText.isEmpty ? 1 : 0)
                if !chosenText.isEmpty {
                    if let cur = topSummaryCandidate {
                        if prio > cur.priority || (prio == cur.priority && aUpdated > cur.updatedAt) {
                            topSummaryCandidate = (prio, aUpdated, chosenText)
                        }
                    } else {
                        topSummaryCandidate = (prio, aUpdated, chosenText)
                    }
                }
            }

            let rawStatus = (item["status"]?.stringValue ?? "").lowercased()
            let sidebarStatus = (item["sidebarStatus"]?.stringValue ?? "").lowercased()
            let synthesizedState: AgentRunState
            if hasNeedsInput {
                synthesizedState = .needsInput
            } else if hasFailed {
                synthesizedState = .failed
            } else if workingCount > 0 || rawStatus == "working" || sidebarStatus == "working" {
                synthesizedState = .working
            } else if sidebarStatus == "done" || workspaceStatus.lowercased() == "completed" {
                synthesizedState = .done
            } else if let bestChildState {
                synthesizedState = bestChildState
            } else {
                synthesizedState = .idle
            }

            let fallbackSummary = [
                item["preview"]?.stringValue,
                comment,
                branch
            ].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty } ?? ""

            let topSummary = WatchSnapshot.stripMarkdownAndClip(
                topSummaryCandidate?.text ?? fallbackSummary,
                maxChars: 110
            )

            let lastActivity = max(
                item["lastActivityAt"]?.int64Value ?? 0,
                max(item["lastOutputAt"]?.int64Value ?? 0, latestAgentUpdatedAt)
            )

            return WorkspaceSummary(
                id: worktreeId,
                hostId: hostId,
                repo: repo,
                displayName: displayName,
                branch: branch,
                workspaceKind: workspaceKind,
                workspaceStatus: workspaceStatus,
                state: synthesizedState,
                unread: unread,
                isPinned: isPinned,
                comment: comment,
                agentCount: rawAgents.count,
                workingAgentCount: workingCount,
                attentionAgentCount: attentionCount,
                agentIds: agentIds,
                topSummary: topSummary,
                lastActivityAtMs: lastActivity,
                isBotHome: isBotHome
            )
        }
    }

    public static func parseBots(
        botsList: JSONValue?,
        roster: JSONValue?,
        hostId: String,
        agents: [AgentSummary] = [],
        rawWorktrees: JSONValue? = nil
    ) -> [BotSummary] {
        let listItems = botsList?["bots"]?.arrayValue ?? []
        let rosterItems = roster?["bots"]?.arrayValue ?? []
        guard !listItems.isEmpty || !rosterItems.isEmpty else { return [] }

        var rosterById: [String: JSONValue] = [:]
        for item in rosterItems {
            if let id = item["id"]?.stringValue, !id.isEmpty {
                rosterById[id] = item
            }
        }

        let needsYouMap = botsList?["needsYou"]?.objectValue ?? [:]
        let askBotIds = Set(botsList?["pairedServerAskBotIds"]?.arrayValue?.compactMap(\.stringValue) ?? [])

        let workingSessionIds = Set(
            agents.filter { $0.effectiveState == .working }.map(\.id)
        )

        var workingBotIdentifiers = Set<String>()
        if let rawWts = rawWorktrees?["worktrees"]?.arrayValue {
            for wt in rawWts {
                guard let botRef = wt["bot"]?.stringValue, !botRef.isEmpty else { continue }
                let wtWorking = (wt["status"]?.stringValue?.lowercased() == "working")
                    || (wt["sidebarStatus"]?.stringValue?.lowercased() == "working")
                    || (wt["agents"]?.arrayValue?.contains(where: { a in
                        AgentRunState.from(
                            rawState: a["state"]?.stringValue,
                            mainAgentState: a["mainAgent"]?["state"]?.stringValue
                        ) == .working
                    }) ?? false)
                if wtWorking {
                    workingBotIdentifiers.insert(botRef)
                }
            }
        }

        func extractNeedsYouCount(for botId: String) -> Int {
            var count = 0
            if let val = needsYouMap[botId] {
                switch val {
                case .int(let n):
                    count = Int(n)
                case .double(let d):
                    count = Int(d)
                case .array(let arr):
                    count = arr.count
                case .object(let obj):
                    if let c = obj["count"]?.intValue {
                        count = c
                    } else if let items = obj["items"]?.arrayValue {
                        count = items.count
                    } else if !obj.isEmpty {
                        count = 1
                    }
                case .bool(let b):
                    count = b ? 1 : 0
                case .string(let s):
                    count = s.isEmpty ? 0 : 1
                case .null:
                    count = 0
                }
            }
            if count == 0 && askBotIds.contains(botId) {
                count = 1
            }
            return max(0, count)
        }

        if !listItems.isEmpty {
            return listItems.compactMap { item -> BotSummary? in
                guard let id = item["id"]?.stringValue, !id.isEmpty else { return nil }
                let rosterEntry = rosterById[id]
                let name = item["name"]?.stringValue ?? rosterEntry?["name"]?.stringValue ?? id
                let agent = item["agent"]?.stringValue ?? rosterEntry?["agent"]?.stringValue ?? "agent"
                let model = item["launch"]?["model"]?.stringValue
                let avatarColor = item["avatarColor"]?.stringValue
                let paused = item["paused"]?.boolValue ?? rosterEntry?["paused"]?.boolValue ?? false
                let chatSessionId = item["chatSessionId"]?.stringValue
                let updatedAt = item["updatedAt"]?.int64Value ?? item["createdAt"]?.int64Value ?? 0
                let specialty = WatchSnapshot.stripMarkdownAndClip(
                    rosterEntry?["specialty"]?.stringValue ?? "",
                    maxChars: 120
                )
                let chatCount = rosterEntry?["chats"]?["count"]?.intValue
                    ?? ((chatSessionId?.isEmpty == false) ? 1 : 0)
                let needsYouCount = extractNeedsYouCount(for: id)

                let isRunning = (chatSessionId.map { workingSessionIds.contains($0) } ?? false)
                    || workingBotIdentifiers.contains(id)
                    || workingBotIdentifiers.contains(name)

                let state: AgentRunState
                if needsYouCount > 0 {
                    state = .needsInput
                } else if isRunning {
                    state = .working
                } else if paused {
                    state = .stopped
                } else {
                    state = .idle
                }

                return BotSummary(
                    id: id,
                    hostId: hostId,
                    name: name,
                    agent: agent,
                    model: model,
                    avatarColor: avatarColor,
                    paused: paused,
                    state: state,
                    needsYouCount: needsYouCount,
                    chatCount: chatCount,
                    chatSessionId: chatSessionId,
                    specialty: specialty,
                    updatedAtMs: updatedAt
                )
            }
        }

        // Fallback if only bots.roster succeeded
        return rosterItems.compactMap { item -> BotSummary? in
            guard let id = item["id"]?.stringValue, !id.isEmpty else { return nil }
            let name = item["name"]?.stringValue ?? id
            let agent = item["agent"]?.stringValue ?? "agent"
            let paused = item["paused"]?.boolValue ?? false
            let specialty = WatchSnapshot.stripMarkdownAndClip(item["specialty"]?.stringValue ?? "", maxChars: 120)
            let chatCount = item["chats"]?["count"]?.intValue ?? 0
            return BotSummary(
                id: id,
                hostId: hostId,
                name: name,
                agent: agent,
                paused: paused,
                state: paused ? .stopped : .idle,
                chatCount: chatCount,
                specialty: specialty
            )
        }
    }

    public static func parseBotChats(_ json: JSONValue?, limit: Int = 12) -> [BotChatSummary] {
        guard let list = json?["chats"]?.arrayValue else { return [] }
        let parsed = list.compactMap { item -> BotChatSummary? in
            guard let id = item["id"]?.stringValue, !id.isEmpty else { return nil }
            let isHome = item["home"]?.boolValue ?? false
            let rawTitle = item["title"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let title = rawTitle.isEmpty ? (isHome ? "Home" : "对话") : WatchSnapshot.clip(rawTitle, maxChars: 48)
            let lastActivity = item["lastActivityAt"]?.int64Value ?? 0
            let lastAsked = item["lastAsked"]?.stringValue.flatMap { raw -> String? in
                let c = WatchSnapshot.stripMarkdownAndClip(raw, maxChars: 90)
                return c.isEmpty ? nil : c
            }
            let lastSaid = item["lastSaid"]?.stringValue.flatMap { raw -> String? in
                let c = WatchSnapshot.stripMarkdownAndClip(raw, maxChars: 110)
                return c.isEmpty ? nil : c
            }
            let isClosed = item["closed"]?.boolValue ?? false
            return BotChatSummary(
                id: id,
                title: title,
                lastActivityAtMs: lastActivity,
                lastAsked: lastAsked,
                lastSaid: lastSaid,
                isHome: isHome,
                isClosed: isClosed
            )
        }
        let sorted = parsed.sorted { lhs, rhs in
            if lhs.isHome != rhs.isHome { return lhs.isHome }
            if lhs.isClosed != rhs.isClosed { return !lhs.isClosed }
            return lhs.lastActivityAtMs > rhs.lastActivityAtMs
        }
        return Array(sorted.prefix(max(1, limit)))
    }

    public static func parseBotActivities(_ json: JSONValue?, limit: Int = 10) -> [BotActivityItem] {
        guard let act = json?["activity"] else { return [] }
        var items: [BotActivityItem] = []

        if let inProgress = act["inProgress"]?.arrayValue {
            for (idx, entry) in inProgress.enumerated() {
                let worker = entry["worker"]
                let id = entry["key"]?.stringValue ?? entry["dispatchId"]?.stringValue ?? "ip-\(idx)"
                let title = WatchSnapshot.clip(
                    entry["title"]?.stringValue ?? worker?["title"]?.stringValue ?? "进行中任务",
                    maxChars: 56
                )
                let status = worker?["state"]?.stringValue ?? entry["dot"]?.stringValue ?? "working"
                let summary = (worker?["summary"]?.stringValue ?? worker?["activity"]?.stringValue)
                    .flatMap { raw -> String? in
                        let c = WatchSnapshot.stripMarkdownAndClip(raw, maxChars: 96)
                        return c.isEmpty ? nil : c
                    }
                let sessionId = worker?["chatSessionId"]?.stringValue
                let atMs = entry["at"]?.int64Value ?? worker?["startedAt"]?.int64Value ?? 0
                items.append(BotActivityItem(
                    id: id,
                    title: title,
                    kind: .inProgress,
                    status: status,
                    summary: summary,
                    sessionId: sessionId,
                    atMs: atMs
                ))
            }
        }

        if let completed = act["completed"]?.arrayValue {
            for (idx, entry) in completed.enumerated() {
                let worker = entry["worker"]
                let id = entry["key"]?.stringValue ?? entry["dispatchId"]?.stringValue ?? "done-\(idx)"
                let title = WatchSnapshot.clip(
                    entry["title"]?.stringValue ?? worker?["title"]?.stringValue ?? "已完成任务",
                    maxChars: 56
                )
                let status = entry["dot"]?.stringValue ?? worker?["state"]?.stringValue ?? "completed"
                let summary = worker?["summary"]?.stringValue.flatMap { raw -> String? in
                    let c = WatchSnapshot.stripMarkdownAndClip(raw, maxChars: 96)
                    return c.isEmpty ? nil : c
                }
                let sessionId = worker?["chatSessionId"]?.stringValue
                let atMs = entry["at"]?.int64Value ?? worker?["settledAt"]?.int64Value ?? 0
                items.append(BotActivityItem(
                    id: id,
                    title: title,
                    kind: .completed,
                    status: status,
                    summary: summary,
                    sessionId: sessionId,
                    atMs: atMs
                ))
            }
        }

        if let automations = act["automations"]?.arrayValue {
            for (idx, entry) in automations.enumerated() {
                let auto = entry["automation"]
                let id = entry["key"]?.stringValue ?? auto?["id"]?.stringValue ?? "auto-\(idx)"
                let title = WatchSnapshot.clip(auto?["name"]?.stringValue ?? "定时任务", maxChars: 56)
                let failing = entry["failing"]?.boolValue ?? false
                let enabled = auto?["enabled"]?.boolValue ?? true
                let lastStatus = entry["lastRun"]?["status"]?.stringValue
                let status: String
                if failing {
                    status = "failing"
                } else if !enabled {
                    status = "disabled"
                } else if let lastStatus, !lastStatus.isEmpty {
                    status = lastStatus
                } else {
                    status = "enabled"
                }
                let atMs = entry["lastRun"]?["at"]?.int64Value
                    ?? auto?["updatedAt"]?.int64Value
                    ?? entry["createdAt"]?.int64Value
                    ?? 0
                items.append(BotActivityItem(
                    id: id,
                    title: title,
                    kind: .automation,
                    status: status,
                    summary: nil,
                    sessionId: nil,
                    atMs: atMs
                ))
            }
        }

        // Prioritize inProgress first, then sort remaining by timestamp descending
        let sorted = items.sorted { lhs, rhs in
            let lhsRank = lhs.kind == .inProgress ? 0 : (lhs.kind == .completed ? 1 : 2)
            let rhsRank = rhs.kind == .inProgress ? 0 : (rhs.kind == .completed ? 1 : 2)
            if lhsRank != rhsRank { return lhsRank < rhsRank }
            return lhs.atMs > rhs.atMs
        }
        return Array(sorted.prefix(max(1, limit)))
    }

    public static func parseAgentRead(_ json: JSONValue?) -> ([AgentMessageEntry], AgentRunState) {
        guard let json else { return ([], .unknown) }
        let state = AgentRunState.from(rawState: json["state"]?.stringValue)
        let rawEntries = json["entries"]?.arrayValue ?? []
        var entries: [AgentMessageEntry] = []
        for (idx, item) in rawEntries.enumerated() {
            let kindStr = item["kind"]?.stringValue ?? ""
            if kindStr == "message" {
                let role = item["role"]?.stringValue ?? "assistant"
                let text = WatchSnapshot.clip(item["text"]?.stringValue ?? "", maxChars: 240)
                if !text.isEmpty {
                    entries.append(AgentMessageEntry(
                        id: "r-\(idx)",
                        kind: role == "user" ? .user : .assistant,
                        title: role == "user" ? "你" : nil,
                        text: text
                    ))
                }
            } else if kindStr == "tool" {
                let name = item["name"]?.stringValue ?? "Tool"
                let toolState = item["state"]?.stringValue
                entries.append(AgentMessageEntry(
                    id: "r-\(idx)",
                    kind: .tool,
                    title: name,
                    text: toolState.map { "\(name) · \($0)" } ?? name,
                    state: toolState
                ))
            }
        }
        return (entries, state)
    }

    public static func parseStructuredHistory(
        _ json: JSONValue?,
        hostId: String,
        sessionId: String
    ) -> (fence: Int?, working: Bool, prompts: [PendingPrompt], entries: [AgentMessageEntry]) {
        guard let page = json?["page"] else {
            return (nil, false, [], [])
        }
        let fence = page["fence"]?.intValue
        let working = page["working"]?.boolValue ?? false
        let actionableIds = Set(page["actionablePromptIds"]?.arrayValue?.compactMap(\.stringValue) ?? [])
        let items = page["items"]?.arrayValue ?? []

        var prompts: [PendingPrompt] = []
        var fallbackEntries: [AgentMessageEntry] = []

        for (idx, item) in items.enumerated() {
            guard let itemId = item["itemId"]?.stringValue,
                  let body = item["body"] else { continue }
            let revision = item["revision"]?.intValue ?? 1
            let bodyKind = body["kind"]?.stringValue ?? ""

            if bodyKind == "approval" || bodyKind == "question" {
                let resState = body["resolution"]?["state"]?.stringValue
                let isPending = (resState == "pending") || (resState == nil && actionableIds.contains(itemId))
                if isPending {
                    let rawOptions = body["options"]?.arrayValue ?? []
                    let options = rawOptions.compactMap { opt -> PromptOption? in
                        guard let oid = opt["id"]?.stringValue,
                              let label = opt["label"]?.stringValue else { return nil }
                        return PromptOption(
                            id: oid,
                            label: WatchSnapshot.clip(label, maxChars: 40),
                            description: opt["description"]?.stringValue.map { WatchSnapshot.clip($0, maxChars: 80) },
                            intent: opt["intent"]?.stringValue
                        )
                    }
                    let title = body["title"]?.stringValue
                        ?? body["question"]?.stringValue
                        ?? body["displayName"]?.stringValue
                        ?? "需要确认"
                    let detail = body["description"]?.stringValue
                        ?? body["detail"]?.stringValue
                        ?? body["decisionReason"]?.stringValue
                    prompts.append(PendingPrompt(
                        hostId: hostId,
                        sessionId: sessionId,
                        itemId: itemId,
                        revision: revision,
                        runtimeFence: fence,
                        kind: bodyKind == "approval" ? .approval : .question,
                        title: WatchSnapshot.clip(title, maxChars: 96),
                        detail: detail.map { WatchSnapshot.clip($0, maxChars: 160) },
                        toolName: body["toolName"]?.stringValue,
                        options: options
                    ))
                }
            } else if bodyKind == "message" {
                let role = body["role"]?.stringValue ?? "assistant"
                let rawText: String
                if let blocks = body["blocks"]?.arrayValue {
                    let joined = blocks.compactMap { block -> String? in
                        guard block["type"]?.stringValue == "text",
                              let t = block["text"]?.stringValue,
                              !t.isEmpty else { return nil }
                        return t
                    }.joined(separator: "\n")
                    rawText = joined.isEmpty ? (body["text"]?.stringValue ?? "") : joined
                } else {
                    rawText = body["text"]?.stringValue ?? ""
                }
                let text = WatchSnapshot.clip(rawText, maxChars: 240)
                if !text.isEmpty {
                    fallbackEntries.append(AgentMessageEntry(
                        id: "h-\(idx)-\(itemId)",
                        kind: role == "user" ? .user : .assistant,
                        title: role == "user" ? "你" : nil,
                        text: text
                    ))
                }
            } else if bodyKind == "tool-call" {
                let name = body["name"]?.stringValue ?? "Tool"
                let toolState = body["state"]?.stringValue
                fallbackEntries.append(AgentMessageEntry(
                    id: "h-\(idx)-\(itemId)",
                    kind: .tool,
                    title: name,
                    text: WatchSnapshot.clip(toolState.map { "\(name) · \($0)" } ?? name, maxChars: 120),
                    state: toolState
                ))
            } else if bodyKind == "status" {
                let text = WatchSnapshot.clip(body["text"]?.stringValue ?? "", maxChars: 120)
                if !text.isEmpty {
                    fallbackEntries.append(AgentMessageEntry(
                        id: "h-\(idx)-\(itemId)",
                        kind: .status,
                        text: text
                    ))
                }
            }
        }

        return (fence, working, prompts, fallbackEntries)
    }

    public static func parseUsage(accounts: JSONValue?, stats: JSONValue?) -> UsageSnapshot {
        let providerMeta: [(key: String, label: String)] = [
            ("antigravity", "Antigravity"),
            ("cursor", "Cursor"),
            ("claude", "Claude"),
            ("codex", "Codex"),
            ("gemini", "Gemini"),
            ("copilot", "Copilot"),
            ("deepseek", "DeepSeek"),
            ("kimi", "Kimi"),
            ("minimax", "MiniMax"),
            ("grok", "Grok"),
            ("zcode", "ZCode"),
            ("muse", "Muse"),
            ("opencodeGo", "OpenCode"),
            ("mistralVibe", "Mistral")
        ]

        var providers: [ProviderQuota] = []
        if let rateLimits = accounts?["rateLimits"] {
            for (key, displayName) in providerMeta {
                guard let entry = rateLimits[key], case .object = entry else { continue }
                let status = entry["status"]?.stringValue ?? "unavailable"
                var windows: [QuotaWindow] = []

                if let w = parseWindow(entry["session"], id: "\(key)-5h", defaultLabel: "5h 窗口") {
                    windows.append(w)
                }
                if let w = parseWindow(entry["weekly"], id: "\(key)-weekly", defaultLabel: "周配额") {
                    windows.append(w)
                }
                if let w = parseWindow(entry["monthly"], id: "\(key)-monthly", defaultLabel: "月配额") {
                    windows.append(w)
                }
                if let buckets = entry["buckets"]?.arrayValue, !buckets.isEmpty {
                    // Include distinct sub-buckets (e.g. 3P Models) while skipping buckets that duplicate
                    // an already-parsed session/weekly/monthly window.
                    var existingIds = Set(windows.map(\.id))
                    var addedBuckets = 0
                    for bucket in buckets {
                        guard addedBuckets < 4 else { break }
                        let bid = bucket["id"]?.stringValue ?? UUID().uuidString
                        let bName = bucket["name"]?.stringValue ?? bucket["windowName"]?.stringValue ?? bid
                        let fullId = "\(key)-\(bid)"
                        guard !existingIds.contains(fullId),
                              let pct = bucket["usedPercent"]?.doubleValue else { continue }
                        let candidate = QuotaWindow(
                            id: fullId,
                            label: WatchSnapshot.clip(bName, maxChars: 40),
                            usedPercent: pct,
                            windowMinutes: bucket["windowMinutes"]?.intValue,
                            resetsAtMs: bucket["resetsAt"]?.int64Value,
                            resetDescription: bucket["resetDescription"]?.stringValue
                        )
                        if windows.contains(where: { Self.isDuplicateQuotaWindow(candidate, of: $0) }) {
                            continue
                        }
                        existingIds.insert(fullId)
                        windows.append(candidate)
                        addedBuckets += 1
                    }
                }

                let apiSpend = entry["apiSpend"]
                let todayTokens = apiSpend?["tokens"]?.int64Value
                let todayCost = apiSpend?["costUsd"]?.doubleValue

                let hasSignal = status == "ok" || !windows.isEmpty || (todayTokens ?? 0) > 0 || (todayCost ?? 0) > 0
                if hasSignal {
                    providers.append(ProviderQuota(
                        provider: key,
                        displayName: displayName,
                        status: status,
                        planType: entry["planType"]?.stringValue,
                        windows: windows,
                        todayTokens: todayTokens,
                        todayCostUsd: todayCost,
                        updatedAtMs: entry["updatedAt"]?.int64Value
                    ))
                }
            }
        }

        var statsModel: AgentStatsSummary?
        if let stats, case .object = stats {
            let spawned = stats["totalAgentsSpawned"]?.intValue ?? 0
            let timeMs = stats["totalAgentTimeMs"]?.int64Value ?? 0
            let prs = stats["totalPRsCreated"]?.intValue ?? 0
            if spawned > 0 || timeMs > 0 {
                statsModel = AgentStatsSummary(
                    totalAgentsSpawned: spawned,
                    totalAgentTimeMs: timeMs,
                    totalPRsCreated: prs
                )
            }
        }

        return UsageSnapshot(
            providers: providers,
            stats: statsModel
        )
    }

    private static func isDuplicateQuotaWindow(_ candidate: QuotaWindow, of existing: QuotaWindow) -> Bool {
        guard candidate.windowMinutes == existing.windowMinutes else { return false }
        guard Int(candidate.usedPercent.rounded()) == Int(existing.usedPercent.rounded()) else { return false }
        switch (candidate.resetsAtMs, existing.resetsAtMs) {
        case (nil, nil):
            return true
        case let (a?, b?):
            return abs(a - b) <= 60_000
        default:
            return false
        }
    }

    private static func parseWindow(_ obj: JSONValue?, id: String, defaultLabel: String) -> QuotaWindow? {
        guard let obj, let pct = obj["usedPercent"]?.doubleValue else { return nil }
        return QuotaWindow(
            id: id,
            label: defaultLabel,
            usedPercent: pct,
            windowMinutes: obj["windowMinutes"]?.intValue,
            resetsAtMs: obj["resetsAt"]?.int64Value,
            resetDescription: obj["resetDescription"]?.stringValue
        )
    }
}
