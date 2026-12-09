import Foundation
import Observation
import Testing

import SearchAgent
@testable import Search

/// The agent half of Search, exercised with Swift Testing rather than XCTest.
///
/// ChildProcess, LineProcess, LoginShell, Pi and ChatAgent live in their own
/// target now (`Sources/SearchAgent`, in Swift 6's strict language mode), and
/// this suite is what says so from the test side: `import Testing` beside
/// `import XCTest` in one test target, `#expect` beside `XCTAssert`, with no
/// either-minds-the-other. What `@_exported import SearchAgent` in Chats.swift
/// means for Search's own files, `import SearchAgent` here says for the tests.
///
/// Serialized: `LoginShell.environmentForTests` is one value for the whole
/// process, and the tests that set it take turns with the ones in
/// LoginShellTests.swift.
@MainActor
@Suite("SearchAgent, in Swift 6", .serialized)
struct SearchAgentSwift6Tests {
    // MARK: - LineProcess.Lines

    /// A record that arrives seven bytes at a time is still one line, whole and
    /// in order, and every byte is looked at once: the search for its ending
    /// goes on from where it stopped, not from the start each time.
    @Test("a long line split across chunks arrives whole, each byte scanned once")
    func longLineAcrossChunks() {
        let record = "{\"text\":\"" + String(repeating: "x", count: 40 * 1024) + "\"}"
        let bytes = Array(record.utf8) + [0x0A]
        var lines = LineProcess.Lines()
        var found: [Data] = []
        for start in stride(from: 0, to: bytes.count, by: 7) {
            found += lines.take(Data(bytes[start..<min(start + 7, bytes.count)])).lines
        }
        #expect(found == [Data(record.utf8)])
        #expect(lines.remaining.isEmpty)
        #expect(lines.scannedBytes == bytes.count, "each byte is scanned once")
        #expect((try? JSONSerialization.jsonObject(with: found[0])) as? [String: Any] != nil)
    }

    /// A line with no ending past the cap is given up on, and the buffer with
    /// it; the bytes let go of are not read again, and a line after them is a
    /// line as any other.
    @Test("a line past the cap is given up on, and the one after it is not")
    func capIsAGivenUpLine() {
        var lines = LineProcess.Lines(maxLineBytes: 1024)
        let (none, over) = lines.take(Data(repeating: 0x41, count: 1000))
        #expect(!over)
        #expect(none.isEmpty)
        #expect(lines.remaining.count == 1000)

        let (more, tooLong) = lines.take(Data(repeating: 0x42, count: 100))
        #expect(tooLong, "1,100 bytes with no ending is past the 1,024 cap")
        #expect(more.isEmpty)
        #expect(lines.remaining.isEmpty)

        let (after, stillOver) = lines.take(Data("{\"ok\":true}\n".utf8))
        #expect(!stillOver)
        #expect(after == [Data("{\"ok\":true}".utf8)])

        // A line that has its ending and is past the cap is no more a record
        // than one still coming; one at the cap exactly is still a line.
        var whole = LineProcess.Lines(maxLineBytes: 1024)
        let (dropped, droppedOver) = whole.take(Data((String(repeating: "x", count: 1025) + "\n").utf8))
        #expect(droppedOver)
        #expect(dropped.isEmpty)

        var fine = LineProcess.Lines(maxLineBytes: 1024)
        let (kept, fineOver) = fine.take(Data((String(repeating: "y", count: 1024) + "\n").utf8))
        #expect(!fineOver)
        #expect(kept.map(\.count) == [1024])
    }

    // MARK: - LoginShell

    /// The environment a test gives is the environment agents get, as it is:
    /// no login shell is asked, and nothing is added to its PATH. That is the
    /// isolation LoginShellTests relies on, said here in Swift Testing's words.
    @Test("the environment a test gives is used untouched")
    func testEnvironmentIsIsolated() {
        let saved = LoginShell.environmentForTests
        defer { LoginShell.environmentForTests = saved }

        LoginShell.environmentForTests = ["PATH": "/nowhere/bin"]
        #expect(LoginShell.environment == ["PATH": "/nowhere/bin"])
        #expect(LoginShell.find("pi") == nil, "a PATH with nothing on it finds nothing")

        LoginShell.environmentForTests = nil
    }

    // MARK: - pi

    /// pi's own tools are off by its flags, whatever else it is started with:
    /// the half of Pi.swift that needs no program to check.
    @Test("pi is confined to Search's own tools")
    func piIsConfined() {
        let none = Pi.confined(tools: [])
        #expect(none.contains("--no-tools"))
        #expect(none.contains("--no-mcp"))
        #expect(none.contains("--no-skills"))

        let some = Pi.confined(tools: ["browser_open"])
        #expect(!some.contains("--no-tools"))
        #expect(some.contains("--tools"))
        #expect(some.contains("browser_open"))
        #expect(Pi.Model(provider: "ollama-cloud", id: "glm").key == "ollama-cloud/glm")
    }

    /// `PiProcess` came over from Search with nothing but its access changed,
    /// and it is still the link a chat holds pi by: the conformance is the one
    /// line Search keeps for it (Chats.swift).
    @Test("PiProcess is still a PiLink")
    func piProcessIsALink() {
        let process = PiProcess()
        let link: PiLink = process
        link.stop()
        #expect(link === process, "the conformance adds nothing: it is the process itself")
    }

    // MARK: - ChatAgent, AgentSays, AgentOption

    /// A chat's agent is a struct: what one holds, a copy of it can change
    /// without the other hearing of it.
    @Test("a ChatAgent is a value")
    func chatAgentIsAValue() async {
        let first = ChatAgent(name: "pi", start: { _, _, _ in StubLink() }, title: { _, _ in "A" })
        var second = first
        second.title = { _, _ in "B" }

        #expect(first.name == "pi")
        #expect(await first.title("words", nil) == "A")
        #expect(await second.title("words", nil) == "B")
    }

    /// What an agent says keeps its kind and its words, case by case.
    @Test("what an agent says keeps its kind and its words")
    func agentSaysKeepsItsPayload() {
        let said = AgentSays.text(id: "m1", kind: .thinking, text: "hm", whole: false, done: false)
        if case let .text(id, kind, text, whole, done) = said {
            #expect(id == "m1")
            #expect(kind == .thinking)
            #expect(text == "hm")
            #expect(!whole)
            #expect(!done)
        } else {
            Issue.record("a text came back as something else")
        }

        if case let .line(kind, text) = AgentSays.line(kind: .note, text: "Stopped.") {
            #expect(kind == .note)
            #expect(text == "Stopped.")
        } else {
            Issue.record("a line came back as something else")
        }
    }

    /// An option's chosen choice is the one it lists, by value; a copy's
    /// choice is its own.
    @Test("an option's chosen choice is the listed one")
    func optionChoice() {
        let option = AgentOption(
            id: "model", name: "Model", category: .model, current: "b",
            choices: [
                AgentOption.Choice(value: "a", name: "A", group: "one"),
                AgentOption.Choice(value: "b", name: "B"),
            ])
        #expect(option.chosen?.name == "B")
        #expect(option.chosen?.group == nil)

        var other = option
        other.current = "a"
        #expect(other.chosen?.group == "one")
        #expect(option.current == "b", "a copy's choice is the copy's")
    }

    // MARK: - Agents, observed

    /// Settings' toggle binding asks `isHidden` and nothing else, and what is
    /// hidden is written down in the settings, not in an observable property:
    /// the revision `isHidden` reads is what carries the change to the view.
    /// Without it the toggle never heard of the `hide` that set it.
    @Test("a view that only asked isHidden hears of a hide")
    func hidingIsObservable() {
        TestWorld.enter()
        let agents = Agents.shared
        let id = "observable.\(UUID().uuidString)"
        agents.hide(id, false)
        defer { agents.hide(id, false) }

        let heard = Mark()
        withObservationTracking {
            _ = agents.isHidden(id)
        } onChange: {
            heard.set()
        }
        #expect(!heard.isSet, "nothing has changed yet")

        agents.hide(id, true)
        #expect(heard.isSet, "a view that read isHidden is told the moment hide runs")
        #expect(agents.isHidden(id))
    }

    // MARK: - LineProcess, on another thread

    /// `running` is the one word about the program another thread can ask
    /// for (a chat's menu does), and `ended` writes `pid` under the lock: read
    /// it without the lock and a Swift 6 race is what it is. Asked while the
    /// program is exiting, every read is whole — the last ones say it has
    /// gone — and nothing crashes under Thread Sanitizer.
    @Test("running can be read on other threads while the program ends")
    func runningIsReadUnderTheLock() throws {
        // Hold the child on stdin until all reader threads are spinning, so
        // `running == true` and concurrent reads across exit are deterministic.
        let child = try ChildProcess.spawn("/bin/sh", ["-c", "printf '{\"ready\":true}\\n'; read _; exit 0"],
                                           in: URL(fileURLWithPath: NSTemporaryDirectory()),
                                           environment: [:], bridge: false)
        let process = LineProcess()
        let ready = DispatchSemaphore(value: 0)
        let ended = DispatchSemaphore(value: 0)
        process.onLine = { line in
            if (line as? [String: Any])?["ready"] as? Bool == true { ready.signal() }
        }
        process.onEnd = { _ in ended.signal() }
        process.start(child)
        #expect(ready.wait(timeout: .now() + 10) == .success, "the child signaled ready")
        #expect(process.running, "still running while held on stdin")

        let stop = Mark()
        let readers = DispatchGroup()
        let started = DispatchSemaphore(value: 0)
        for _ in 0..<4 {
            readers.enter()
            DispatchQueue.global().async {
                _ = process.running
                started.signal()
                while !stop.isSet { _ = process.running }
                readers.leave()
            }
        }
        for _ in 0..<4 {
            #expect(started.wait(timeout: .now() + 10) == .success, "reader thread started")
        }
        #expect(process.send(["go": true]), "released child stdin")
        #expect(ended.wait(timeout: .now() + 10) == .success, "the program ended")
        // Past the end, and past the reads racing it: still whole, and false.
        for _ in 0..<100_000 { _ = process.running }
        #expect(!process.running, "it has gone")
        stop.set()
        readers.wait()
    }

    /// A chat draws its lines with the kinds an agent names them by: one type,
    /// said in both places.
    @Test("a chat's item kind is the agent's kind")
    func itemKindIsTheAgentsKind() {
        #expect(Chat.Item.Kind.assistant == AgentTextKind.assistant)
        #expect(Chat.Item(id: "x", kind: .note, text: "Stopped.").kind == .note)
    }
}

/// A flag two threads share: set by one, asked by another.
private final class Mark: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set() { lock.lock(); value = true; lock.unlock() }
}

/// A link that does nothing: what an agent's `start` hands back when the test
/// only wants to look at the `ChatAgent` around it.
@MainActor
private final class StubLink: AgentLink {
    func prompt(_ text: String) async throws {}
    func cancel() {}
    func set(_ option: String, to value: String) async throws {}
    func name(_ title: String) {}
    func stop() {}
}
