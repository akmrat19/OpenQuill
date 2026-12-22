import NotebookCore
import UIKit

/// The page's images and text boxes, in page coordinates.
final class ItemsView: UIView, UITextViewDelegate {
    /// Called once per finished edit with the items before and after it.
    var onEdit: ((_ before: [PageItem], _ after: [PageItem]) -> Void)?
    var onSelect: ((UUID?) -> Void)?

    private(set) var items: [PageItem] = []
    private(set) var selection: UUID?
    private let assetURL: (String) -> URL
    private var views: [UUID: ItemView] = [:]
    private var beforeTyping: [PageItem]?

    var isEditing = false {
        didSet {
            isUserInteractionEnabled = isEditing
            if !isEditing { select(nil) }
        }
    }

    init(size: CGSize, assetURL: @escaping (String) -> URL) {
        self.assetURL = assetURL
        super.init(frame: CGRect(origin: .zero, size: size))
        isUserInteractionEnabled = false
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tappedPaper)))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ newItems: [PageItem]) {
        items = newItems
        let ids = Set(newItems.map(\.id))
        for (id, view) in views where !ids.contains(id) {
            view.removeFromSuperview()
            views[id] = nil
        }
        for item in newItems {
            let view = views[item.id] ?? makeView(for: item)
            view.apply(item)
            addSubview(view)
        }
        if let selection, !ids.contains(selection) { select(nil) }
    }

    /// Keeps text sharp when the page is zoomed.
    func setRenderScale(_ scale: CGFloat) {
        for view in views.values { view.setRenderScale(scale) }
    }

    func select(_ id: UUID?) {
        guard id != selection else { return }
        if let selection { views[selection]?.isSelected = false }
        selection = id
        if let id { views[id]?.isSelected = true }
        onSelect?(id)
    }

    /// The text box being typed in, if any.
    var typingArea: CGRect? { views.values.first { $0.textView?.isFirstResponder == true }?.frame }

    func beginTyping(in id: UUID) {
        select(id)
        guard let text = views[id]?.textView else { return }
        text.isUserInteractionEnabled = true
        text.becomeFirstResponder()
    }

    func edit(_ id: UUID, _ change: (inout PageItem) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let before = items
        var after = items
        change(&after[index])
        commit(before, after)
    }

    func add(_ item: PageItem) { commit(items, items + [item]) }

    func remove(_ id: UUID) {
        endEditing(true)
        commit(items, items.filter { $0.id != id })
    }

    private func commit(_ before: [PageItem], _ after: [PageItem]) {
        guard before != after else { return }
        show(after)
        onEdit?(before, after)
    }

    private func makeView(for item: PageItem) -> ItemView {
        let view = ItemView(item: item, assetURL: assetURL)
        view.textView?.delegate = self
        let tap = UITapGestureRecognizer(target: self, action: #selector(tappedItem))
        view.addGestureRecognizer(tap)
        let drag = UIPanGestureRecognizer(target: self, action: #selector(draggedItem))
        let resize = UIPanGestureRecognizer(target: self, action: #selector(draggedHandle))
        view.addGestureRecognizer(drag)
        view.handle.addGestureRecognizer(resize)
        drag.require(toFail: resize)
        views[item.id] = view
        return view
    }

    // MARK: Gestures

    @objc private func tappedPaper() {
        endEditing(true)
        select(nil)
    }

    @objc private func tappedItem(_ gesture: UITapGestureRecognizer) {
        guard let view = gesture.view as? ItemView else { return }
        // The first tap selects; tapping selected text edits it.
        if selection == view.id, view.textView != nil {
            beginTyping(in: view.id)
        } else {
            endEditing(true)
            select(view.id)
        }
    }

    @objc private func draggedItem(_ gesture: UIPanGestureRecognizer) {
        guard let view = gesture.view as? ItemView else { return }
        if gesture.state == .began { select(view.id) }
        track(gesture, view) { frame, move in
            frame.origin.x = min(max(frame.minX + move.x, 20 - frame.width), self.bounds.width - 20)
            frame.origin.y = min(max(frame.minY + move.y, 20 - frame.height), self.bounds.height - 20)
        }
    }

    @objc private func draggedHandle(_ gesture: UIPanGestureRecognizer) {
        guard let view = gesture.view?.superview as? ItemView else { return }
        let isText = view.textView != nil
        track(gesture, view) { frame, move in
            let width = max(40, frame.width + move.x)
            if isText {
                frame.size.width = width
            } else {
                frame.size = CGSize(width: width, height: width * frame.height / max(frame.width, 1))
            }
        }
    }

    private func track(_ gesture: UIPanGestureRecognizer, _ view: ItemView,
                       _ change: (inout CGRect, CGPoint) -> Void) {
        guard let item = items.first(where: { $0.id == view.id }) else { return }
        var frame = item.frame
        change(&frame, gesture.translation(in: self))
        switch gesture.state {
        case .changed:
            view.setFrame(frame)
        case .ended:
            view.setFrame(frame)
            let final = view.itemFrame
            edit(view.id) { $0.frame = final }
        case .cancelled, .failed:
            view.setFrame(item.frame)
        default:
            break
        }
    }

    // MARK: Typing

    func textViewDidBeginEditing(_ textView: UITextView) { beforeTyping = items }

    func textViewDidChange(_ textView: UITextView) {
        guard let view = textView.superview as? ItemView else { return }
        view.setFrame(view.itemFrame)
        update(view, with: textView.text)
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        textView.isUserInteractionEnabled = false
        guard let view = textView.superview as? ItemView, let before = beforeTyping else { return }
        beforeTyping = nil
        update(view, with: textView.text)
        var after = items
        if textView.text.isEmpty { after.removeAll { $0.id == view.id } }
        commit(before, after)
    }

    /// Keeps `items` current while typing, without recording an edit for every key.
    private func update(_ view: ItemView, with string: String) {
        guard let index = items.firstIndex(where: { $0.id == view.id }),
              case .text(var text) = items[index].content else { return }
        text.string = string
        items[index].content = .text(text)
        items[index].frame = view.itemFrame
    }
}

private final class ItemView: UIView {
    let id: UUID
    let textView: UITextView?
    let handle = UIView()
    private let imageView: UIImageView?
    private let outline = CAShapeLayer()

    init(item: PageItem, assetURL: (String) -> URL) {
        id = item.id
        switch item.content {
        case .image(let asset):
            imageView = UIImageView(image: UIImage(contentsOfFile: assetURL(asset).path))
            textView = nil
            imageView?.isAccessibilityElement = true
            imageView?.accessibilityLabel = "Photo"
        case .text:
            imageView = nil
            let text = UITextView()
            text.backgroundColor = .clear
            text.textContainerInset = .zero
            text.textContainer.lineFragmentPadding = 0
            text.isScrollEnabled = false
            text.isUserInteractionEnabled = false
            textView = text
        }
        super.init(frame: item.frame)
        for view in [imageView, textView] as [UIView?] {
            if let view { addSubview(view) }
        }
        outline.fillColor = nil
        outline.strokeColor = UIColor.systemBlue.cgColor
        outline.lineWidth = 1.5
        outline.isHidden = true
        layer.addSublayer(outline)
        handle.backgroundColor = .systemBlue
        handle.layer.cornerRadius = 9
        handle.layer.borderColor = UIColor.white.cgColor
        handle.layer.borderWidth = 2
        handle.isHidden = true
        addSubview(handle)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    var isSelected = false {
        didSet {
            outline.isHidden = !isSelected
            handle.isHidden = !isSelected
        }
    }

    var itemFrame: CGRect { frame }

    func apply(_ item: PageItem) {
        if case .text(let text) = item.content, let textView {
            if textView.text != text.string { textView.text = text.string }
            textView.font = .systemFont(ofSize: text.fontSize)
            textView.textColor = UIColor(hex: text.colorHex)
        }
        setFrame(item.frame)
    }

    /// Text boxes are always as tall as their text.
    func setFrame(_ new: CGRect) {
        var new = new
        if let textView {
            new.size.height = ceil(textView.sizeThatFits(
                CGSize(width: new.width, height: .greatestFiniteMagnitude)).height)
        }
        frame = new
        imageView?.frame = bounds
        textView?.frame = bounds
        outline.path = UIBezierPath(rect: bounds.insetBy(dx: -3, dy: -3)).cgPath
        handle.frame = CGRect(x: bounds.maxX - 6, y: bounds.maxY - 6, width: 18, height: 18)
    }

    func setRenderScale(_ scale: CGFloat) {
        guard let textView else { return }
        func apply(_ view: UIView) {
            view.contentScaleFactor = scale
            view.setNeedsDisplay()
            view.subviews.forEach(apply)
        }
        apply(textView)
    }

    // The resize handle sits partly outside the item, and is small, so enlarge its touch area.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        super.point(inside: point, with: event) || handleArea.contains(point)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if isSelected, isUserInteractionEnabled, handleArea.contains(point) { return handle }
        return super.hitTest(point, with: event)
    }

    private var handleArea: CGRect { isSelected ? handle.frame.insetBy(dx: -13, dy: -13) : .null }
}
