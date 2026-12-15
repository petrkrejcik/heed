import Foundation
@testable import HeedCore
import Testing

struct ActivityFeedTests {
    private let repo = Repo(org: "elastic", name: "kibana")
    private let now = Date(timeIntervalSince1970: 1_750_000_000)

    private func detail(
        _ number: Int,
        author: String = "petr",
        state: String = "OPEN",
        reviewDecision: String? = nil,
        reviews: [PullDetail.Review] = [],
        comments: [PullDetail.Comment] = [],
        threads: [ReviewThread] = [],
        failing: [String] = [],
        mergeable: String = "MERGEABLE"
    ) -> PullDetail {
        var detail = PullDetail(
            ref: PullRef(repo: repo, number: number), title: "PR \(number)", body: "", author: author,
            baseBranch: "main", headBranch: "feat", additions: 10, deletions: 2, commitCount: 1, headSHA: "abc",
            reviews: reviews, threads: threads,
            failingChecks: failing.map { PullDetail.FailingCheck(name: $0, summary: "", url: nil) },
            checks: CheckSummary(passed: 2, failed: failing.count, failedNames: failing),
            closes: [], fetchedAt: now
        )
        detail.state = state
        detail.isDraft = false
        detail.mergeable = mergeable
        detail.reviewDecision = reviewDecision
        detail.comments = comments
        return detail
    }

    @Test func reviewerActivityExcludesAuthorAndBotsAndRespectsSeenAt() {
        let tenMinAgo = now.addingTimeInterval(-600)
        let fiveMinAgo = now.addingTimeInterval(-300)
        let twoMinAgo = now.addingTimeInterval(-120)

        let pr = detail(
            310_001,
            author: "petr",
            reviewDecision: "APPROVED",
            reviews: [
                PullDetail.Review(author: "alice", state: "APPROVED", submittedAt: fiveMinAgo),
                PullDetail.Review(author: "kibanamachine", state: "COMMENTED", submittedAt: twoMinAgo),
            ],
            comments: [
                PullDetail.Comment(author: "petr", body: "Ready for review", createdAt: tenMinAgo),
                PullDetail.Comment(author: "elasticmachine", body: "CI report", createdAt: twoMinAgo),
                PullDetail.Comment(author: "bob", body: "Looks great!\nSecond line", createdAt: twoMinAgo),
            ]
        )

        #expect(pr.isApproved)
        let all = pr.reviewerActivity(since: nil)
        #expect(all.count == 2)
        #expect(all[0] == PullDetail.ReviewerActivity(
            author: "bob", kind: .commented(snippet: "Looks great!"), at: twoMinAgo
        ))
        #expect(all[1] == PullDetail.ReviewerActivity(author: "alice", kind: .approved, at: fiveMinAgo))

        // After viewing at 4 minutes ago, only Bob's newer comment remains unread.
        let afterFourMin = pr.reviewerActivity(since: now.addingTimeInterval(-240))
        #expect(afterFourMin.count == 1)
        #expect(afterFourMin[0].author == "bob")

        // After viewing now, nothing is unread.
        #expect(pr.reviewerActivity(since: now).isEmpty)
    }

    @Test func pullTagReflectsApprovalAndUnreadState() {
        let ref = PullRef(repo: repo, number: 310_002)
        let approved = detail(
            310_002,
            reviewDecision: "APPROVED",
            reviews: [PullDetail.Review(author: "alice", state: "APPROVED", submittedAt: now.addingTimeInterval(-60))]
        )

        let unseen = PullTag.of(ref, pull: nil, detail: approved, seenAt: nil)
        #expect(unseen.approved)
        #expect(unseen.hasUnread)
        #expect(unseen.summary == "approved by @alice")

        let seen = PullTag.of(ref, pull: nil, detail: approved, seenAt: now)
        #expect(seen.approved)
        #expect(!seen.hasUnread)
        #expect(seen.summary == "approved")
    }

    @Test func activityFeedCollectsLiveAgentsAndTrackedPRsOnly() {
        let ref = PullRef(repo: repo, number: 310_003)
        let doneRef = PullRef(repo: repo, number: 310_004)
        let liveTask = WorkTask(
            id: "t1", title: "Upload docs", status: .readyForReview, pr: ref.url, lastActivity: now
        )
        let endedTask = WorkTask(
            id: "t2", title: "Already done", status: .done, pr: doneRef.url, lastActivity: now
        )
        let pane = PaneSpec(id: "p1", role: .agent, title: "claude", directory: "/")
        let layouts = ["t1": TaskLayout(tabs: [PaneTab(title: "agent", pane: pane)])]
        let agents = ["p1": AgentTab(state: ObservedState(.done), lastTurnAt: now)]
        let details = [
            ref.description: detail(
                310_003,
                reviewDecision: "APPROVED",
                reviews: [PullDetail.Review(
                    author: "alice",
                    state: "APPROVED",
                    submittedAt: now.addingTimeInterval(-60)
                )],
                failing: ["lint"]
            ),
            doneRef.description: detail(
                310_004,
                reviewDecision: "APPROVED",
                reviews: [PullDetail.Review(
                    author: "alice",
                    state: "APPROVED",
                    submittedAt: now.addingTimeInterval(-60)
                )]
            ),
        ]

        let items = ActivityFeed.items(
            tasks: [liveTask, endedTask], layouts: layouts, agents: agents, pullDetails: details, pullSeenAt: [:]
        )
        #expect(items.allSatisfy { $0.taskID == "t1" })
        #expect(items.map(\.kind) == [
            .agentDone,
            .prApproved(ref: ref, author: "alice"),
            .prFailing(ref: ref, count: 1, summary: "lint"),
        ])

        // Marking the PR seen at `now` clears PR items while keeping unread agentDone until acknowledged.
        let afterPRSeen = ActivityFeed.items(
            tasks: [liveTask, endedTask], layouts: layouts, agents: agents, pullDetails: details,
            pullSeenAt: [ref.description: now]
        )
        #expect(afterPRSeen.map(\.kind) == [.agentDone])
    }

    @Test func domainPersistsPullSeenAtBackwardCompatibly() throws {
        var domain = Domain.empty
        domain.apply(.pullsSeen(["elastic/kibana#310003": now]))
        #expect(domain.pullSeenAt["elastic/kibana#310003"] == now)
        let data = try JSONEncoder().encode(domain)
        let decoded = try JSONDecoder().decode(Domain.self, from: data)
        #expect(decoded.pullSeenAt == domain.pullSeenAt)
    }
}
