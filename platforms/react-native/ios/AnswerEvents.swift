import UIKit

/// What a mounted answer tells JavaScript.
@objc(MarkitAnswerEvents) public protocol AnswerEvents: AnyObject {
    func followed(link: String)
    func followed(referenceOfKind kind: String, target: String)
    func tapped(taskAt index: Int, offset: Int, checked: Bool)
    func placed(slots: [HostedSlot])
    func failed(message: String)
}

@objc(MarkitHostedSlot) public final class HostedSlot: NSObject {
    @objc public let key: String, kind: String, name: String, source: String
    @objc public let frame: CGRect
    init(_ slot: MarkitSlot) { key = slot.key; kind = slot.kind; name = slot.name; source = slot.source; frame = slot.frame }
}

extension MarkitAnswerView {
    /// The layout sizes this view, which only shows the answer called `name`; 0 is none.
    @objc public func show(name: Int, events: AnswerEvents) {
        hosted = true
        onLink = { [weak events] in events?.followed(link: $0.absoluteString) }
        onReference = { [weak events] in events?.followed(referenceOfKind: $0.kind, target: $0.target) }
        onTask = { [weak events] in events?.tapped(taskAt: $0.index, offset: $0.offset, checked: $0.checked) }
        onError = { [weak events] in events?.failed(message: String(describing: $0)) }
        answer = HostedAnswer.named(name)?.answer
    }

    @objc public func tellSlots(_ tells: Bool, events: AnswerEvents) {
        guard tells else { onShow = nil; return }
        var told: [MarkitSlot] = []
        let tell = { [weak events] (frame: MarkitFrame) in
            guard frame.slots != told else { return }
            told = frame.slots
            events?.placed(slots: told.map(HostedSlot.init))
        }
        onShow = tell
        if let shown { tell(shown) }
    }

    @objc public func letSelect(_ allowed: Bool) { isTextSelectable = allowed }
}
