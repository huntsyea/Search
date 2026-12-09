import Foundation

/// A program Search talks to a line of JSON at a time over its stdin and stdout, and how it is let go of: the same
/// for pi and for every ACP agent.
public final class LineProcess: @unchecked Sendable {
    /// Each line of its stdout, parsed as JSON (lines that aren't are let go), in order, off the main thread.
    public var onLine: ((Any) -> Void)?
    /// It ended, and the last line of its stderr if it wrote one. Off the main thread, once, after every line.
    public var onEnd: ((String?) -> Void)?

    /// The longest a line may be with no ending before it is given up on: one
    /// that long is a program that has stopped talking in lines, and it is let
    /// go of rather than kept for good. (`Lines` takes its own, for testing.)
    public static let maxLineBytes = 16 * 1024 * 1024

    private var child: ChildProcess?
    private var pid: pid_t = 0
    private var input: FileHandle?
    private var output: FileHandle?
    /// Only ever touched from this process's stdout readability handler, which
    /// one queue delivers one chunk at a time; nothing else reads it.
    private var stdoutLines = Lines()
    private let lock = NSLock()
    /// Writes to the program's stdin, one at a time: a program that has
    /// stopped reading can't hold the main thread.
    private let writeQueue = DispatchQueue(label: "search.line-process.write")

    /// Whether it is still there. Read under the lock `ended` writes `pid`
    /// with: this is the class's one shared word about the program, and a
    /// reader on another thread must not see half of it.
    public var running: Bool {
        lock.lock()
        defer { lock.unlock() }
        return pid != 0
    }

    public init() {}

    /// Holds `child` from now on: its stdout is read from here.
    public func start(_ child: ChildProcess) {
        lock.lock()
        self.child = child
        pid = child.pid
        input = child.input
        output = child.output
        let output = self.output
        lock.unlock()

        output?.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self else { return }
            if data.isEmpty { handle.readabilityHandler = nil; self.ended(); return }
            let (lines, tooLong) = self.stdoutLines.take(data)
            for record in lines { self.line(record) }
            // A line past the cap: no more is read of it, and the program is
            // let go of as one that ended, saying why.
            if tooLong { self.end("A line from it was too long.") }
        }
    }

    /// Let go of, with `why` said rather than its own last word: a line past the
    /// cap, or a stream that can't be read any more. Once, as `ended` is.
    public func end(_ why: String) {
        lock.lock()
        let output = self.output
        lock.unlock()
        output?.readabilityHandler = nil
        ended(why)
    }

    private func line(_ data: Data) {
        guard let record = try? JSONSerialization.jsonObject(with: data) else { return }
        // Taken under the lock, called outside it: a handler that sends a line
        // back would take the lock again.
        lock.lock()
        let onLine = self.onLine
        lock.unlock()
        onLine?(record)
    }

    /// One object as a line on its stdin; false when it has gone. The write
    /// happens on a queue of its own: a full pipe waits there, not here.
    @discardableResult public func send(_ object: Any) -> Bool {
        guard var line = try? JSONSerialization.data(withJSONObject: object) else { return false }
        line.append(0x0A)
        let data = line
        lock.lock()
        let input = self.input
        if let input {
            writeQueue.async { [weak self] in
                do { try input.write(contentsOf: data) } catch { self?.closeInput() }
            }
        }
        lock.unlock()
        return input != nil
    }

    /// A write failed: the program has gone, so its input is closed too.
    private func closeInput() {
        lock.lock()
        let input = self.input
        self.input = nil
        lock.unlock()
        input?.closeFile()
    }

    /// Asked to stop: stdin closed is its orderly shutdown; `grace` seconds
    /// later, if it is still there, SIGTERM, and two seconds after that
    /// SIGKILL, so even one that ignores the first still goes.
    public func stop(grace: TimeInterval = 3) {
        // The child is taken under the lock, before stdin is closed: closing
        // it can end its stdout, and `ended()` could clear `child` first. The
        // close waits on the write queue, after whatever was queued for it;
        // the signals don't, so a write stuck on a full pipe is freed when
        // the program is signalled.
        lock.lock()
        let child = self.child
        let alive = pid != 0
        let input = self.input
        self.input = nil
        if let input { writeQueue.async { input.closeFile() } }
        lock.unlock()
        guard let child, alive else { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + grace) {
            child.signal(SIGTERM)
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + grace + 2) {
            child.signal(SIGKILL)
        }
    }

    private func ended(_ why: String? = nil) {
        lock.lock()
        let child = self.child
        let alive = pid != 0
        let onEnd = self.onEnd
        self.child = nil
        pid = 0
        lock.unlock()
        guard let child, alive else { return }
        // stdout closing means it is done talking, not that it has gone: one
        // that closed it and stayed is still ended, a few seconds at most.
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            child.signal(SIGTERM)
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 4) {
            child.signal(SIGKILL)
        }
        child.wait()
        let tail = child.errorTail.trimmingCharacters(in: .whitespacesAndNewlines)
        let last = tail.isEmpty ? nil : String(tail.split(separator: "\n").last ?? "")
        onEnd?(why ?? last)
    }

    /// The lines a program's stdout has said so far, and the bytes of the one
    /// it is still saying. Each byte is looked at once for a line's ending,
    /// however small the chunks it arrives in: `read` is where the next line
    /// starts, `scanned` where the search for its ending got to. What has been
    /// read is taken off the front now and then, not once a line.
    public struct Lines {
        private var buffer = Data()
        /// The offset in `buffer` of the first byte of the next line.
        private var read = 0
        /// The offset in `buffer` the search for a line ending goes on from.
        private var scanned = 0
        /// How many bytes the search has looked at, all told: each one once,
        /// however small the chunks it arrives in. The tests read it.
        public private(set) var scannedBytes = 0
        let maxLineBytes: Int

        public init(_ carry: Data = Data(), maxLineBytes: Int = LineProcess.maxLineBytes) {
            buffer = carry
            self.maxLineBytes = maxLineBytes
        }

        /// What has been read and is not a line yet.
        public var remaining: Data { buffer[(buffer.startIndex + read)...] }

        /// The complete lines `data` adds, each without its ending and empty
        /// ones let go, and whether a line ran past `maxLineBytes`. A line that
        /// long is given up on, whole or still coming: it is no record, and the
        /// program that wrote it has stopped talking in lines.
        public mutating func take(_ data: Data) -> (lines: [Data], tooLong: Bool) {
            buffer.append(data)
            let base = buffer.startIndex
            var lines: [Data] = []
            var tooLong = false
            while scanned < buffer.count {
                guard let end = buffer[(base + scanned)...].firstIndex(of: 0x0A) else {
                    scannedBytes += buffer.count - scanned
                    scanned = buffer.count
                    break
                }
                scannedBytes += end - base - scanned + 1
                // A line with its ending on, past the cap, is given up on as one
                // with no ending is: it is not handed on as a record.
                if end - base - read > maxLineBytes {
                    tooLong = true
                    read = buffer.count
                    scanned = buffer.count
                    break
                }
                var record = buffer[(base + read)..<end]
                if record.last == 0x0D { record = record.dropLast() }
                if !record.isEmpty { lines.append(Data(record)) }
                read = end - base + 1
                scanned = read
            }
            // A line with no ending, past the cap: it is let go of, and the
            // program read no more.
            if !tooLong, buffer.count - read > maxLineBytes {
                tooLong = true
                read = buffer.count
                scanned = buffer.count
            }
            compact()
            return (lines, tooLong)
        }

        /// The bytes already read taken off the front, at a threshold or when
        /// nothing is left: a move now and then, not one per line.
        private mutating func compact() {
            if read == buffer.count {
                buffer = Data()
                read = 0
                scanned = 0
            } else if read >= 64 * 1024 || (read >= 4096 && read * 2 >= buffer.count) {
                buffer.removeSubrange(buffer.startIndex..<(buffer.startIndex + read))
                scanned -= read
                read = 0
            }
        }
    }

    deinit {
        lock.lock()
        let child = self.child
        lock.unlock()
        child?.signal(SIGTERM)
        if let child {
            // Held until reaped: a connection dropped before its program
            // ended leaves no zombie.
            DispatchQueue.global().async { _ = child.wait() }
        }
    }
}
