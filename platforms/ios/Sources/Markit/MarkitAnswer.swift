#if canImport(UIKit)
import UIKit

/// One answer: its Markdown, parsed and laid out away from the main thread.
/// Give it the new text as it arrives; each result is a `MarkitFrame` that a
/// `MarkitAnswerView` shows. Any thread may call it.
public final class MarkitAnswer: @unchecked Sendable {
    public let flavor: MarkitFlavor

    private enum Input { case append(String), restart }
    private struct Asked {
        var inputs: [Input] = []
        var finishing = false, scheduled = false, closed = false
        var look: MarkitLook?
        var latest: MarkitFrame?
        /// How often something was asked for, and what of it `latest` shows.
        var wanted = 0, met = 0
        var onSize: ((MarkitFrame) -> Void)?
        var onFrame: ((MarkitFrame) -> Void)?
        var onError: ((Error) -> Void)?
    }
    /// Held for a moment only.
    private let asking = NSLock()
    private var asked = Asked()
    private func ask<T>(_ change: (inout Asked) -> T) -> T { asking.lock(); defer { asking.unlock() }; return change(&asked) }

    /// Guards everything below: one thread at a time parses and lays out.
    private let working = NSLock()
    private let queue = DispatchQueue(label: "dev.markit.answer", qos: .userInitiated)
    private var stream: MarkitStream?
    /// Text so far, needed again only if a finished answer grows.
    private var source = ""
    private var documents: [MarkitDocument] = []
    private var dirty = 0
    private var builder: FrameBuilder?
    private var wishes = FrameBuilder.Wishes()
    private var frame: MarkitFrame?

    public init(flavor: MarkitFlavor = .standard) { self.flavor = flavor }

    /// Called with every new frame, on the thread that made it.
    public var onFrame: ((MarkitFrame) -> Void)? { get { ask { $0.onFrame } } set { ask { $0.onFrame = newValue } } }
    public var onError: ((Error) -> Void)? { get { ask { $0.onError } } set { ask { $0.onError = newValue } } }
    /// Called before `onFrame`, for a host that sizes the view itself.
    var onSize: ((MarkitFrame) -> Void)? { get { ask { $0.onSize } } set { ask { $0.onSize = newValue } } }
    public var latest: MarkitFrame? { ask { $0.latest } }

    /// Adds `text` to the end. Returns at once; `onFrame` follows.
    public func append(_ text: String, finished: Bool = false) {
        submit { if !text.isEmpty { $0.inputs.append(.append(text)) }; $0.finishing = finished }
    }

    /// Starts over with `text`.
    public func replace(_ text: String, finished: Bool = true) {
        submit { $0.inputs = text.isEmpty ? [.restart] : [.restart, .append(text)]; $0.finishing = finished }
    }

    /// Lays out for `look` from now on.
    public func setLook(_ look: MarkitLook) {
        if ask({ $0.look }) != look { submit { $0.look = look } }
    }

    /// Gives the image or diagram `key` this much room; 0 takes it back.
    public func setSlotHeight(_ height: CGFloat, for key: String) {
        work { if $0.wishes.slots.updateValue(height, forKey: key) != height { $0.dirty = 0 } }
    }

    func toggleFold(_ plan: InlineBlockPlan) {
        work { answer in
            let fold = FrameBuilder.Fold(plan)
            if answer.wishes.expanded.remove(fold) == nil { answer.wishes.expanded.insert(fold) }
            answer.dirty = min(answer.dirty, plan.document)
        }
    }

    /// The frame for `look` with all text so far, made on this thread if there is none yet.
    public func frameNow(_ look: MarkitLook) -> MarkitFrame? {
        let ready = ask { asked -> MarkitFrame? in
            asked.look = look
            return asked.met == asked.wanted && asked.latest?.look == look ? asked.latest : nil
        }
        if let ready { return ready }
        working.lock(); defer { working.unlock() }
        return advance(announce: false)
    }

    /// Lets go of the parser and of whoever listens. Frames made so far stay good.
    public func close() {
        ask { $0.closed = true; $0.inputs = []; $0.onFrame = nil; $0.onSize = nil; $0.onError = nil }
        queue.async { self.working.lock(); self.stream = nil; self.working.unlock() }
    }

    // MARK: Work

    private func work(_ change: @escaping @Sendable (MarkitAnswer) -> Void) {
        queue.async {
            self.working.lock(); defer { self.working.unlock() }
            guard !self.ask({ $0.closed }) else { return }
            change(self)
            self.advance(announce: true)
        }
    }

    private func submit(_ change: (inout Asked) -> Void) {
        let start = ask { asked -> Bool in
            guard !asked.closed else { return false }
            change(&asked)
            asked.wanted += 1
            defer { asked.scheduled = true }
            return !asked.scheduled
        }
        guard start else { return }
        queue.async {
            self.ask { $0.scheduled = false }
            self.working.lock(); defer { self.working.unlock() }
            self.advance(announce: true)
        }
    }

    /// Takes in everything asked for so far. Late text joins the text before
    /// it, so a slow phone does fewer, larger updates.
    @discardableResult private func advance(announce: Bool) -> MarkitFrame? {
        let (inputs, finish, look, closed, wanted) = ask { asked in
            defer { asked.inputs = [] }
            return (asked.inputs, asked.finishing, asked.look, asked.closed, asked.wanted)
        }
        guard !closed else { return nil }
        do {
            if !inputs.isEmpty || finish && stream != nil { try read(inputs, finish: finish) }
        } catch {
            startOver()
            ask { $0.onError }?(error)
            return nil
        }
        guard let look else { return nil }
        let before = frame?.look == look ? frame : nil
        if let before, dirty >= documents.count, before.documents.count == documents.count { ask { $0.met = wanted }; return before }
        let builder = self.builder?.look == look ? self.builder ?? FrameBuilder(look: look) : FrameBuilder(look: look)
        self.builder = builder
        let made = builder.build(after: before, documents, changedFrom: before == nil ? 0 : min(dirty, documents.count), growing: stream != nil, wishes: wishes)
        dirty = .max
        frame = made
        let (onSize, onFrame) = ask { asked in asked.latest = made; asked.met = wanted; return (asked.onSize, asked.onFrame) }
        if announce { onSize?(made); onFrame?(made) }
        return made
    }

    private func read(_ inputs: [Input], finish: Bool) throws {
        var text = ""
        for input in inputs {
            switch input {
            case .append(let more): text += more
            case .restart: startOver(); source = ""; text = ""; wishes = .init()
            }
        }
        source += text
        if stream == nil {
            // The parser let go of a finished answer: read it again from the start.
            stream = MarkitStream(flavor: flavor)
            documents = []; dirty = 0; text = source
        }
        guard let stream else { return }
        let patch = try stream.append(text, finalized: finish)
        documents.replaceSubrange(patch.replace_from..., with: patch.blocks.map(\.document))
        dirty = min(dirty, patch.replace_from)
        if finish { self.stream = nil }
    }

    private func startOver() { stream = nil; documents = []; dirty = 0 }
}
#endif
