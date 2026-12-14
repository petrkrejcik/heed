import Foundation

/// A parsed unified diff, the domain the diff overlay draws. design/screens/Diff.png.
public struct FileDiff: Identifiable, Hashable, Sendable {
    public enum Status: String, Hashable, Sendable {
        case modified = "M", added = "A", deleted = "D", renamed = "R"
    }

    public var id: String { "\(repo?.slug ?? "")/\(path)" }
    public var repo: Repo?
    public var path: String
    public var oldPath: String?
    public var status: Status
    public var hunks: [Hunk]
    public var binary: Bool
    /// Has staged changes (marked with a filled dot).
    public var staged: Bool

    public var additions: Int { hunks.reduce(0) { $0 + $1.lines.count { $0.kind == .added } } }
    public var deletions: Int { hunks.reduce(0) { $0 + $1.lines.count { $0.kind == .deleted } } }
}

public struct Hunk: Hashable, Sendable {
    public var header: String
    public var oldStart: Int
    public var newStart: Int
    public var lines: [DiffLine]
}

public struct DiffLine: Hashable, Sendable {
    public enum Kind: Hashable, Sendable { case context, added, deleted }

    public var kind: Kind
    public var oldNumber: Int?
    public var newNumber: Int?
    public var text: String
}

/// What the Diff tab compares.
public enum DiffScope: Hashable, Sendable {
    /// What is not committed yet, staged or not (new files too), vs HEAD: what the next commit could hold.
    case uncommitted
    /// Everything since the merge-base with the base branch: commits plus uncommitted work.
    case all
    /// Commits on the branch, vs the merge-base.
    case committed
    case staged
    case unstaged
    case commit(String)

    /// What a Diff tab opens on.
    public static let `default`: DiffScope = .all
    public static let cycle: [DiffScope] = [.all, .uncommitted, .committed, .staged, .unstaged]

    public var title: String {
        switch self {
        case .uncommitted: "Uncommitted"
        case .all: "All"
        case .committed: "Committed"
        case .staged: "Staged"
        case .unstaged: "Unstaged"
        case let .commit(sha): sha
        }
    }

    /// The scope `delta` steps along `cycle` (a commit counts as the start of it).
    public func cycled(by delta: Int) -> DiffScope {
        let cycle = Self.cycle
        let index = cycle.firstIndex(of: self) ?? 0
        return cycle[((index + delta) % cycle.count + cycle.count) % cycle.count]
    }

    /// Whether files git does not track yet belong to it: they are changes in the working tree, not in the index.
    public var includesUntracked: Bool {
        switch self {
        case .uncommitted, .all, .unstaged: true
        case .committed, .staged, .commit: false
        }
    }

    /// The `git` arguments that print this scope as a unified diff; `mergeBase` is the branch's merge-base with main.
    public func gitArguments(mergeBase: String) -> [String] {
        switch self {
        case .uncommitted: ["diff", "--no-color", "-M", "HEAD"]
        case .all: ["diff", "--no-color", "-M", mergeBase]
        case .committed: ["diff", "--no-color", "-M", "\(mergeBase)..HEAD"]
        case .staged: ["diff", "--no-color", "-M", "--cached"]
        case .unstaged: ["diff", "--no-color", "-M"]
        case let .commit(sha): ["show", "--no-color", "-M", "--format=", sha]
        }
    }

    /// Where the two sides of a file come from: the merge view shows both whole files.
    public func sources(mergeBase: String) -> (old: DiffSource, new: DiffSource) {
        switch self {
        case .uncommitted: (.revision("HEAD"), .workingTree)
        case .all: (.revision(mergeBase), .workingTree)
        case .committed: (.revision(mergeBase), .revision("HEAD"))
        case .staged: (.revision("HEAD"), .index)
        case .unstaged: (.index, .workingTree)
        case let .commit(sha): (.revision("\(sha)^"), .revision(sha))
        }
    }
}

/// One side of a file in a scope.
public enum DiffSource: Hashable, Sendable {
    /// A commit (or anything `git show <rev>:<path>` takes).
    case revision(String)
    /// What is staged (`git show :<path>`).
    case index
    /// The file on disk.
    case workingTree

    /// The object `git show` / `git cat-file` read for `path`; nil for the working tree.
    public func object(_ path: String) -> String? {
        switch self {
        case let .revision(rev): "\(rev):\(path)"
        case .index: ":\(path)"
        case .workingTree: nil
        }
    }
}

public struct CommitSummary: Hashable, Sendable, Identifiable {
    public var id: String { sha }
    public var sha: String
    public var subject: String
}

public enum DiffParser {
    /// Parses `git diff` output (no color, default context).
    public static func parse(_ text: String, repo: Repo? = nil, staged: Set<String> = []) -> [FileDiff] {
        var files: [FileDiff] = []
        var current: FileDiff?
        var hunk: Hunk?
        var oldLine = 0
        var newLine = 0

        func flushHunk() {
            if let finished = hunk { current?.hunks.append(finished) }
            hunk = nil
        }
        func flushFile() {
            flushHunk()
            if let file = current { files.append(file) }
            current = nil
        }

        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            if line.hasPrefix("diff --git ") {
                flushFile()
                let path = line.components(separatedBy: " b/").last ?? ""
                current = FileDiff(
                    repo: repo, path: path, oldPath: nil, status: .modified, hunks: [], binary: false,
                    staged: staged.contains(path)
                )
            } else if line.hasPrefix("new file mode") {
                current?.status = .added
            } else if line.hasPrefix("deleted file mode") {
                current?.status = .deleted
            } else if line.hasPrefix("rename from ") {
                current?.status = .renamed
                current?.oldPath = String(line.dropFirst(12))
            } else if line.hasPrefix("Binary files") {
                current?.binary = true
            } else if line.hasPrefix("@@") {
                flushHunk()
                let (old, new) = parseHeader(line)
                oldLine = old
                newLine = new
                hunk = Hunk(header: line, oldStart: old, newStart: new, lines: [])
            } else if hunk != nil {
                if line.hasPrefix("+") {
                    hunk?.lines.append(DiffLine(
                        kind: .added,
                        oldNumber: nil,
                        newNumber: newLine,
                        text: String(line.dropFirst())
                    ))
                    newLine += 1
                } else if line.hasPrefix("-") {
                    hunk?.lines.append(DiffLine(
                        kind: .deleted,
                        oldNumber: oldLine,
                        newNumber: nil,
                        text: String(line.dropFirst())
                    ))
                    oldLine += 1
                } else if line.hasPrefix(" ") {
                    hunk?.lines.append(DiffLine(
                        kind: .context, oldNumber: oldLine, newNumber: newLine, text: String(line.dropFirst())
                    ))
                    oldLine += 1
                    newLine += 1
                }
            }
        }
        flushFile()
        return files
    }

    /// `@@ -76,9 +76,16 @@ …` → (76, 76).
    static func parseHeader(_ line: String) -> (Int, Int) {
        let parts = line.split(separator: " ")
        func start(_ part: Substring?) -> Int {
            guard let part else { return 0 }
            return Int(part.dropFirst().split(separator: ",").first ?? "0") ?? 0
        }
        return (start(parts.count > 1 ? parts[1] : nil), start(parts.count > 2 ? parts[2] : nil))
    }
}

/// The base branch `All` and `Committed` diff against, and where Heed got it from.
public struct DiffBase: Hashable, Sendable {
    public enum Source: Hashable, Sendable {
        /// Picked by hand in this Diff tab (`b` / `:diff.base`).
        case custom
        /// The task's PR's target branch on GitHub (`baseRefName`).
        case pull(Int)
        /// The branch's `origin/<base>` upstream tracking ref (as `pk` sets when creating a worktree).
        case upstream
        /// Default when nothing more specific is known.
        case fallback
    }

    public let branch: String
    public let source: Source
    /// Optional commit SHA from GitHub's PR (`baseRefOid`). Used to find the exact PR merge-base even when local
    /// `origin/<branch>` hasn't been fetched recently.
    public let baseSHA: String?

    public init(branch: String, source: Source, baseSHA: String? = nil) {
        self.branch = branch
        self.source = source
        self.baseSHA = baseSHA.flatMap(Self.cleaned)
    }

    public static let main = DiffBase(branch: "main", source: .fallback)

    /// Picks the best base branch in priority order: manual override, PR's base branch, `origin/*` upstream, `"main"`.
    public static func resolve(
        override: String? = nil,
        pullBase: String? = nil,
        pullNumber: Int? = nil,
        pullBaseSHA: String? = nil,
        upstreamBase: String? = nil
    ) -> DiffBase {
        if let custom = cleaned(override) { return DiffBase(branch: custom, source: .custom) }
        if let pr = cleaned(pullBase) {
            return DiffBase(branch: pr, source: pullNumber.map(Source.pull) ?? .fallback, baseSHA: pullBaseSHA)
        }
        if let upstream = cleaned(upstreamBase) { return DiffBase(branch: upstream, source: .upstream) }
        return .main
    }

    /// Plain description of where this base came from, for tooltips.
    public var sourceDescription: String {
        switch source {
        case .custom: "chosen manually"
        case let .pull(number): "PR #\(number) base branch"
        case .upstream: "git upstream"
        case .fallback: "default"
        }
    }

    /// Deduplicates `git for-each-ref` short branch names (stripping `origin/`, dropping `HEAD`/`origin` and the
    /// checked-out branch), putting `preferred` branches (e.g. PR base, `main`) first while keeping recency order.
    public static func parseBranches(
        _ output: String, current: String? = nil, preferred: [String] = []
    ) -> [String] {
        var result: [String] = []
        var seen: Set<String> = []
        func append(_ raw: String) {
            guard let name = normalizedBranch(raw), name != current, seen.insert(name).inserted else { return }
            result.append(name)
        }
        for name in preferred {
            append(name)
        }
        append("main")
        for line in output.split(separator: "\n") {
            append(String(line))
        }
        return result
    }

    private static func cleaned(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private static func normalizedBranch(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "HEAD", trimmed != "origin", trimmed != "origin/HEAD" else { return nil }
        if trimmed.hasPrefix("origin/") {
            let stripped = String(trimmed.dropFirst("origin/".count))
            return stripped.isEmpty || stripped == "HEAD" ? nil : stripped
        }
        return trimmed
    }
}

/// A scope's diff as one read of a checkout: the files, the branch's commits, and the merge-base both were read
/// against, so a file's contents are read against the same base.
public struct DiffSnapshot: Hashable, Sendable {
    public var scope: DiffScope
    public var files: [FileDiff]
    public var commits: [CommitSummary]
    public var mergeBase: String
    public var base: DiffBase

    public init(
        scope: DiffScope, files: [FileDiff], commits: [CommitSummary], mergeBase: String, base: DiffBase = .main
    ) {
        self.scope = scope
        self.files = files
        self.commits = commits
        self.mergeBase = mergeBase
        self.base = base
    }
}

public extension Git {
    /// The diff of a worktree for `scope`, against the merge-base with `origin/<base>` (or `<base>`).
    static func diff(at path: String, scope: DiffScope, base: String, repo: Repo?) async throws -> [FileDiff] {
        try await snapshot(at: path, scope: scope, base: base, repo: repo).files
    }

    /// What the Diff tab shows for `scope`: the diff, files git does not track yet as additions (in the scopes that
    /// cover the working tree), and the branch's commits.
    @concurrent static func snapshot(
        at path: String,
        scope: DiffScope,
        base: String,
        repo: Repo?
    ) async throws -> DiffSnapshot {
        try await snapshot(at: path, scope: scope, base: DiffBase(branch: base, source: .fallback), repo: repo)
    }

    @concurrent static func snapshot(
        at path: String,
        scope: DiffScope,
        base: DiffBase,
        repo: Repo?
    ) async throws -> DiffSnapshot {
        let mergeBase = try await mergeBase(at: path, base: base)
        async let text = ProcessRunner.output(
            "git", ["-C", path] + scope.gitArguments(mergeBase: mergeBase), timeout: .seconds(30)
        )
        async let stagedNames = ProcessRunner.output(
            "git",
            ["-C", path, "diff", "--cached", "--name-only"],
            timeout: .seconds(10)
        )
        async let untrackedNames = scope.includesUntracked
            ? ProcessRunner.output(
                "git", ["-C", path, "ls-files", "--others", "--exclude-standard", "-z"], timeout: .seconds(15)
            )
            : ""
        async let commits = (try? Git.commits(at: path, since: mergeBase)) ?? []
        let staged = await Set(((try? stagedNames) ?? "").split(separator: "\n").map(String.init))
        var files = try await DiffParser.parse(text, repo: repo, staged: staged)
        let untracked = await ((try? untrackedNames) ?? "").split(separator: "\0").map(String.init)
        let known = Set(files.map(\.path))
        for name in untracked where !known.contains(name) {
            files.append(untrackedFile(name, in: path, repo: repo))
        }
        files.sort { $0.path < $1.path }
        return await DiffSnapshot(scope: scope, files: files, commits: commits, mergeBase: mergeBase, base: base)
    }

    /// The branch's `origin/<base>` upstream when it tracks a different branch on `origin` (e.g. a worktree branched
    /// off a feature branch before being pushed to a fork).
    @concurrent static func upstreamBase(at path: String) async -> String? {
        async let upstream = try? ProcessRunner.output(
            "git", ["-C", path, "rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}"],
            timeout: .seconds(5)
        )
        async let current = try? ProcessRunner.output(
            "git", ["-C", path, "branch", "--show-current"], timeout: .seconds(5)
        )
        guard let up = await upstream?.trimmingCharacters(in: .whitespacesAndNewlines),
              up.hasPrefix("origin/")
        else { return nil }
        let branch = String(up.dropFirst("origin/".count))
        let head = await current?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !branch.isEmpty, branch != "HEAD", branch != head else { return nil }
        return branch
    }

    /// Branches a user can diff against, ordered with `preferred` and `main` first, then most recently committed.
    @concurrent static func baseBranches(at path: String, preferred: [String] = []) async -> [String] {
        async let refs = try? ProcessRunner.output(
            "git",
            [
                "-C",
                path,
                "for-each-ref",
                "--sort=-committerdate",
                "--format=%(refname:short)",
                "refs/heads",
                "refs/remotes/origin",
            ],
            timeout: .seconds(10)
        )
        async let current = try? ProcessRunner.output(
            "git", ["-C", path, "branch", "--show-current"], timeout: .seconds(5)
        )
        let head = await current?.trimmingCharacters(in: .whitespacesAndNewlines)
        return await DiffBase.parseBranches(refs ?? "", current: head, preferred: preferred)
    }

    /// A file git does not track, as an addition of all its lines (git prints no diff for it).
    internal static func untrackedFile(_ name: String, in root: String, repo: Repo?) -> FileDiff {
        var file = FileDiff(
            repo: repo,
            path: name,
            oldPath: nil,
            status: .added,
            hunks: [],
            binary: false,
            staged: false
        )
        let url = URL(fileURLWithPath: root).appendingPathComponent(name)
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= FileContents.maxBytes, let data = try? Data(contentsOf: url) else { return file }
        if data.contains(0) {
            file.binary = true
            return file
        }
        var lines = String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
        if lines.last == "" { lines.removeLast() }
        guard !lines.isEmpty else { return file }
        file.hunks = [Hunk(
            header: "@@ -0,0 +1,\(lines.count) @@",
            oldStart: 0,
            newStart: 1,
            lines: lines.enumerated().map { index, text in
                DiffLine(kind: .added, oldNumber: nil, newNumber: index + 1, text: String(text))
            }
        )]
        return file
    }

    /// Commits on the branch since it left `base`, newest first.
    static func commits(at path: String, base: String) async throws -> [CommitSummary] {
        let since = try await mergeBase(at: path, base: base)
        return try await commits(at: path, since: since)
    }

    static func commits(at path: String, since: String) async throws -> [CommitSummary] {
        let log = try await ProcessRunner.output(
            "git", ["-C", path, "log", "--format=%h%x09%s", "\(since)..HEAD"], timeout: .seconds(15)
        )
        return log.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2 else { return nil }
            return CommitSummary(sha: String(parts[0]), subject: String(parts[1]))
        }
    }

    /// Resolves the merge-base between `HEAD` and `base`. When `base` carries GitHub's PR `baseRefOid` (`baseSHA`),
    /// compares that merge-base with the local `origin/<branch>` / `<branch>` merge-base and picks whichever is more
    /// recent (a descendant of the other). This avoids showing unrelated commits merged to `main` when local
    /// `origin/main` hasn't been fetched yet, while still honoring a newer local `origin/main` when present.
    internal static func mergeBase(at path: String, base: DiffBase) async throws -> String {
        let branchMB = await localMergeBase(at: path, candidates: ["origin/\(base.branch)", base.branch])
        let shaMB: String? = if let sha = base.baseSHA {
            await localMergeBase(at: path, candidates: [sha])
        } else {
            nil
        }
        switch (branchMB, shaMB) {
        case let (b?, s?) where b != s:
            return await isAncestor(b, of: s, at: path) ? s : b
        case let (b?, _):
            return b
        case let (nil, s?):
            return s
        case (nil, nil):
            return "HEAD"
        }
    }

    internal static func mergeBase(at path: String, base: String) async throws -> String {
        try await mergeBase(at: path, base: DiffBase(branch: base, source: .fallback))
    }

    private static func localMergeBase(at path: String, candidates: [String]) async -> String? {
        for candidate in candidates {
            if let sha = try? await ProcessRunner.output(
                "git",
                ["-C", path, "merge-base", "HEAD", candidate],
                timeout: .seconds(10)
            ) {
                let trimmed = sha.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return nil
    }

    private static func isAncestor(_ ancestor: String, of descendant: String, at path: String) async -> Bool {
        let result = try? await ProcessRunner.run(
            "git",
            ["-C", path, "merge-base", "--is-ancestor", ancestor, descendant],
            timeout: .seconds(10)
        )
        return result?.succeeded == true
    }
}
