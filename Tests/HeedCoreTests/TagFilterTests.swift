@testable import HeedCore
import Testing

struct TagFilterTests {
    private let sampleTasks: [WorkTask] = [
        WorkTask(id: "t1", title: "Kibana main", tags: []),
        WorkTask(id: "t2", title: "Chat input undo", tags: ["chat-input", "bug-bash"]),
        WorkTask(id: "t3", title: "Keep scroll", tags: ["chat-input"]),
        WorkTask(id: "t4", title: "List flickers", tags: ["bug-bash"]),
        WorkTask(id: "t5", title: "SSE batching", tags: ["streaming"]),
    ]

    @Test func emptyFilterMatchesEverything() {
        let filter = TagFilter()
        #expect(filter.isEmpty)
        #expect(sampleTasks.allSatisfy(filter.matches))
    }

    @Test func singleTagMatchesCaseInsensitivelyAndStripsHash() {
        var filter = TagFilter()
        filter.toggle("#Chat-Input ")
        #expect(filter.tags == ["Chat-Input"])
        #expect(filter.contains("chat-input"))
        #expect(filter.contains("#CHAT-INPUT"))
        let matched = sampleTasks.filter(filter.matches).map(\.id)
        #expect(matched == ["t2", "t3"])
    }

    @Test func multipleTagsUseAndSemantics() {
        var filter = TagFilter(["chat-input"])
        filter.add("bug-bash")
        #expect(filter.tags == ["chat-input", "bug-bash"])
        let matched = sampleTasks.filter(filter.matches).map(\.id)
        #expect(matched == ["t2"])

        // Adding a tag that no task shares with the active ones yields empty.
        filter.add("streaming")
        #expect(sampleTasks.filter(filter.matches).isEmpty)

        // Removing streaming restores t2.
        filter.toggle("STREAMING")
        #expect(sampleTasks.filter(filter.matches).map(\.id) == ["t2"])
    }

    @Test func optionsComputeTotalsAndLiveAndMatchingCounts() {
        // No filter: matching equals total, sorted by total desc then name asc.
        let all = TagFilter.options(in: sampleTasks, filter: TagFilter())
        #expect(all.map(\.tag) == ["bug-bash", "chat-input", "streaming"])
        #expect(all.map(\.total) == [2, 2, 1])
        #expect(all.map(\.matching) == [2, 2, 1])
        #expect(all.allSatisfy { !$0.selected })

        // With `chat-input` selected: `bug-bash` still matches 1 (t2), `streaming` matches 0.
        let filtered = TagFilter.options(in: sampleTasks, filter: TagFilter(["chat-input"]))
        let byTag = Dictionary(uniqueKeysWithValues: filtered.map { ($0.tag, $0) })
        #expect(byTag["chat-input"] == TagFilter.Option(tag: "chat-input", total: 2, matching: 2, selected: true))
        #expect(byTag["bug-bash"] == TagFilter.Option(tag: "bug-bash", total: 2, matching: 1, selected: false))
        #expect(byTag["streaming"] == TagFilter.Option(tag: "streaming", total: 1, matching: 0, selected: false))
    }

    @Test func optionsRetainSelectedTagEvenWhenNoTasksCarryIt() {
        let options = TagFilter.options(in: sampleTasks, filter: TagFilter(["orphan-tag"]))
        let orphan = options.first { $0.tag == "orphan-tag" }
        #expect(orphan == TagFilter.Option(tag: "orphan-tag", total: 0, matching: 0, selected: true))
    }

    @Test func pickerSingleReturnTogglesAndCloses() {
        let options = TagFilter.options(in: sampleTasks, filter: TagFilter())
        var picker = TagPicker(options: options)
        #expect(picker.handle(KeyStroke("j", .control)) == .handled)
        #expect(picker.cursor == 1)
        #expect(picker.handle(KeyStroke("CR")) == .toggleAndClose("chat-input"))
    }

    @Test func pickerSpaceTogglesMultipleAndReturnCloses() {
        let options = TagFilter.options(in: sampleTasks, filter: TagFilter())
        var picker = TagPicker(options: options)
        #expect(picker.handle(KeyStroke("Space")) == .toggle("bug-bash"))
        #expect(picker.handle(KeyStroke("Down")) == .handled)
        #expect(picker.handle(KeyStroke("Space")) == .toggle("chat-input"))
        // After interacting with Space and empty query, CR finishes and closes without toggling again.
        #expect(picker.handle(KeyStroke("CR")) == .close)
    }

    @Test func pickerSearchNarrowsAndClearResets() {
        let options = TagFilter.options(in: sampleTasks, filter: TagFilter(["bug-bash"]))
        var picker = TagPicker(options: options)
        for char in "str" {
            #expect(picker.handle(KeyStroke(String(char))) == .handled)
        }
        #expect(picker.rows.map(\.tag) == ["streaming"])
        #expect(picker.handle(KeyStroke("CR")) == .toggleAndClose("streaming"))

        #expect(picker.handle(KeyStroke("u", .control)) == .handled)
        #expect(picker.query.isEmpty)
        #expect(picker.rows.count == 3)
        #expect(picker.handle(KeyStroke("x", .control)) == .clear)
        #expect(picker.handle(.escape) == .close)
    }

    @Test func pickerUpdateKeepsCursorOnSameTag() {
        var options = TagFilter.options(in: sampleTasks, filter: TagFilter())
        var picker = TagPicker(options: options)
        _ = picker.handle(KeyStroke("Down"))
        #expect(picker.rows[picker.cursor].tag == "chat-input")

        options = TagFilter.options(in: sampleTasks, filter: TagFilter(["chat-input"]))
        picker.update(options: options)
        #expect(picker.rows[picker.cursor].tag == "chat-input")
    }
}
