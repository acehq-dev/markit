import Foundation

/// One pending replacement per view. A slow parse cannot queue every keystroke.
final class RenderWorker: @unchecked Sendable {
    struct Output: Sendable { let documents: [MarkitDocument]; let changedFrom: Int }
    struct Job { let source: String; let finalized: Bool; let completion: @Sendable (Result<Output, Error>) -> Void }
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "dev.markit.render", qos: .userInitiated)
    // `pending` and `running` are guarded by `lock`. The stream state below is
    // touched only by whoever set `running`, so one render runs at a time.
    private var pending: Job?
    private var running = false
    /// The dialect of every render. Changing it starts the stream over.
    let flavor: MarkitFlavor
    /// Freed when a render is final: most answers never change again, and one
    /// that does is parsed again from the start.
    private var stream: MarkitStream?
    private var previous = ""
    private var documents: [MarkitDocument] = []

    init(flavor: MarkitFlavor = .standard) {
        self.flavor = flavor
    }

    func submit(_ source: String, finalized: Bool, completion: @escaping @Sendable (Result<Output, Error>) -> Void) {
        lock.lock()
        pending = Job(source: source, finalized: finalized, completion: completion)
        let start = !running
        running = true
        lock.unlock()
        if start { queue.async { self.drain() } }
    }

    /// Renders on the calling thread when nothing is queued or running, so a
    /// view can show its first content in the same layout pass. Nil when busy.
    func renderNow(_ source: String, finalized: Bool) -> Result<Output, Error>? {
        lock.lock()
        guard !running, pending == nil else { lock.unlock(); return nil }
        running = true
        lock.unlock()
        let result = process(source, finalized: finalized)
        lock.lock()
        let restart = pending != nil
        if !restart { running = false }
        lock.unlock()
        if restart { queue.async { self.drain() } }
        return result
    }

    private func drain() {
        while true {
            lock.lock()
            guard let job = pending else { running = false; lock.unlock(); return }
            pending = nil
            lock.unlock()
            job.completion(process(job.source, finalized: job.finalized))
        }
    }

    private func process(_ source: String, finalized: Bool) -> Result<Output, Error> {
        do {
            // Compared by bytes: `hasPrefix` accepts equivalent spellings of a character, which the stream has not read.
            if stream == nil || !source.utf8.starts(withBytesOf: previous) { startOver() }
            let stream = self.stream ?? MarkitStream(flavor: flavor)
            // UTF-8 prefix removal preserves Unicode scalar boundaries.
            let delta = String(decoding: source.utf8.dropFirst(previous.utf8.count), as: UTF8.self)
            let patch = try stream.append(delta, finalized: finalized)
            documents.removeSubrange(patch.replace_from..<documents.count)
            documents.append(contentsOf: patch.blocks.map(\.document))
            previous = source
            let output = Output(documents: documents, changedFrom: patch.replace_from)
            self.stream = stream
            if finalized { startOver() }
            return .success(output)
        } catch {
            startOver()
            return .failure(error)
        }
    }

    private func startOver() { stream = nil; previous = ""; documents = [] }
}

private extension String.UTF8View {
    func starts(withBytesOf prefix: String) -> Bool {
        let same: Bool?? = withContiguousStorageIfAvailable { bytes in
            prefix.utf8.withContiguousStorageIfAvailable { prefix in
                guard prefix.count <= bytes.count else { return false }
                guard let start = prefix.baseAddress, let whole = bytes.baseAddress else { return prefix.isEmpty }
                return memcmp(start, whole, prefix.count) == 0
            }
        }
        return (same ?? nil) ?? starts(with: prefix.utf8)
    }
}
