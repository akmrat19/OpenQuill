import NotebookCore
import PencilKit
import UIKit

@MainActor
protocol PageViewControllerDelegate: AnyObject {
    func pageDidSwipe(forward: Bool)
    func page(_ page: UUID, didChange items: [PageItem])
    func pageDidSelectItem(_ id: UUID?)
    func pageDidFail(_ message: String)
    func pageDidChangeInk()
    func page(_ page: UUID, didTapAt point: CGPoint)
}

/// Shows one page. The ink is a plain `PKCanvasView`, the same engine Apple Notes uses, and
/// nothing here runs between a pencil touch and the screen: loading, saving, shape snapping and
/// audio lookups all happen after a stroke ends.
final class PageViewController: UIViewController, PKCanvasViewDelegate, UIGestureRecognizerDelegate {
    let page: Page
    let canvas = PKCanvasView()
    weak var delegate: PageViewControllerDelegate?
    var snapsShapes = false

    private let store: NotebookStore
    private let notebook: UUID
    private let toolPicker: PKToolPicker
    private let background: PageBackgroundView
    private let items: ItemsView
    private let highlight = CAShapeLayer()
    private let history = UndoManager()
    private var strokeCount = 0
    private var hasUnsavedInk = false
    private var saveTimer: Timer?
    private var laidOutSize = CGSize.zero
    private var editsItems = false
    private var allowsFinger = false
    private var keyboardOverlap: CGFloat = 0

    init(page: Page, notebook: UUID, store: NotebookStore, toolPicker: PKToolPicker) {
        self.page = page
        self.notebook = notebook
        self.store = store
        self.toolPicker = toolPicker
        background = PageBackgroundView(page: page, renderer: PageRenderer(store: store, notebook: notebook))
        items = ItemsView(size: page.size) { store.assetURL($0, in: notebook) }
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// One history per page, so undo never changes a page that is not on screen.
    override var undoManager: UndoManager? { history }

    // MARK: Setup

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .secondarySystemBackground

        canvas.frame = view.bounds
        canvas.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.overrideUserInterfaceStyle = .light // Paper is white in dark mode too.
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.showsHorizontalScrollIndicator = false
        canvas.showsVerticalScrollIndicator = false
        canvas.alwaysBounceVertical = false
        canvas.alwaysBounceHorizontal = false
        view.addSubview(canvas)

        canvas.insertSubview(background, at: 0)
        canvas.insertSubview(items, at: 1)
        highlight.fillColor = UIColor.systemYellow.withAlphaComponent(0.35).cgColor
        highlight.zPosition = 1
        items.layer.addSublayer(highlight)

        loadDrawing()
        canvas.delegate = self
        items.show(page.items)
        items.onEdit = { [weak self] before, after in self?.didEditItems(from: before, to: after) }
        items.onSelect = { [weak self] in self?.delegate?.pageDidSelectItem($0) }
        addGestures()
        NotificationCenter.default.addObserver(
            self, selector: #selector(keyboardChanged),
            name: UIResponder.keyboardDidChangeFrameNotification, object: nil)
    }

    /// Keeps the text being typed above the keyboard.
    @objc private func keyboardChanged(_ note: Notification) {
        guard let window = view.window,
              let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        let keyboard = view.convert(window.convert(end, from: window.screen.coordinateSpace), from: window)
        // A floating keyboard leaves the bottom of the page visible.
        let isDocked = keyboard.maxY >= view.bounds.maxY - 1
        keyboardOverlap = isDocked ? max(0, view.bounds.maxY - keyboard.minY) : 0
        placeContent()
        if keyboardOverlap > 0, let area = items.typingArea {
            canvas.scrollRectToVisible(items.convert(area, to: canvas).insetBy(dx: 0, dy: -24), animated: true)
        }
    }

    private func loadDrawing() {
        do {
            if let data = try store.drawing(page.id, in: notebook) { canvas.drawing = try PKDrawing(data: data) }
            strokeCount = canvas.drawing.strokes.count
        } catch {
            // Never let an empty canvas overwrite ink that merely failed to load.
            canvas.isUserInteractionEnabled = false
            let message = "This page's ink could not be read, so the page is locked to protect it. "
                + error.localizedDescription
            DispatchQueue.main.async { [weak self] in self?.delegate?.pageDidFail(message) }
        }
    }

    private func addGestures() {
        for direction in [UISwipeGestureRecognizer.Direction.left, .right] {
            let swipe = UISwipeGestureRecognizer(target: self, action: #selector(swiped))
            swipe.direction = direction
            swipe.delegate = self
            swipe.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            canvas.addGestureRecognizer(swipe)
        }
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.delegate = self
        tap.cancelsTouchesInView = false
        tap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        canvas.addGestureRecognizer(tap)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        toolPicker.addObserver(canvas)
        canvas.tool = toolPicker.selectedTool
        updateToolPicker()
    }

    /// Call before the page is taken off screen.
    func close() {
        view.endEditing(true)
        flush()
        toolPicker.setVisible(false, forFirstResponder: canvas)
        toolPicker.removeObserver(canvas)
    }

    // MARK: Modes

    func configure(allowsFinger: Bool, snapsShapes: Bool, editsItems: Bool) {
        self.snapsShapes = snapsShapes
        if self.allowsFinger != allowsFinger || canvas.drawingPolicy == .default {
            self.allowsFinger = allowsFinger
            canvas.drawingPolicy = allowsFinger ? .anyInput : .pencilOnly
        }
        guard self.editsItems != editsItems else { return }
        self.editsItems = editsItems
        canvas.drawingGestureRecognizer.isEnabled = !editsItems
        if editsItems {
            canvas.bringSubviewToFront(items)
        } else {
            view.endEditing(true)
            canvas.insertSubview(items, aboveSubview: background)
        }
        items.isEditing = editsItems
        // The canvas hides its subviews from VoiceOver unless they are listed.
        canvas.accessibilityElements = editsItems ? [items] : nil
        placeContent()
        updateToolPicker()
    }

    private func updateToolPicker() {
        toolPicker.setVisible(!editsItems, forFirstResponder: canvas)
        if editsItems { canvas.resignFirstResponder() } else { canvas.becomeFirstResponder() }
    }

    // MARK: Zoom and layout

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let size = view.bounds.size
        guard size != laidOutSize, size.width > 0, size.height > 0 else { return }
        let wasFitted = laidOutSize == .zero || canvas.zoomScale <= canvas.minimumZoomScale * 1.01
        laidOutSize = size
        let fit = min(size.width / page.size.width, size.height / page.size.height)
        canvas.minimumZoomScale = fit
        canvas.maximumZoomScale = max(fit * 6, 4)
        if wasFitted || canvas.zoomScale < fit { canvas.zoomScale = fit }
        placeContent()
        updateRenderScale()
    }

    private func placeContent() {
        let zoom = canvas.zoomScale
        let size = CGSize(width: page.size.width * zoom, height: page.size.height * zoom)
        if canvas.contentSize != size { canvas.contentSize = size }
        for layerView in [background, items] as [UIView] {
            layerView.transform = CGAffineTransform(scaleX: zoom, y: zoom)
            layerView.center = CGPoint(x: size.width / 2, y: size.height / 2)
        }
        let x = max(0, (canvas.bounds.width - size.width) / 2)
        let y = max(0, (canvas.bounds.height - size.height) / 2)
        // Leaves room to scroll the end of the page out from under the tool palette.
        let inset = UIEdgeInsets(top: y, left: x, bottom: max(y + (editsItems ? 0 : 120), keyboardOverlap), right: x)
        if canvas.contentInset != inset { canvas.contentInset = inset }
    }

    private func updateRenderScale() {
        items.setRenderScale(traitCollection.displayScale * max(1, canvas.zoomScale))
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) { placeContent() }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        updateRenderScale()
    }

    // MARK: Ink

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        let previous = strokeCount
        strokeCount = canvas.drawing.strokes.count
        hasUnsavedInk = true
        saveTimer?.invalidate()
        saveTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.flush() }
        }
        if snapsShapes, strokeCount == previous + 1, canvas.tool is PKInkingTool,
           !history.isUndoing, !history.isRedoing {
            snapLastStroke()
        }
    }

    private func snapLastStroke() {
        let rough = canvas.drawing
        guard let last = rough.strokes.last, let clean = ShapeSnapper.snap(last) else { return }
        var snapped = rough
        snapped.strokes[snapped.strokes.count - 1] = clean
        replaceDrawing(with: snapped, undoingTo: rough)
    }

    private func replaceDrawing(with new: PKDrawing, undoingTo old: PKDrawing) {
        history.registerUndo(withTarget: self) { $0.replaceDrawing(with: old, undoingTo: new) }
        canvas.drawing = new
    }

    /// Queues any unsaved ink for writing.
    func flush() {
        saveTimer?.invalidate()
        saveTimer = nil
        guard hasUnsavedInk else { return }
        hasUnsavedInk = false
        delegate?.pageDidChangeInk()
        let drawing = canvas.drawing
        store.saveDrawing(page.id, in: notebook, encode: { drawing.dataRepresentation() }) { [weak self] error in
            DispatchQueue.main.async {
                guard let error else { return }
                self?.hasUnsavedInk = true
                self?.delegate?.pageDidFail("Your latest writing could not be saved. \(error.localizedDescription)")
            }
        }
    }

    // MARK: Items

    private func didEditItems(from before: [PageItem], to after: [PageItem]) {
        history.registerUndo(withTarget: self) { target in
            target.items.show(before)
            target.didEditItems(from: after, to: before)
        }
        delegate?.page(page.id, didChange: after)
    }

    func addImage(asset: String, pixelSize: CGSize) {
        let scale = min(1, page.size.width * 0.6 / pixelSize.width, page.size.height * 0.6 / pixelSize.height)
        add(.image(asset: asset), size: CGSize(width: pixelSize.width * scale, height: pixelSize.height * scale))
    }

    func addText() {
        let id = add(.text(TextContent()), size: CGSize(width: 320, height: 26))
        items.beginTyping(in: id)
    }

    @discardableResult
    private func add(_ content: ItemContent, size: CGSize) -> UUID {
        // Place it in the middle of whatever part of the page is visible.
        let middle = items.convert(CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY), from: canvas)
        let x = min(max(middle.x - size.width / 2, 0), max(0, page.size.width - size.width))
        let y = min(max(middle.y - size.height / 2, 0), max(0, page.size.height - size.height))
        let item = PageItem(frame: CGRect(origin: CGPoint(x: x, y: y), size: size), content: content)
        items.add(item)
        items.select(item.id)
        updateRenderScale()
        return item.id
    }

    func editText(_ change: (inout TextContent) -> Void) {
        guard let id = items.selection else { return }
        items.edit(id) { item in
            guard case .text(var text) = item.content else { return }
            change(&text)
            item.content = .text(text)
        }
    }

    func removeSelectedItem() {
        if let id = items.selection { items.remove(id) }
    }

    // MARK: Audio

    func showHighlight(_ areas: [CGRect]) {
        let path = UIBezierPath()
        for area in areas { path.append(UIBezierPath(roundedRect: area.insetBy(dx: -5, dy: -5), cornerRadius: 6)) }
        highlight.path = areas.isEmpty ? nil : path.cgPath
    }

    // MARK: Gestures

    @objc private func swiped(_ gesture: UISwipeGestureRecognizer) {
        delegate?.pageDidSwipe(forward: gesture.direction == .left)
    }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        delegate?.page(page.id, didTapAt: gesture.location(in: items))
    }

    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard !allowsFinger, !editsItems else { return false }
        // Zoomed in, a sideways swipe scrolls the page instead of turning it.
        return !(gesture is UISwipeGestureRecognizer) || canvas.zoomScale <= canvas.minimumZoomScale * 1.05
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}
