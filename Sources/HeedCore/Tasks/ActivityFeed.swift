import Foundation

/// One actionable item in the title bar's "What's new" activity popover, scoped strictly to your live tasks and their
/// tracked PRs (never org-wide GitHub noise).
public struct ActivityItem: Identifiable, Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case agentBlocked(detail: String)
        case agentAsking(detail: String)
        case agentDone
        case prChangesRequested(ref: PullRef, author: String)
        case prCommented(ref: PullRef, author: String, snippet: String)
        case prApproved(ref: PullRef, author: String)
        case prFailing(ref: PullRef, count: Int, summary: String)
        case prConflicted(ref: PullRef, detail: String)
    }

    public let id: String
    public let taskID: String
    public let taskTitle: String
    public let kind: Kind
    public let at: Date?

    public init(id: String, taskID: String, taskTitle: String, kind: Kind, at: Date? = nil) {
        self.id = id
        self.taskID = taskID
        self.taskTitle = taskTitle
        self.kind = kind
        self.at = at
    }

    public var pullRef: PullRef? {
        switch kind {
        case let .prChangesRequested(ref, _), let .prCommented(ref, _, _), let .prApproved(ref, _),
             let .prFailing(ref, _, _), let .prConflicted(ref, _):
            ref
        case .agentBlocked, .agentAsking, .agentDone:
            nil
        }
    }

    /// Lower is more urgent: waiting agents first, then unread finished agents, then unread PR responses, then PR
    /// blockers.
    public var urgency: Int {
        switch kind {
        case .agentBlocked: 0
        case .agentAsking: 1
        case .agentDone: 2
        case .prChangesRequested: 3
        case .prCommented: 4
        case .prApproved: 5
        case .prConflicted: 6
        case .prFailing: 7
        }
    }

    public var summary: String {
        switch kind {
        case let .agentBlocked(detail): detail.isEmpty ? "Waiting for permission" : detail
        case let .agentAsking(detail): detail.isEmpty ? "Waiting for your answer" : detail
        case .agentDone: "Finished turn"
        case let .prChangesRequested(ref, author): "#\(ref.number) · changes requested by @\(author)"
        case let .prCommented(ref, author, snippet): "#\(ref.number) · @\(author): \(snippet)"
        case let .prApproved(ref, author): "#\(ref.number) · approved by @\(author)"
        case let .prFailing(ref, count, summary):
            summary.isEmpty
                ? "#\(ref.number) · \(count) failing check\(count == 1 ? "" : "s")"
                : "#\(ref.number) · \(summary) failed"
        case let .prConflicted(ref, detail): "#\(ref.number) · \(detail)"
        }
    }
}

/// Computes the "What's new" feed from the current domain snapshot.
public enum ActivityFeed {
    public static func items(
        tasks: [WorkTask],
        layouts: [String: TaskLayout],
        agents: [String: AgentTab],
        pullDetails: [String: PullDetail],
        pullSeenAt: [String: Date]
    ) -> [ActivityItem] {
        let live = tasks.filter { $0.pinned || !$0.status.endsTask }
        var result: [ActivityItem] = []

        for task in live {
            let rollup = TaskRollup.of(task, layout: layouts[task.id], agents: agents)
            if let agent = rollup.agent {
                let detail = agent.reason ?? ""
                switch agent.state {
                case .blocked:
                    result.append(ActivityItem(
                        id: "agent:blocked:\(task.id)", taskID: task.id, taskTitle: task.title,
                        kind: .agentBlocked(detail: detail), at: task.lastActivity
                    ))
                case .asking:
                    result.append(ActivityItem(
                        id: "agent:asking:\(task.id)", taskID: task.id, taskTitle: task.title,
                        kind: .agentAsking(detail: detail), at: task.lastActivity
                    ))
                case .done:
                    result.append(ActivityItem(
                        id: "agent:done:\(task.id)", taskID: task.id, taskTitle: task.title,
                        kind: .agentDone, at: rollup.cacheTurn ?? task.lastActivity
                    ))
                default:
                    break
                }
            }

            guard let ref = task.pull, let detail = pullDetails[ref.description] else { continue }
            guard detail.state != "MERGED", detail.state != "CLOSED" else { continue }
            let seenAt = pullSeenAt[ref.description]

            // Unread human reviewer activity (approvals, change requests, comments/replies).
            let unread = detail.reviewerActivity(since: seenAt)
            for (index, event) in unread.prefix(3).enumerated() {
                switch event.kind {
                case .changesRequested:
                    result.append(ActivityItem(
                        id: "pr:changes:\(ref.description):\(event.author):\(index)",
                        taskID: task.id, taskTitle: task.title,
                        kind: .prChangesRequested(ref: ref, author: event.author), at: event.at
                    ))
                case let .commented(snippet):
                    result.append(ActivityItem(
                        id: "pr:comment:\(ref.description):\(event.author):\(index)",
                        taskID: task.id, taskTitle: task.title,
                        kind: .prCommented(ref: ref, author: event.author, snippet: snippet), at: event.at
                    ))
                case .approved:
                    result.append(ActivityItem(
                        id: "pr:approved:\(ref.description):\(event.author):\(index)",
                        taskID: task.id, taskTitle: task.title,
                        kind: .prApproved(ref: ref, author: event.author), at: event.at
                    ))
                }
            }

            // Active CI failures or conflicts (hidden once seen at or after the latest fetch).
            let alertSeen = seenAt.map { $0 >= detail.fetchedAt } ?? false
            guard !alertSeen else { continue }
            var ready = detail
            ready.isDraft = false
            switch PullStatus.of(pull: nil, detail: ready) {
            case let .failing(count):
                let first = detail.failingChecks.first?.name ?? ""
                result.append(ActivityItem(
                    id: "pr:failing:\(ref.description)", taskID: task.id, taskTitle: task.title,
                    kind: .prFailing(ref: ref, count: count, summary: first), at: detail.fetchedAt
                ))
            case let .conflicted(what):
                result.append(ActivityItem(
                    id: "pr:conflict:\(ref.description)", taskID: task.id, taskTitle: task.title,
                    kind: .prConflicted(ref: ref, detail: what), at: detail.fetchedAt
                ))
            default:
                break
            }
        }

        return result.sorted { lhs, rhs in
            if lhs.urgency != rhs.urgency { return lhs.urgency < rhs.urgency }
            return (lhs.at ?? .distantPast) > (rhs.at ?? .distantPast)
        }
    }
}
