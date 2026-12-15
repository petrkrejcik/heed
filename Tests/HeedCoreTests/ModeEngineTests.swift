@testable import HeedCore
import Testing

private func engine() -> ModeEngine {
    let built = Keymaps.build()
    #expect(built.problems.isEmpty)
    return ModeEngine(keymaps: built.keymaps, scoped: built.scoped)
}

private func press(_ engine: inout ModeEngine, _ notation: String) -> [ModeEngine.Outcome] {
    // swiftlint:disable:next force_try
    try! KeyNotation.parse(notation).map { engine.handle($0) }
}

struct KeyNotationTests {
    @Test func parsesPlainAndBracketedKeys() throws {
        #expect(try KeyNotation.parse("gg") == [KeyStroke("g"), KeyStroke("g")])
        #expect(try KeyNotation.parse("<C-w>v") == [KeyStroke("w", .control), KeyStroke("v")])
        #expect(try KeyNotation.parse("<C-W>") == [KeyStroke("w", .control)])
        #expect(try KeyNotation.parse("<D-/>") == [KeyStroke("/", .command)])
        #expect(try KeyNotation.parse("<C-\\>") == [KeyStroke("\\", .control)])
        #expect(try KeyNotation.parse("<esc>") == [.escape])
        #expect(try KeyNotation.parse("<lt>") == [KeyStroke("<")])
    }

    @Test func roundTrips() throws {
        for notation in ["gg", "<C-w>v", "''", "<D-1>", "<CR>", "<S-Tab>", "]p"] {
            #expect(try KeyNotation.format(KeyNotation.parse(notation)) == notation)
        }
    }

    @Test func rejectsUnknownNames() {
        #expect(throws: KeyNotation.ParseError.self) { try KeyNotation.parse("<Nope>") }
        #expect(throws: KeyNotation.ParseError.self) { try KeyNotation.parse("<X-a>") }
    }

    @Test func glyphs() throws {
        #expect(try KeyNotation.parse("<C-w>")[0].glyph == "⌃w")
        #expect(try KeyNotation.parse("<D-/>")[0].glyph == "⌘/")
    }
}

struct KeymapTests {
    @Test func prefixesWait() throws {
        var keymap = Keymap()
        try keymap.bind(KeyNotation.parse("gg"), to: "row.first")
        #expect(try keymap.lookup(KeyNotation.parse("g")) == .prefix)
        #expect(try keymap.lookup(KeyNotation.parse("gg")) == .command("row.first"))
        #expect(try keymap.lookup(KeyNotation.parse("gx")) == .none)
    }

    @Test func shadowingIsRejectedBothWays() throws {
        var keymap = Keymap()
        try keymap.bind(KeyNotation.parse("gg"), to: "row.first")
        #expect(throws: Keymap.BindError.self) { try keymap.bind(KeyNotation.parse("g"), to: "x") }
        var other = Keymap()
        try other.bind(KeyNotation.parse("g"), to: "x")
        #expect(throws: Keymap.BindError.self) { try other.bind(KeyNotation.parse("gg"), to: "y") }
    }

    @Test func copiesDoNotShareEdits() throws {
        var first = Keymap()
        try first.bind(KeyNotation.parse("gg"), to: "a")
        var second = first
        try second.bind(KeyNotation.parse("gt"), to: "b")
        #expect(try first.lookup(KeyNotation.parse("gt")) == .none)
        #expect(try second.lookup(KeyNotation.parse("gt")) == .command("b"))
    }
}

struct ModeEngineTests {
    @Test func countsApplyToTheNextCommand() {
        var engine = engine()
        let outcomes = press(&engine, "3j")
        #expect(outcomes == [.pending, .run(CommandInvocation(name: "row.next", count: 3))])
        #expect(engine.pendingDisplay.isEmpty)
    }

    @Test func multiKeySequencesShowWhatIsPending() {
        var engine = engine()
        #expect(press(&engine, "2<C-w>") == [.pending, .pending])
        #expect(engine.pendingDisplay == "2<C-w>")
        #expect(press(&engine, "v") == [.run(CommandInvocation(name: "pane.split.right", count: 2))])
    }

    @Test func argumentsComeFromTheBinding() {
        var engine = engine()
        #expect(press(&engine, "'3").last == .run(CommandInvocation(name: "pin.jump", arguments: ["3"])))
    }

    @Test func escapeClearsPendingFirst() {
        var engine = engine()
        _ = press(&engine, "g")
        #expect(engine.handle(.escape) == .cleared)
        #expect(engine.handle(.escape) == .run(CommandInvocation(name: "overlay.close")))
    }

    @Test func unboundSequencesClear() throws {
        var engine = engine()
        #expect(try press(&engine, "gq") == [.pending, .unbound(KeyNotation.parse("gq"))])
        #expect(engine.pendingDisplay.isEmpty)
    }

    @Test func insertPassesEverythingButTheEscapeChord() {
        var engine = engine()
        _ = press(&engine, "i")
        #expect(engine.mode == .insert)
        #expect(press(&engine, "jk:<Esc>") == [.terminal, .terminal, .terminal, .terminal])
        #expect(press(&engine, "<C-\\>") == [.run(CommandInvocation(name: "mode.normal"))])
        #expect(engine.mode == .normal)
    }

    @Test func helpWorksInInsert() {
        var engine = engine()
        engine.enter(.insert)
        #expect(press(&engine, "?") == [.terminal])
        #expect(press(&engine, "<D-/>") == [.run(CommandInvocation(name: "overlay.help"))])
    }

    @Test func commandModeFeedsText() {
        var engine = engine()
        _ = press(&engine, ":")
        #expect(engine.mode == .command)
        #expect(press(&engine, "pr") == [.text(KeyStroke("p")), .text(KeyStroke("r"))])
        #expect(press(&engine, "<CR>") == [.run(CommandInvocation(name: "command.submit"))])
    }
}

struct ContinuationTests {
    @Test func pendingPrefixesListWhatCanFollow() throws {
        var engine = engine()
        #expect(engine.continuations.isEmpty)
        _ = press(&engine, "<C-w>")
        let next = engine.continuations.map { KeyNotation.format($0.rest) }
        #expect(next.contains("v") && next.contains("s") && next.contains("z"))
        #expect(engine.continuations.first { KeyNotation.format($0.rest) == "v" }?.command == "pane.split.right")
        _ = engine.handle(.escape)
        #expect(engine.continuations.isEmpty)
    }

    @Test func viewBindingsWinOverTheModesOwn() {
        var engine = engine()
        engine.scope = "diff"
        _ = press(&engine, "z")
        let rows = Dictionary(uniqueKeysWithValues: engine.continuations
            .map { (KeyNotation.format($0.rest), $0.command) })
        #expect(rows["g"] == "diff.group.toggle")
    }
}

struct ScopedKeyTests {
    @Test func scopedBindingsApplyOnlyInTheirView() {
        var engine = engine()
        #expect(press(&engine, "r") == [.unbound([KeyStroke("r")])])
        #expect(press(&engine, "o") == [.run(CommandInvocation(name: "scratch.new"))])
        #expect(press(&engine, "O") == [.run(CommandInvocation(name: "task.new"))])
        engine.scope = "inbox"
        #expect(press(&engine, "r") == [.run(CommandInvocation(name: "github.sync"))])
        // o still starts a scratch conversation, O still makes a named task.
        #expect(press(&engine, "o") == [.run(CommandInvocation(name: "scratch.new"))])
        #expect(press(&engine, "O") == [.run(CommandInvocation(name: "task.new"))])
        #expect(press(&engine, "j") == [.run(CommandInvocation(name: "row.next"))])
    }

    @Test func oneKeyOneMeaning() {
        // o is always a new scratch chat, O is a named task, s starts one from what you picked, and m pins.
        #expect(DefaultKeys.normal.contains { $0 == ("o", "scratch.new") })
        #expect(DefaultKeys.normal.contains { $0 == ("O", "task.new") })
        #expect(DefaultKeys.normal.contains { $0 == ("<D-n>", "scratch.new") })
        #expect(DefaultKeys.insert.contains { $0 == ("<D-n>", "scratch.new") })
        #expect(DefaultKeys.normal.contains { $0 == ("m", "task.pin") })
        for (scope, table) in DefaultKeys.scoped {
            for (keys, command) in table {
                #expect(keys != "o", "o in \(scope) is \(command)")
                if keys == "s" { #expect(command == "items.start", "s in \(scope) is \(command)") }
            }
        }
    }

    @Test func removedKeysAreGone() {
        // History (x, dd), Repos and import went with their views. dd is back as Done (asks), O is named new task.
        let normal = Set(DefaultKeys.normal.map(\.0))
        for keys in ["x", "gh", "gr", "zz", "]p", "[p", "gU"] {
            #expect(!normal.contains(keys), "\(keys) is still bound")
        }
        #expect(DefaultKeys.normal.contains { $0 == ("dd", "task.status done") })
        for scope in ["sessions", "repos", "history"] {
            #expect(DefaultKeys.scoped[scope] == nil, "\(scope) still has keys")
        }
    }
}

struct RowGroupTests {
    @Test func bracesMoveByGroupLikeParagraphs() {
        let keys = ["pinned", "pinned", "needs", "working", "working", "parked"]
        #expect(RowGroups.next(keys, from: 0) == 2)
        #expect(RowGroups.next(keys, from: 3) == 5)
        #expect(RowGroups.next(keys, from: 5) == nil)
        // { goes to the start of this group first, then to the previous one.
        #expect(RowGroups.previous(keys, from: 4) == 3)
        #expect(RowGroups.previous(keys, from: 3) == 2)
        #expect(RowGroups.previous(keys, from: 2) == 0)
        #expect(RowGroups.previous(keys, from: 0) == nil)
        #expect(RowGroups.next([], from: 0) == nil)
    }
}

struct KeymapsTests {
    @Test func defaultsHaveNoProblems() {
        #expect(Keymaps.build().problems.isEmpty)
    }

    @Test func overridesReplaceUnbindAndReport() throws {
        let built = Keymaps.build(overrides: [
            .normal: [("gs", ""), ("J", "row.next"), ("g", "row.first"), ("gz", "nope")],
            .insert: [("ab", "mode.normal")],
        ])
        let normal = try #require(built.keymaps[.normal])
        #expect(try normal.lookup(KeyNotation.parse("gs")) == .none)
        #expect(try normal.lookup(KeyNotation.parse("J")) == .command("row.next"))
        #expect(built.problems.map(\.keys) == ["g", "gz", "ab"])
    }

    @Test func insertEscapeIsConfigurable() throws {
        let built = Keymaps.build(insertEscape: "<C-g>")
        let insert = try #require(built.keymaps[.insert])
        #expect(try insert.lookup(KeyNotation.parse("<C-g>")) == .command("mode.normal"))
        #expect(try insert.lookup(KeyNotation.parse("<C-\\>")) == .none)
    }
}

struct HookCommandLineTests {
    @Test func parsesEachVerb() throws {
        #expect(try HookCommandLine.parse(["state", "blocked", "--reason", "Bash(dotnet publish)"])
            == [.state(.blocked, reason: "Bash(dotnet publish)")])
        #expect(try HookCommandLine.parse(["pr", "add", "https://github.com/o/r/pull/1"])
            == [.prAdd(url: "https://github.com/o/r/pull/1")])
        #expect(try HookCommandLine.parse(["command-exit", "0"]) == [.commandExit(code: 0)])
        #expect(try HookCommandLine.parse(["agent-session", "claude", "abc"]) == [.agentSession(
            id: "abc",
            agent: "claude"
        )])
        #expect(throws: HookCommandLine.UsageError.self) { try HookCommandLine.parse(["state", "sleepy"]) }
    }

    @Test func messagesRoundTripAsOneLine() throws {
        let message = HookMessage(session: "t1", pane: "t1-agent", kind: .state(.asking, reason: "3 questions"))
        let line = try message.encodedLine()
        #expect(line.last == 0x0A)
        #expect(line.dropLast().contains(0x0A) == false)
        let decoded = try HookMessage.decode(line: line.dropLast())
        #expect(decoded.kind == message.kind)
        #expect(decoded.pane == "t1-agent")
    }
}

struct InsertEscapeTests {
    @Test func shiftEscapeLeavesInsertAndPlainEscapeReachesTheTerminal() {
        let built = Keymaps.build(insertEscape: "<C-]>")
        #expect(built.problems.isEmpty)
        let insert = built.keymaps[.insert]
        #expect(insert?.lookup([KeyStroke("Esc", .shift)]) == .command("mode.normal"))
        #expect(insert?.lookup([KeyStroke("]", .control)]) == .command("mode.normal"))
        #expect(insert?.lookup([KeyStroke("\\", .control)]) == Keymap.Lookup.none)
        #expect(insert?.lookup([.escape]) == Keymap.Lookup.none)
    }
}

struct ViewBindingClashTests {
    @Test func defaultsHaveNoClashes() {
        #expect(Keymaps.build().problems.isEmpty)
    }

    @Test func controlTabSwitchesTabsInNormalAndInsert() {
        var engine = engine()
        // ⌃⇧Tab arrives as Tab with control and shift (a named key keeps its shift).
        #expect(engine.handle(KeyStroke("Tab", .control)) == .run(CommandInvocation(name: "tab.next")))
        #expect(engine.handle(KeyStroke("Tab", [.control, .shift])) == .run(CommandInvocation(name: "tab.prev")))
        engine.enter(.insert)
        #expect(engine.handle(KeyStroke("Tab", [.control, .shift])) == .run(CommandInvocation(name: "tab.prev")))
        #expect(engine.handle(KeyStroke("Tab", .control)) == .run(CommandInvocation(name: "tab.next")))
        #expect(engine.handle(KeyStroke("Tab")) == .terminal)
    }

    @Test func commandShiftBracketsSwitchTasks() {
        var engine = engine()
        // ⌘⇧] arrives as ⌘} (macOS keeps shift in the character).
        #expect(engine.handle(KeyStroke("}", .command)) == .run(CommandInvocation(name: "task.next")))
        #expect(engine.handle(KeyStroke("{", .command)) == .run(CommandInvocation(name: "task.prev")))
        #expect(engine.handle(KeyStroke("}")) == .run(CommandInvocation(name: "group.next")))
        engine.enter(.insert)
        #expect(engine.handle(KeyStroke("}", .command)) == .run(CommandInvocation(name: "task.next")))
        #expect(engine.handle(KeyStroke("{")) == .terminal)
    }

    @Test func visualActsOnTheSelectedItems() {
        let built = Keymaps.build()
        var engine = ModeEngine(keymaps: built.keymaps, scoped: built.scoped)
        engine.scope = "inbox"
        engine.enter(.visual)
        #expect(engine.handle(KeyStroke("s")) == .run(CommandInvocation(name: "items.start")))
        #expect(engine.handle(KeyStroke("x")) == .run(CommandInvocation(name: "items.read")))
    }

    @Test func aViewBindingMayNotHideANormalKey() {
        let built = Keymaps.build(scopedOverrides: ["inbox": [("iw", "items.read"), ("g", "items.read")]])
        let messages = built.problems.map(\.message)
        #expect(messages.contains { $0.contains("starts with i, which is mode.insert") })
        #expect(messages.contains { $0.contains("would hide") })
        // Neither was bound: i stays immediate, g still leads.
        #expect(built.scoped["inbox"]?.lookup([KeyStroke("i")]) == Keymap.Lookup.none)
    }
}
