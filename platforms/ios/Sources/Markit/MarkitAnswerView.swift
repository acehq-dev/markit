#if canImport(UIKit)
import UIKit

/// Shows a `MarkitAnswer` at its full height, for use as a row in a
/// transcript. It never scrolls vertically; code and tables scroll sideways.
///
/// Parsing, styling and line breaking happen on another thread. This view only
/// swaps in the pieces that changed, and gives views only to those near the
/// screen. Nothing is fetched here: images and diagrams get room when the host
/// asks for it with `MarkitAnswer.setSlotHeight(_:for:)`.
@objc(MarkitAnswerView) public final class MarkitAnswerView: UIView, UIGestureRecognizerDelegate {
    /// Without it web, mail and phone links open in the system.
    public var onLink: ((URL) -> Void)?
    public var onReference: ((MarkitReference) -> Void)?
    /// A task box was tapped. The look says whether boxes can be.
    public var onTask: ((MarkitTask) -> Void)?
    public var onError: ((Error) -> Void)?
    /// A frame is on screen: its height, and the rooms the host may draw in.
    public var onShow: ((MarkitFrame) -> Void)?
    public var isTextSelectable = true { didSet { if !isTextSelectable { clearSelection() } } }

    /// The host sizes this view from the answer's frames, so each frame waits
    /// for the size that fits it and no line is ever cut off.
    var hosted = false

    /// The answer shown. Whoever made it closes it.
    public var answer: MarkitAnswer? {
        didSet {
            guard oldValue !== answer else { return }
            oldValue?.onFrame = nil; oldValue?.onError = nil
            clear()
            guard let answer else { return }
            answer.onFrame = { [weak self, weak answer] frame in if let answer { self?.offer(frame, from: answer) } }
            answer.onError = { [weak self, weak answer] error in
                DispatchQueue.main.async { MainActor.assumeIsolated { if let self, self.answer === answer { self.onError?(error) } } }
            }
            if let latest = answer.latest { take(latest) }
        }
    }

    public private(set) var shown: MarkitFrame?
    private var waiting: [MarkitFrame] = []
    private var stopWaiting: DispatchWorkItem?
    private lazy var tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
    private lazy var press = UILongPressGestureRecognizer(target: self, action: #selector(pressed(_:)))
    var selection: AnswerSelection?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        for recognizer in [tap, press] { recognizer.delegate = self; addGestureRecognizer(recognizer) }
        press.minimumPressDuration = 0.35
    }
    public required init?(coder: NSCoder) { fatalError("Use init(frame:)") }

    // MARK: Frames

    private struct Offered: @unchecked Sendable { var frame: MarkitFrame? }
    private let offering = NSLock()
    private nonisolated(unsafe) var offered = Offered()

    /// Several updates between two frames of the screen are one swap.
    private nonisolated func offer(_ frame: MarkitFrame, from answer: MarkitAnswer) {
        offering.lock()
        let first = offered.frame == nil
        offered.frame = frame
        offering.unlock()
        guard first else { return }
        DispatchQueue.main.async { MainActor.assumeIsolated {
            self.offering.lock()
            let frame = self.offered.frame
            self.offered.frame = nil
            self.offering.unlock()
            if let frame, self.answer === answer { self.take(frame) }
        } }
    }

    private func take(_ next: MarkitFrame) {
        if shown === next { return }
        if !hosted || fits(next) { show(next); return }
        waiting.append(next)
        // Whoever sizes this view may have nothing to change.
        guard stopWaiting == nil else { return }
        let stop = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.stopWaiting = nil
            if let last = self.waiting.last { self.show(last) }
        }
        stopWaiting = stop
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: stop)
    }

    /// A host that rounds to pixels may round the other way.
    private func fits(_ frame: MarkitFrame) -> Bool { abs(frame.height - bounds.height) < 1.01 }

    private func clear() {
        clearSelection()
        waiting = []; stopWaiting?.cancel(); stopWaiting = nil
        for view in mounted { view.removeFromSuperview() }
        mounted = []; first = 0; shown = nil
        AnswerWatch.shared.remove(self)
    }

    /// Shows `next` now.
    public func show(_ next: MarkitFrame) {
        if let at = waiting.firstIndex(where: { $0 === next }) { waiting.removeSubrange(...at) } else { waiting = [] }
        if waiting.isEmpty { stopWaiting?.cancel(); stopWaiting = nil }
        guard shown !== next else { return }
        shown = next
        lastPlace = nil
        mount()
        watch()
        if !hosted { invalidateIntrinsicContentSize() }
        onShow?(next)
    }

    public override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: shown?.height ?? UIView.noIntrinsicMetric) }

    public override var bounds: CGRect { didSet { if bounds.size != oldValue.size { resized() } } }
    public override var frame: CGRect { didSet { if frame.size != oldValue.size { resized() } } }
    private func resized() {
        guard hosted else { return }
        if let fitting = waiting.last(where: fits) { show(fitting) } else if let latest = answer?.latest, latest !== shown, fits(latest) { show(latest) }
    }

    // MARK: Views for what is near the screen

    private var mounted: [UIView] = []
    private var first = 0
    /// How far the view is scrolled, in steps, so most scrolled points change nothing.
    private var lastPlace: Int?
    private var near: Range<CGFloat> = 0..<0

    private func place(_ screen: CGFloat, in window: UIWindow) -> Int { Int((-convert(CGPoint.zero, to: window).y / (screen / 8)).rounded(.down)) }

    /// What is drawn around the screen is two screens high, so anything shorter than this may as well stay whole.
    private func isTall(_ frame: MarkitFrame, in window: UIWindow) -> Bool { frame.height > window.bounds.height * 1.5 }

    private func mount() {
        guard let shown else { return }
        near = 0..<max(1, shown.height)
        if let window, isTall(shown, in: window) {
            let screen = window.bounds.height, place = place(screen, in: window)
            lastPlace = place
            // Beyond the edges by half a screen.
            let from = CGFloat(place) * screen / 8 - screen / 2
            near = from..<(from + 2 * screen + screen / 8)
        }
        let items = shown.items
        var start = 0
        while start < items.count, items[start].top + items[start].height < near.lowerBound { start += 1 }
        var end = start
        while end < items.count, items[end].top <= near.upperBound { end += 1 }
        if mounted.isEmpty || start >= first + mounted.count || end <= first { mounted.forEach { $0.removeFromSuperview() }; mounted = []; first = start }
        while !mounted.isEmpty, first < start { mounted.removeFirst().removeFromSuperview(); first += 1 }
        while !mounted.isEmpty, first + mounted.count > end { mounted.removeLast().removeFromSuperview() }
        while first > start { first -= 1; mounted.insert(bind(nil, items[first], shown.look), at: 0) }
        for at in mounted.indices { mounted[at] = bind(mounted[at], items[first + at], shown.look) }
        while first + mounted.count < end { mounted.append(bind(nil, items[first + mounted.count], shown.look)) }
        selection?.follow(shown)
        coverSelected()
    }

    private func bind(_ old: UIView?, _ item: MarkitFrame.Item, _ look: MarkitLook) -> UIView {
        if let block = item.block as? LaidBlock.Panel {
            let view = old as? PanelView ?? swap(old, PanelView(host: self))
            view.show(block, look: look, top: item.top, near: (near.lowerBound - item.top)..<(near.upperBound - item.top))
            return view
        }
        let view = old as? PieceView ?? swap(old, PieceView())
        if let piece = item.piece { view.show(piece, top: item.top, far: look.width, look: look) }
        return view
    }
    private func swap<T: UIView>(_ old: UIView?, _ new: T) -> T { old?.removeFromSuperview(); addSubview(new); return new }

    /// Runs before every frame of the screen while a tall answer is in a window.
    func follow() {
        guard let window, let shown, place(window.bounds.height, in: window) != lastPlace, shown.height > 0 else { return }
        mount()
    }
    private func watch() {
        if let window, let shown, isTall(shown, in: window) { AnswerWatch.shared.add(self) } else { AnswerWatch.shared.remove(self) }
    }
    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { clearSelection() }
        watch()
    }

    // MARK: Taps

    /// The mounted item at `point`, with what it shows.
    private func item(at point: CGPoint) -> (item: MarkitFrame.Item, view: UIView)? {
        guard let shown, let at = mounted.indices.first(where: { shown.items[first + $0].top <= point.y && point.y < shown.items[first + $0].top + shown.items[first + $0].height }) else { return nil }
        return (shown.items[first + at], mounted[at])
    }

    private func target(at point: CGPoint) -> Piece.Target? {
        guard let (item, view) = item(at: point) else { return nil }
        if let panel = view as? PanelView { return panel.target(at: convert(point, to: panel)) }
        return item.piece?.target(at: CGPoint(x: point.x, y: point.y - item.top))
    }

    public override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        let point = recognizer.location(in: self)
        if recognizer === tap { return target(at: point) != nil }
        if recognizer === press { return isTextSelectable && spot(at: point) != nil }
        return super.gestureRecognizerShouldBegin(recognizer)
    }
    public func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // Buttons and the text being selected have their own.
        !(touch.view is UIControl) && !(selection.map { touch.view?.isDescendant(of: $0.text) ?? false } ?? false)
    }

    @objc private func tapped(_ tap: UITapGestureRecognizer) { if let target = target(at: tap.location(in: self)) { open(target.action) } }

    private func open(_ action: Piece.Target.Action) {
        switch action {
        case .task(let task): onTask?(task)
        case .reference(let reference): onReference?(reference)
        case .link(let url):
            if let onLink { onLink(url) } else if ["http", "https", "mailto", "tel"].contains(url.scheme?.lowercased() ?? "") { UIApplication.shared.open(url) }
        }
    }

    func toggleFold(_ plan: InlineBlockPlan) { answer?.toggleFold(plan) }

    // MARK: Selection

    /// The text at `point`: a whole text or code block, or one cell of a table.
    func spot(at point: CGPoint) -> AnswerSelection.Spot? {
        guard let shown, let (item, view) = item(at: point) else { return nil }
        let styler = FrameBuilder.styler(shown.look), block = item.block
        switch block {
        case let text as LaidBlock.Text:
            guard let at = shown.blocks.firstIndex(where: { $0 === text }) else { return nil }
            return .init(block: text, parent: self, frame: CGRect(x: 0, y: shown.tops[at], width: shown.look.width, height: text.height),
                         text: styler.attributed(text.document, range: text.plan.range), wraps: true)
        case let panel as LaidBlock.Panel:
            guard let view = view as? PanelView, view.strip.frame.contains(convert(point, to: view)) else { return nil }
            let content = panel.content, inside = view.strip.convert(point, from: self)
            if let table = content.table {
                guard let spot = table.spots.last(where: { $0.frame.minY <= inside.y && $0.frame.minX <= inside.x }) else { return nil }
                return .init(block: panel, parent: view.strip, frame: spot.frame, text: table.cells[spot.cell].text, wraps: true)
            }
            guard let start = content.pieces.first?.start, let end = content.pieces.last?.end, end > start else { return nil }
            let range = NSRange(location: panel.plan.range.location + start, length: end - start)
            let marks = panel.document.spans.filter { $0.type == .syntax && $0.touches(range) }
            let text = styler.code(panel.document.text as NSString, range: range, marks: marks[...], height: shown.look.up(styler.monospace.lineHeight))
            return .init(block: panel, parent: view.strip, frame: CGRect(x: content.side, y: content.top, width: content.width, height: panel.height - content.top), text: text, wraps: false)
        default: return nil
        }
    }

    @objc private func pressed(_ press: UILongPressGestureRecognizer) {
        let point = press.location(in: self)
        switch press.state {
        case .began:
            clearSelection()
            guard let spot = spot(at: point) else { return }
            selection = AnswerSelection(spot, at: spot.parent.convert(point, from: self)) { [weak self] in self?.clearSelection() }
            coverSelected()
        case .changed:
            if let selection { selection.extend(to: selection.text.convert(point, from: self)) }
        case .ended, .cancelled:
            selection?.offerMenu()
        default: break
        }
    }

    func clearSelection() {
        guard let old = selection else { return }
        selection = nil
        old.end()
        coverSelected()
    }

    /// The selected words are drawn once, by the text view on top.
    private func coverSelected() {
        guard let shown else { return }
        for (at, view) in mounted.enumerated() {
            let same = selection?.block === shown.items[first + at].block
            if let panel = view as? PanelView { panel.cover(same ? selection?.text.frame : nil) } else { (view as? PieceView)?.covered = same }
        }
    }

    // MARK: Accessibility

    private lazy var speech = AnswerSpeech()
    public override var accessibilityElements: [Any]? {
        get { shown.map { speech.elements(of: $0, in: self) } }
        set {}
    }
    /// Copy and fold, where the block is near the screen.
    func buttons(of block: LaidBlock.Panel) -> [UIView] {
        mounted.lazy.compactMap { $0 as? PanelView }.first { $0.block === block }?.buttons ?? []
    }
    func perform(_ target: Piece.Target) { open(target.action) }
}

/// Tells tall answers when the screen is about to be drawn, however they moved.
private final class AnswerWatch {
    @MainActor static let shared = AnswerWatch()
    private let views = NSHashTable<MarkitAnswerView>.weakObjects()
    private var observer: CFRunLoopObserver?

    @MainActor func add(_ view: MarkitAnswerView) {
        views.add(view)
        guard observer == nil else { return }
        // Just before Core Animation's own observer, which commits the frame.
        let made = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 1_999_000) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.views.allObjects.forEach { $0.follow() } }
        }
        observer = made
        CFRunLoopAddObserver(CFRunLoopGetMain(), made, .commonModes)
    }
    @MainActor func remove(_ view: MarkitAnswerView) {
        views.remove(view)
        guard views.allObjects.isEmpty, let observer else { return }
        CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
        self.observer = nil
    }
}
#endif
