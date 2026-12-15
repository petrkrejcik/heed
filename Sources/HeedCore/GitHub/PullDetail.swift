import Foundation

/// A PR as the reader shows it: description, review threads with the diff they refer to, checks, linked issues.
/// Fetched on demand and for the PRs of tasks.
public struct PullDetail: Hashable, Sendable, Codable {
    public var ref: PullRef
    public var title: String
    public var body: String
    public var author: String?
    public var baseBranch: String
    /// GitHub's `baseRefOid`: the base commit SHA the PR is compared against on GitHub. Optional for backward
    /// compatibility with older cached details; lets the Diff tab compute the exact PR merge-base even when local
    /// `origin/<base>` is stale.
    public var baseSHA: String?
    public var headBranch: String
    public var additions: Int
    public var deletions: Int
    public var commitCount: Int
    public var headSHA: String
    public var reviews: [Review]
    public var threads: [ReviewThread]
    public var failingChecks: [FailingCheck]
    public var checks: CheckSummary
    public var closes: [PullRef]
    public var fetchedAt: Date
    /// What the green verdict reads. Optional: details cached before them decode without them, and count as unknown.
    /// `OPEN`, `MERGED`, `CLOSED`.
    public var state: String?
    public var isDraft: Bool?
    /// `MERGEABLE`, `CONFLICTING`, or `UNKNOWN` while GitHub works it out.
    public var mergeable: String?
    /// GitHub's `mergeStateStatus`: `CLEAN`, `BEHIND` (out of date, and the repo requires up to date), `DIRTY`
    /// (conflicts), `BLOCKED`, `UNSTABLE`, `HAS_HOOKS`, `DRAFT`, `UNKNOWN`.
    public var mergeState: String?
    /// `APPROVED`, `CHANGES_REQUESTED`, `REVIEW_REQUIRED`, or nil.
    public var reviewDecision: String?
    /// The checks branch protection requires on this PR; empty when it requires none.
    public var requiredChecks: [String]?

    /// PRs that mention this one (GitHub's cross-references), for follow-ups and companion changes.
    public var references: [Reference]?
    /// Top-level conversation comments on the PR (newest 20). Optional for caches saved before this field existed.
    public var comments: [Comment]?

    public struct Comment: Hashable, Sendable, Codable {
        public var author: String
        public var body: String
        public var createdAt: Date?
        public var url: String?

        public init(author: String, body: String, createdAt: Date? = nil, url: String? = nil) {
            self.author = author
            self.body = body
            self.createdAt = createdAt
            self.url = url
        }
    }

    public struct Reference: Hashable, Sendable, Codable {
        public var ref: PullRef
        public var title: String
        public var author: String?
        public var state: String
        public var createdAt: Date?

        public init(ref: PullRef, title: String, author: String?, state: String, createdAt: Date?) {
            self.ref = ref
            self.title = title
            self.author = author
            self.state = state
            self.createdAt = createdAt
        }
    }

    public struct Review: Hashable, Sendable, Codable {
        public var author: String
        public var state: String
        public var submittedAt: Date?
        /// The commit it reviewed, so a review from before the last push does not count.
        public var commit: String?

        public init(author: String, state: String, submittedAt: Date? = nil, commit: String? = nil) {
            self.author = author
            self.state = state
            self.submittedAt = submittedAt
            self.commit = commit
        }
    }

    public struct FailingCheck: Hashable, Sendable, Codable {
        public var name: String
        /// The check's title or summary, first line: `docs/redirects.md:41 line too long`.
        public var summary: String
        public var url: String?
    }

    public init(
        ref: PullRef, title: String, body: String, author: String?, baseBranch: String, headBranch: String,
        additions: Int, deletions: Int, commitCount: Int, headSHA: String, reviews: [Review], threads: [ReviewThread],
        failingChecks: [FailingCheck], checks: CheckSummary, closes: [PullRef], fetchedAt: Date
    ) {
        self.ref = ref
        self.title = title
        self.body = body
        self.author = author
        self.baseBranch = baseBranch
        self.headBranch = headBranch
        self.additions = additions
        self.deletions = deletions
        self.commitCount = commitCount
        self.headSHA = headSHA
        self.reviews = reviews
        self.threads = threads
        self.failingChecks = failingChecks
        self.checks = checks
        self.closes = closes
        self.fetchedAt = fetchedAt
    }

    public var approvals: Int { latestReviews.count { $0.state == "APPROVED" } }

    /// True when the PR is approved by GitHub's review decision or has at least one approval without outstanding
    /// changes requested.
    public var isApproved: Bool {
        if reviewDecision == "CHANGES_REQUESTED" { return false }
        return reviewDecision == "APPROVED" || approvals > 0
    }

    /// The last review per reviewer.
    public var latestReviews: [Review] {
        var seen: [String: Review] = [:]
        for review in reviews {
            seen[review.author] = review
        }
        return seen.values.sorted { $0.author < $1.author }
    }

    /// One human reviewer event on this PR: an approval, changes requested, or a comment/thread reply.
    public struct ReviewerActivity: Hashable, Sendable {
        public enum Kind: Hashable, Sendable {
            case approved
            case changesRequested
            case commented(snippet: String)
        }

        public var author: String
        public var kind: Kind
        public var at: Date?

        public init(author: String, kind: Kind, at: Date? = nil) {
            self.author = author
            self.kind = kind
            self.at = at
        }
    }

    /// Meaningful human reviewer events (approvals, change requests, comments, unresolved thread comments) from
    /// anyone other than the PR author and automated bots. When `since` is given, only events strictly newer than
    /// `since` are returned; newest first.
    public func reviewerActivity(since: Date? = nil) -> [ReviewerActivity] {
        let selfLogin = author?.lowercased()
        func isHumanReviewer(_ login: String) -> Bool {
            let lowered = login.lowercased()
            if lowered.isEmpty || lowered == "ghost" || lowered == selfLogin { return false }
            return !Self.isBotLogin(lowered)
        }
        func isUnread(_ date: Date?) -> Bool {
            guard let since else { return true }
            guard let date else { return false }
            return date > since
        }
        func firstLine(_ text: String) -> String {
            let trimmed = text.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .first { !$0.isEmpty } ?? ""
            return trimmed.count > 80 ? String(trimmed.prefix(79)) + "…" : trimmed
        }

        var items: [ReviewerActivity] = []
        for review in latestReviews where isHumanReviewer(review.author) && isUnread(review.submittedAt) {
            switch review.state {
            case "APPROVED":
                items.append(ReviewerActivity(author: review.author, kind: .approved, at: review.submittedAt))
            case "CHANGES_REQUESTED":
                items.append(ReviewerActivity(author: review.author, kind: .changesRequested, at: review.submittedAt))
            default:
                break
            }
        }
        for comment in comments ?? [] where isHumanReviewer(comment.author) && isUnread(comment.createdAt) {
            let snippet = firstLine(comment.body)
            guard !snippet.isEmpty else { continue }
            items.append(ReviewerActivity(
                author: comment.author, kind: .commented(snippet: snippet), at: comment.createdAt
            ))
        }
        for thread in threads where !thread.isResolved {
            let responder = thread.lastAuthor ?? thread.author
            let body = thread.lastBody ?? thread.body
            let timestamp = thread.updatedAt
            guard isHumanReviewer(responder), isUnread(timestamp) else { continue }
            let snippet = firstLine(body)
            items.append(ReviewerActivity(
                author: responder,
                kind: .commented(snippet: snippet.isEmpty ? thread.location : snippet),
                at: timestamp
            ))
        }
        return items.sorted { ($0.at ?? .distantPast) > ($1.at ?? .distantPast) }
    }

    static func isBotLogin(_ lowered: String) -> Bool {
        if lowered.hasSuffix("[bot]") || lowered.hasSuffix("-bot") || lowered.hasSuffix("bot") && lowered
            .contains("-")
        {
            return true
        }
        return [
            "kibanamachine", "elasticmachine", "elastic-bot", "dependabot", "github-actions", "codecov", "mergify",
            "netlify", "vercel", "coderabbitai", "cursor", "renovate", "snyk-bot", "cla-bot",
            "github-advanced-security",
        ].contains(lowered)
    }
}

public struct ReviewThread: Identifiable, Hashable, Sendable, Codable {
    public var id: String
    public var isResolved: Bool
    public var path: String
    public var line: Int?
    public var author: String
    public var body: String
    /// The last lines of the diff hunk the thread is on.
    public var diff: [String]
    public var replies: Int
    public var url: String?
    /// Latest comment metadata in the thread (optional for caches saved before these fields existed).
    public var updatedAt: Date?
    public var lastAuthor: String?
    public var lastBody: String?

    public init(
        id: String, isResolved: Bool, path: String, line: Int?, author: String, body: String, diff: [String],
        replies: Int, url: String?, updatedAt: Date? = nil, lastAuthor: String? = nil, lastBody: String? = nil
    ) {
        self.id = id
        self.isResolved = isResolved
        self.path = path
        self.line = line
        self.author = author
        self.body = body
        self.diff = diff
        self.replies = replies
        self.url = url
        self.updatedAt = updatedAt
        self.lastAuthor = lastAuthor
        self.lastBody = lastBody
    }

    /// `RedirectFile.cs:88`.
    public var location: String {
        let file = (path as NSString).lastPathComponent
        return line.map { "\(file):\($0)" } ?? file
    }
}
