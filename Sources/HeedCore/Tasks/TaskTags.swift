import Foundation

/// The small tags on a sidebar row's last line, in this order: the PR, the task's note, its issue, then the live ones
/// (Kibana running, the prompt cache countdown). A task with none has no last line. Each but the countdown opens what
/// it stands for.
public enum TaskTag: Hashable, Sendable {
    case pull(PullTag)
    /// The note, shown as its `tags` (as the Kanban colours them), or as a note icon when it has none.
    case note(path: String, tags: [String])
    case issue(IssueRef)
    case kibana(port: Int)
    /// The task's agent's prompt cache status (live countdown, expired/timed out, or unknown).
    case cache(PromptCache.Status)

    /// What is running for the task, rather than what it links to: kept apart, at the row's trailing edge.
    public var isLive: Bool {
        switch self {
        case .kibana, .cache: true
        case .pull, .note, .issue: false
        }
    }

    /// `pull` is the task's PR as the sync and its details see it (nil when the task has none).
    public static func of(_ task: WorkTask, rollup: TaskRollup, pull: PullTag?, now: Date) -> [TaskTag] {
        var tags: [TaskTag] = []
        if let pull { tags.append(.pull(pull)) }
        if let path = task.notePath { tags.append(.note(path: path, tags: task.tags)) }
        if let issue = task.issueRef { tags.append(.issue(issue)) }
        if rollup.kibanaRunning, let port = task.port { tags.append(.kibana(port: port)) }
        if let cache = PromptCache.status(
            from: rollup.cacheTurn, hasAgent: rollup.hasAgent, keepWarm: rollup.keepWarm, now: now
        ) {
            tags.append(.cache(cache))
        }
        return tags
    }
}

/// A task's PR on its sidebar row: the number, colored by where the PR is (draft, open, merged, closed), approval
/// checkmark when approved, unread dot when a reviewer replied/approved since you last viewed it, and the CI or review
/// alert when there is something to act on.
public struct PullTag: Hashable, Sendable {
    public enum State: String, Hashable, Sendable {
        case draft, open, merged, closed

        /// GitHub's word for it on a PR's state label.
        public var label: String { rawValue.capitalized }
    }

    public let number: Int
    /// Nil until the sync or the PR's details arrive.
    public let state: State?
    /// Failing checks, a conflict (or behind), open threads or changes requested; nil for anything calmer, and for a
    /// merged or closed PR.
    public let alert: PullStatus?
    /// True when an open PR has been approved (and has no outstanding change requests).
    public let approved: Bool
    /// True when a human reviewer approved, requested changes, or commented since `seenAt`.
    public let hasUnread: Bool
    /// Short human-readable summary of the latest reviewer activity or approval, for the tooltip.
    public let summary: String?

    public init(
        number: Int, state: State?, alert: PullStatus? = nil, approved: Bool = false, hasUnread: Bool = false,
        summary: String? = nil
    ) {
        self.number = number
        self.state = state
        self.alert = alert
        self.approved = approved
        self.hasUnread = hasUnread
        self.summary = summary
    }

    /// From the sync's summary (`pull`) and the fetched details, the details first as `PullStatus` reads them.
    public static func of(
        _ ref: PullRef, pull: PullRequest?, detail: PullDetail?, seenAt: Date? = nil
    ) -> PullTag {
        let state: State? = if pull?.state == .merged || detail?.state == "MERGED" {
            .merged
        } else if pull?.state == .closed || detail?.state == "CLOSED" {
            .closed
        } else if let draft = detail?.isDraft ?? pull?.isDraft {
            draft ? .draft : .open
        } else if pull != nil || detail?.state == "OPEN" {
            .open
        } else {
            nil
        }
        guard state == .open || state == .draft else { return PullTag(number: ref.number, state: state) }
        // A draft's status is `.draft` whatever its checks say; read it as if ready, so a failing draft still shows.
        var ready = detail
        ready?.isDraft = false
        let status = PullStatus.of(pull: pull, detail: ready)
        let approved = state == .open && (detail?.isApproved ?? (pull?.review == .approved))
        let unread = detail?.reviewerActivity(since: seenAt) ?? []
        let summary: String? = if let latest = unread.first {
            switch latest.kind {
            case .approved: "approved by @\(latest.author)"
            case .changesRequested: "changes requested by @\(latest.author)"
            case .commented: "new comment by @\(latest.author)"
            }
        } else if approved {
            "approved"
        } else {
            nil
        }
        return PullTag(
            number: ref.number, state: state, alert: status.isAlert ? status : nil,
            approved: approved, hasUnread: !unread.isEmpty, summary: summary
        )
    }
}

public extension PullStatus {
    /// Something to act on: a failing check, a conflict, open threads or changes requested.
    var isAlert: Bool {
        switch self {
        case .failing, .conflicted, .changes: true
        case .pending, .draft, .green, .passing, .closed: false
        }
    }
}

/// Claude's prompt cache: it lasts an hour from the agent's last response, so a turn sent within that hour is cheap and
/// fast. Heed counts down from the end of the agent's last turn (`AgentTab.lastTurnAt`, from the Stop hook).
public enum PromptCache {
    public static let ttl: TimeInterval = 60 * 60
    /// At this many minutes left or fewer the countdown turns amber.
    public static let warningMinutes = 5

    public struct Countdown: Hashable, Sendable {
        /// The turn it counts from.
        public let turnEndedAt: Date
        /// Rounded up, so it says `1m` in the last minute and is gone once the cache expired.
        public let minutesLeft: Int

        public var expiresAt: Date { turnEndedAt.addingTimeInterval(PromptCache.ttl) }
        public var isWarning: Bool { minutesLeft <= PromptCache.warningMinutes }
    }

    /// What the sidebar shows for a task's conversation's prompt cache: always visible when the task has an agent.
    public enum Status: Hashable, Sendable {
        /// Warm and counting down; `warm` is non-nil when Keep cache warm is on.
        case live(Countdown, warm: KeepWarm?)
        /// Timed out (`ttl` elapsed since the last turn / ping).
        case expired(since: Date)
        /// The task has an agent conversation, but no turn time is known yet (fresh, cleared, compacted, or first
        /// turn).
        case unknown
    }

    /// Nil only when the task has no agent conversation at all.
    public static func status(from turnEndedAt: Date?, hasAgent: Bool, keepWarm: KeepWarm?, now: Date) -> Status? {
        guard hasAgent else { return nil }
        guard let turnEndedAt else { return .unknown }
        if let live = countdown(from: turnEndedAt, now: now) {
            return .live(live, warm: keepWarm)
        }
        return .expired(since: turnEndedAt.addingTimeInterval(ttl))
    }

    /// Nil once the cache expired. A turn stamped a little in the future (the hook's clock) counts as just ended.
    public static func countdown(from turnEndedAt: Date, now: Date) -> Countdown? {
        let left = min(turnEndedAt.addingTimeInterval(ttl).timeIntervalSince(now), ttl)
        guard left > 0 else { return nil }
        return Countdown(turnEndedAt: turnEndedAt, minutesLeft: Int((left / 60).rounded(.up)))
    }

    /// `lastTurnAt` after a state report. Only a turn that ended (Stop: done, no error) got a response from Claude.
    /// Idle
    /// is not a response: a resumed session (SessionStart `resume`) or the idle notice keep the last turn's time, and a
    /// new, cleared or compacted conversation (SessionStart `startup`, `clear`, `compact`) starts with no cache.
    public static func lastTurn(after state: AgentState, reason: String?, at: Date, previous: Date?) -> Date? {
        switch (state, reason) {
        case (.done, nil): at
        case (.idle, "startup"), (.idle, "clear"), (.idle, "compact"): nil
        default: previous
        }
    }

    /// When the agent's cache started counting: its last turn's end, in any state, or a keep-warm ping after it. While
    /// it works the countdown stays (a background agent's tools report working too, though the conversation's cache is
    /// not refreshed), and it starts again when the turn ends.
    public static func turnEnded(_ agent: AgentTab) -> Date? {
        guard let turn = agent.lastTurnAt else { return nil }
        return max(turn, agent.cacheWarmedAt ?? turn)
    }
}
