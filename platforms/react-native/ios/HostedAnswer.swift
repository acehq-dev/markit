import UIKit

/// The answer behind one mounted `<Markit>`. C++ makes it with the shadow node
/// and closes it with the last one; layout, JavaScript and the view all find
/// it here by name.
@objc(MarkitHostedAnswer) public final class HostedAnswer: NSObject, @unchecked Sendable {
    let answer: MarkitAnswer
    private let name: Int
    private let lock = NSLock()
    // Guarded by `lock`.
    private var markdown: String
    private var finished: Bool
    private var asked: (ticket: Int, look: MarkitLook)?
    /// Height the shadow node has, or was last told.
    private var height: CGFloat = -1

    /// `resized` hears of a new size, and of the request it answers, on any thread.
    @objc public init(name: Int, markdown: String, finished: Bool, flavor: Int, resized: @escaping (Int, CGSize) -> Void) {
        let kind = Self.flavor(flavor)
        let kept = finished ? Kept.shared.take(markdown, kind) : nil
        answer = kept ?? MarkitAnswer(flavor: kind)
        self.name = name; self.markdown = markdown; self.finished = finished
        super.init()
        if kept == nil, finished || !markdown.isEmpty { answer.replace(markdown, finished: finished) }
        answer.onSize = { [weak self] frame in
            if let self, let ticket = self.changes(frame) { resized(ticket, CGSize(width: frame.contentWidth, height: frame.height)) }
        }
        Self.living.withLock { $0[name] = self }
    }

    /// The request that `frame` answers with another height.
    private func changes(_ frame: MarkitFrame) -> Int? {
        lock.lock(); defer { lock.unlock() }
        guard let asked, frame.height != height, frame.look == asked.look else { return nil }
        height = frame.height
        return asked.ticket
    }

    @objc public func append(_ text: String, finished: Bool) {
        lock.lock()
        markdown += text; self.finished = finished
        lock.unlock()
        answer.append(text, finished: finished)
    }

    @objc public func makeRoom(_ height: CGFloat, slot: String) { answer.setSlotHeight(height, for: slot) }

    /// Lays the answer out on this thread if that has not been done for this look, and returns the size it needs.
    @objc public func measure(ticket: Int, width: CGFloat, theme: Int, collapseAbove: Int, visibleLines: Int, tasks: Bool, draws: Bool) -> CGSize {
        lock.lock()
        let look = asked?.ticket == ticket ? asked?.look : nil
        lock.unlock()
        let wanted = look ?? Looks.shared.look(width: width, theme: theme, collapseAbove: collapseAbove, visibleLines: visibleLines, tasks: tasks, draws: draws)
        lock.lock(); asked = (ticket, wanted); lock.unlock()
        let before = answer.latest
        guard let frame = answer.frameNow(wanted) else { return .zero }
        lock.lock(); height = frame.height; lock.unlock()
        // React Native may have made the view before it laid anything out.
        if frame !== before { answer.onFrame?(frame) }
        return CGSize(width: frame.contentWidth, height: frame.height)
    }

    @objc public func close() {
        Self.living.withLock { if $0[name] === self { $0[name] = nil } }
        answer.onSize = nil; answer.onFrame = nil; answer.onError = nil
        lock.lock(); let text = finished ? markdown : nil; lock.unlock()
        if let text { Kept.shared.put(text, answer) } else { answer.close() }
    }

    // MARK: By name

    private static let living = Locked<[Int: HostedAnswer]>([:])
    @objc(named:) public static func named(_ name: Int) -> HostedAnswer? { living.withLock { $0[name] } }

    static func flavor(_ number: Int) -> MarkitFlavor { MarkitFlavor(rawValue: UInt32(clamping: number)) ?? .standard }

    @objc public static func prepare(_ markdown: String, flavor: Int, width: CGFloat, theme: Int, collapseAbove: Int, visibleLines: Int, tasks: Bool, draws: Bool) {
        let kind = Self.flavor(flavor)
        DispatchQueue.global(qos: .userInitiated).async {
            guard !Kept.shared.has(markdown, kind) else { return }
            let answer = MarkitAnswer(flavor: kind)
            answer.replace(markdown)
            _ = answer.frameNow(Looks.shared.look(width: width, theme: theme, collapseAbove: collapseAbove, visibleLines: visibleLines, tasks: tasks, draws: draws))
            Kept.shared.put(markdown, answer)
        }
    }
}

final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func withLock<T>(_ body: (inout Value) -> T) -> T { lock.lock(); defer { lock.unlock() }; return body(&value) }
}

/// Finished answers no view shows now: prepared ones, and those scrolled away.
/// Coming back to one costs a lookup.
final class Kept: @unchecked Sendable {
    static let shared = Kept()
    private struct Key: Hashable { let text: String; let flavor: UInt32 }
    private struct Shelf { var answers: [Key: (answer: MarkitAnswer, turn: Int)] = [:]; var characters = 0; var turn = 0 }
    private static let most = 48, characters = 1_000_000
    private let shelf = Locked(Shelf())

    private init() {
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil) { [weak self] _ in
            let all = self?.shelf.withLock { shelf in defer { shelf = Shelf() }; return shelf.answers.values.map(\.answer) }
            all?.forEach { $0.close() }
        }
    }

    func take(_ text: String, _ flavor: MarkitFlavor) -> MarkitAnswer? {
        shelf.withLock { shelf in
            guard !shelf.answers.isEmpty, let found = shelf.answers.removeValue(forKey: Key(text: text, flavor: flavor.rawValue)) else { return nil }
            shelf.characters -= text.utf8.count
            return found.answer
        }
    }

    func has(_ text: String, _ flavor: MarkitFlavor) -> Bool { shelf.withLock { $0.answers[Key(text: text, flavor: flavor.rawValue)] != nil } }

    func put(_ text: String, _ answer: MarkitAnswer) {
        let gone: [MarkitAnswer] = shelf.withLock { shelf in
            var gone: [MarkitAnswer] = []
            shelf.turn += 1
            if let old = shelf.answers.updateValue((answer, shelf.turn), forKey: Key(text: text, flavor: answer.flavor.rawValue)) { gone.append(old.answer) } else { shelf.characters += text.utf8.count }
            while shelf.answers.count > Self.most || shelf.characters > Self.characters, let oldest = shelf.answers.min(by: { $0.value.turn < $1.value.turn }) {
                shelf.answers[oldest.key] = nil
                shelf.characters -= oldest.key.text.utf8.count
                gone.append(oldest.value.answer)
            }
            return gone
        }
        gone.forEach { $0.close() }
    }
}
