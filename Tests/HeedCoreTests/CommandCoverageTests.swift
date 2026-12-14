import Foundation
@testable import HeedCore
import Testing

/// Every command is a promise: `:` completes it, `?` lists it, config can bind it. The app's `perform` must answer
/// each one, or it falls through to "not built yet" (as `gU` and VISUAL pin once did). The app target cannot be
/// linked here, so this reads its source.
struct CommandCoverageTests {
    @Test func theAppHandlesEveryCommand() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(
            contentsOf: root.appendingPathComponent("Sources/HeedApp/Model/AppModel.swift"), encoding: .utf8
        )
        let start = try #require(source.range(of: "func perform(_ command: CommandInvocation) {"))
        let end = try #require(source.range(of: "not built yet", range: start.upperBound ..< source.endIndex))
        let perform = source[start.upperBound ..< end.lowerBound]
        for spec in Commands.all {
            #expect(perform.contains("\"\(spec.name)\""), "\(spec.name) is not handled by AppModel.perform")
        }
    }

    @Test func aliasesNameRealCommands() {
        for line in [
            "new",
            "scratch",
            "chat",
            "promote My task",
            "close",
            "pr 12",
            "tasks",
            "inbox",
            "help",
            "q",
            "task x",
            "status done",
            "tag",
            "tags chat-input bug-bash",
            "tag clear",
            "pin",
            "review 1",
            "worktree",
        ] {
            let name = CommandAliases.resolve(line).name
            #expect(Commands.spec(name) != nil, "\(line) → \(name)")
        }
        for alias in CommandAliases.all {
            #expect(Commands.spec(alias.target) != nil, "alias \(alias.name) → unknown \(alias.target)")
        }
    }

    @Test func completionFindsAliasesWithArgumentsAndDeduplicates() {
        // Exact alias match surfaces first with its argument hint, without duplicating the canonical command.
        let review = Commands.complete("review")
        #expect(review.first?.name == "review")
        #expect(review.first?.arguments == "<number>")
        #expect(!review.contains { $0.name == "task.review" })

        // Prefix match on an alias like :worktree or :keepwarm returns that alias first without duplicating canonical.
        let keepwarm = Commands.complete("keep")
        #expect(keepwarm.first?.name == "keepwarm")
        #expect(keepwarm.first?.arguments == "[on|off]")
        #expect(!keepwarm.contains { $0.name == "cache.keepWarm" })

        let worktree = Commands.complete("work")
        #expect(worktree.first?.name == "worktree")
        #expect(!worktree.contains { $0.name == "task.worktree" })

        // :diff ranks the alias `diff` ahead of `diff.*` subcommands, without repeating `tab.diff`.
        let diff = Commands.complete("diff")
        #expect(diff.first?.name == "diff")
        #expect(diff.contains { $0.name == "diff.base" })
        #expect(!diff.contains { $0.name == "tab.diff" })

        // :pr shows its custom `<number>` hint.
        let pr = Commands.complete("pr")
        #expect(pr.first?.name == "pr")
        #expect(pr.first?.arguments == "<number>")

        // Canonical prefix still works.
        let canonical = Commands.complete("task.r")
        #expect(canonical.map(\.name) == ["task.review"])

        // Substring match finds commands by name or summary (case-insensitive).
        let obsidian = Commands.complete("Obsidian")
        #expect(obsidian.contains { $0.name == "note.obsidian" })
    }
}
