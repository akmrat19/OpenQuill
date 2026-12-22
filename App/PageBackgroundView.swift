import NotebookCore
import UIKit

/// Shows the paper or PDF behind the ink. Tiles are drawn in the background at the current zoom,
/// so text stays sharp and the main thread stays free for the pencil.
final class PageBackgroundView: UIView {
    override class var layerClass: AnyClass { PageTileLayer.self }

    init(page: Page, renderer: PageRenderer) {
        super.init(frame: CGRect(origin: .zero, size: page.size))
        isUserInteractionEnabled = false
        backgroundColor = .white
        let tiles = layer as! PageTileLayer
        tiles.tileSize = CGSize(width: 1024, height: 1024)
        tiles.levelsOfDetail = 4
        tiles.levelsOfDetailBias = 3
        tiles.render = { renderer.drawBackground(of: page, in: $0) }
        tiles.setNeedsDisplay()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

private final class PageTileLayer: CATiledLayer {
    var render: ((CGContext) -> Void)?

    override class func fadeDuration() -> CFTimeInterval { 0 }

    override func draw(in context: CGContext) { render?(context) }
}
