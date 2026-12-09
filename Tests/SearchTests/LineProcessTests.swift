import Foundation
import XCTest
@testable import Search

/// How a program is held and let go of: its stdin written without blocking the
/// caller, and a dropped one reaped (LineProcess.swift).
@MainActor
final class LineProcessTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("line-process-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// A program that never reads its stdin, with a pipe that soon fills: the
    /// writes wait on the process's own queue, not the caller's.
    func testSendDoesNotBlockOnAFullPipe() async throws {
        let child = try ChildProcess.spawn("/bin/sleep", ["30"], in: folder, environment: [:], bridge: false)
        let process = LineProcess()
        let ended = expectation(description: "it ended")
        process.onEnd = { _ in ended.fulfill() }
        process.start(child)

        let began = Date()
        for _ in 0..<20 {
            XCTAssertTrue(process.send(["line": String(repeating: "x", count: 64 * 1024)]))
        }
        XCTAssertLessThan(Date().timeIntervalSince(began), 1)

        process.stop(grace: 0.2)
        await fulfillment(of: [ended], timeout: 5)
    }

    /// A connection dropped before its program ended still reaps it: none of
    /// the pids is left behind, as a zombie would be.
    func testADroppedProcessIsReaped() async throws {
        var pids: [pid_t] = []
        for _ in 0..<20 {
            let child = try ChildProcess.spawn("/bin/sleep", ["30"], in: folder, environment: [:], bridge: false)
            pids.append(child.pid)
            drop(child)
        }
        try? await Task.sleep(for: .seconds(5))
        for pid in pids {
            XCTAssertNotEqual(kill(pid, 0), 0, "pid \(pid) is still there")
        }
    }

    /// A LineProcess made and dropped at once: its deinit signals the program
    /// and hands it to a background wait.
    private func drop(_ child: ChildProcess) {
        let process = LineProcess()
        process.start(child)
    }

    // MARK: - lines

    /// A record that arrives ten bytes at a time is still one line, whole and
    /// in order, and every byte is looked at once: the search for its ending
    /// goes on from where it stopped, not from the start each time.
    func testALongRecordSplitAcrossManyChunksArrivesWhole() throws {
        let payload = String(repeating: "x", count: 100 * 1024)
        let record = "{\"text\":\"\(payload)\"}"
        let bytes = Array(record.utf8) + [0x0A]
        var lines = LineProcess.Lines()
        var found: [Data] = []
        for start in stride(from: 0, to: bytes.count, by: 10) {
            found += lines.take(Data(bytes[start..<min(start + 10, bytes.count)])).lines
        }
        XCTAssertEqual(found, [Data(record.utf8)])
        XCTAssertNotNil(try JSONSerialization.jsonObject(with: found[0]) as? [String: Any])
        XCTAssertTrue(lines.remaining.isEmpty)
        XCTAssertEqual(lines.scannedBytes, bytes.count, "each byte is scanned once")
    }

    /// Several lines in one chunk and a last one only begun: the whole ones
    /// come out without their endings, and the begun one waits for the rest.
    func testLinesInOneChunkAndTheOneStillComing() {
        var lines = LineProcess.Lines()
        let (first, tooLong) = lines.take(Data("{\"a\":1}\r\n\n{\"b\":2}\n{\"c\":".utf8))
        XCTAssertFalse(tooLong)
        XCTAssertEqual(first, [Data("{\"a\":1}".utf8), Data("{\"b\":2}".utf8)])
        XCTAssertEqual(lines.remaining, Data("{\"c\":".utf8))

        let (second, _) = lines.take(Data("3}\n".utf8))
        XCTAssertEqual(second, [Data("{\"c\":3}".utf8)])
        XCTAssertTrue(lines.remaining.isEmpty)
        XCTAssertEqual(lines.scannedBytes, "{\"a\":1}\r\n\n{\"b\":2}\n{\"c\":3}\n".utf8.count)
    }

    /// A line with no ending past the cap is given up on, and the buffer with
    /// it: a program that writes one that long isn't held in memory for good.
    func testALinePastTheCapIsGivenUpOn() {
        var lines = LineProcess.Lines(maxLineBytes: 1024)
        let (none, over) = lines.take(Data(repeating: 0x41, count: 1000))
        XCTAssertFalse(over)
        XCTAssertTrue(none.isEmpty)
        XCTAssertEqual(lines.remaining.count, 1000)

        var (more, tooLong) = lines.take(Data(repeating: 0x42, count: 100))
        XCTAssertTrue(tooLong, "1,100 bytes with no ending is past the 1,024 cap")
        XCTAssertTrue(more.isEmpty)
        XCTAssertTrue(lines.remaining.isEmpty)

        // The bytes that were let go of are not read again, and a line after
        // them is read as any other.
        (more, tooLong) = lines.take(Data("{\"ok\":true}\n".utf8))
        XCTAssertFalse(tooLong)
        XCTAssertEqual(more, [Data("{\"ok\":true}".utf8)])
        XCTAssertTrue(lines.remaining.isEmpty)
    }

    /// A line that has its ending and is past the cap is no more a record than
    /// one still coming: it is given up on too, not handed on and held.
    func testAWholeLinePastTheCapIsGivenUpOnToo() {
        var lines = LineProcess.Lines(maxLineBytes: 1024)
        let (found, tooLong) = lines.take(Data((String(repeating: "x", count: 1025) + "\n").utf8))
        XCTAssertTrue(tooLong)
        XCTAssertTrue(found.isEmpty, "a line past the cap is not a record")
        XCTAssertTrue(lines.remaining.isEmpty)

        // A line at the cap exactly is still a line.
        var fine = LineProcess.Lines(maxLineBytes: 1024)
        let (kept, over) = fine.take(Data((String(repeating: "y", count: 1024) + "\n").utf8))
        XCTAssertFalse(over)
        XCTAssertEqual(kept.map(\.count), [1024])
        XCTAssertTrue(fine.remaining.isEmpty)
    }

    /// The lines whole before one past the cap are kept, since they were said;
    /// the ones after it go with it, the buffer dropped whole.
    func testLinesBeforeOnePastTheCapAreKept() {
        var lines = LineProcess.Lines(maxLineBytes: 1024)
        let long = String(repeating: "x", count: 4096)
        let (found, tooLong) = lines.take(Data("{\"a\":1}\n\(long)\n{\"b\":2}\n".utf8))
        XCTAssertTrue(tooLong)
        XCTAssertEqual(found, [Data("{\"a\":1}".utf8)])
        XCTAssertTrue(lines.remaining.isEmpty)
    }

    /// One byte at a time across several lines: each byte is looked at once for a
    /// line's ending, as one `Lines` keeps its place from chunk to chunk.
    func testChunksOfOneByteScanEachByteOnce() {
        let payload = String(repeating: "x", count: 5000)
        let records = ["{\"a\":1}", "{\"b\":2}", "{\"c\":3}", "{\"d\":\"\(payload)\"}"]
        let bytes = Array((records.joined(separator: "\n") + "\n").utf8)
        var lines = LineProcess.Lines()
        var found: [Data] = []
        for byte in bytes { found += lines.take(Data([byte])).lines }
        XCTAssertEqual(found.map { String(decoding: $0, as: UTF8.self) }, records)
        XCTAssertTrue(lines.remaining.isEmpty)
        XCTAssertEqual(lines.scannedBytes, bytes.count, "each byte is scanned once")
    }

    // MARK: - pi's bridge

    /// A line past the cap from pi's bridge doesn't quietly go missing: pi is let
    /// go of, saying why, as a program that wrote too much to its stdout is.
    func testPiLetsGoOfABridgeLinePastTheCap() async throws {
        let fake = folder.appendingPathComponent("pi")
        try ("#!/bin/sh\n" + "dd if=/dev/zero bs=1024 count=8 2>/dev/null | tr '\\000' 'x' >&3\n"
            + "while read line; do :; done\n").write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        let saved = Pi.executable
        Pi.executable = fake
        defer { Pi.executable = saved }

        let pi = PiProcess()
        pi.maxBridgeLineBytes = 1024
        var why: String?
        pi.onExit = { why = $0 }
        try pi.start(arguments: [], directory: folder.appendingPathComponent("run"), environment: [:])

        let deadline = Date().addingTimeInterval(15)
        while why == nil, Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(why, "A line from pi's bridge was too long.")
        XCTAssertFalse(pi.running)
    }
}
