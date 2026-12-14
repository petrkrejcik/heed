/// Short forms accepted on the `:` line, mapped onto canonical command names: `:new <title>`, `:pr 2841`. Anything
/// else is taken as a command name as typed. One table powers both execution (`resolve`) and `:` completion.
public enum CommandAliases {
    public struct Alias: Sendable, Equatable {
        public let name: String
        public let target: String
        /// Arguments prepended ahead of whatever the user types (e.g. `pr` → `open.reader ["pr", ...]`).
        public let fixedArguments: [String]
        /// Whether this alias drops trailing arguments (like `:help`, `:diff`, `:q`).
        public let dropsArguments: Bool
        /// Override for the completion arguments hint when it differs from `target`'s (`.some(nil)` clears it).
        public let argumentsOverride: String??
        /// Override for the completion summary when the alias fixes an argument (e.g. `:inbox`, `:pr`).
        public let summaryOverride: String?

        public init(
            _ name: String,
            target: String,
            fixedArguments: [String] = [],
            dropsArguments: Bool = false,
            arguments: String?? = nil,
            summary: String? = nil
        ) {
            self.name = name
            self.target = target
            self.fixedArguments = fixedArguments
            self.dropsArguments = dropsArguments
            argumentsOverride = arguments
            summaryOverride = summary
        }

        /// Completion spec shown in the `:` list under the alias's own name.
        public func spec(for targetSpec: CommandSpec) -> CommandSpec {
            let args: String? = switch argumentsOverride {
            case let .some(override): override
            case .none: dropsArguments ? nil : targetSpec.arguments
            }
            return CommandSpec(name, summaryOverride ?? targetSpec.summary, targetSpec.group, arguments: args)
        }

        /// Deduplication key shared with the canonical command it maps to (differentiated when `fixedArguments` pins
        /// a specific sub-action like `view inbox` vs `view prs`).
        public var actionKey: String {
            "\(target)|\(fixedArguments.joined(separator: " "))"
        }
    }

    public static let all: [Alias] = [
        .init("new", target: "task.new"),
        .init("scratch", target: "scratch.new"),
        .init("chat", target: "scratch.new"),
        .init("promote", target: "task.promote"),
        .init("close", target: "scratch.close"),
        .init("task", target: "task.open"),
        .init("status", target: "task.status"),
        .init("tag", target: "task.tags"),
        .init("tags", target: "task.tags"),
        .init("pin", target: "task.pin"),
        .init("section", target: "section.toggle"),
        .init("theme", target: "theme.toggle"),
        .init("keepwarm", target: "cache.keepWarm"),
        .init("review", target: "task.review"),
        .init("worktree", target: "task.worktree"),
        .init(
            "pr", target: "open.reader", fixedArguments: ["pr"], arguments: .some("<number>"),
            summary: "open a pull request by number"
        ),
        .init("help", target: "overlay.help", dropsArguments: true),
        .init("diff", target: "tab.diff", dropsArguments: true),
        .init("note", target: "note.pick"),
        .init("files", target: "tab.files"),
        .init("file", target: "tab.files"),
        .init("quit", target: "app.quit", dropsArguments: true),
        .init("q", target: "app.quit", dropsArguments: true),
        .init(
            "tasks",
            target: "view",
            fixedArguments: ["tasks"],
            arguments: .some(nil),
            summary: "open the Tasks view"
        ),
        .init(
            "inbox",
            target: "view",
            fixedArguments: ["inbox"],
            arguments: .some(nil),
            summary: "open the Inbox view"
        ),
        .init(
            "issues", target: "view", fixedArguments: ["issues"], arguments: .some(nil), summary: "open the Issues view"
        ),
        .init("prs", target: "view", fixedArguments: ["prs"], arguments: .some(nil), summary: "open the PRs view"),
    ]

    private static let byName: [String: Alias] = Dictionary(uniqueKeysWithValues: all.map { ($0.name, $0) })

    public static func resolve(_ line: String) -> CommandInvocation {
        let typed = CommandInvocation(parsing: line)
        guard let alias = byName[typed.name] else { return typed }
        let args = alias.dropsArguments ? alias.fixedArguments : alias.fixedArguments + typed.arguments
        return CommandInvocation(name: alias.target, arguments: args)
    }
}
