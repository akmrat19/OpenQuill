import NotebookCore
import PencilKit

enum ShapeSnapper {
    /// Returns a clean version of a rough stroke in the same ink, or nil if it is not a shape.
    static func snap(_ stroke: PKStroke) -> PKStroke? {
        let path = stroke.path
        guard path.count > 0 else { return nil }
        let rough = path.interpolatedPoints(by: .distance(4)).map { $0.location.applying(stroke.transform) }
        guard let shape = ShapeRecognizer.recognize(rough) else { return nil }

        let count = CGFloat(path.count)
        let width = path.reduce(0) { $0 + $1.size.width } / count
        let height = path.reduce(0) { $0 + $1.size.height } / count
        let opacity = path.reduce(0) { $0 + $1.opacity } / count
        let force = path.reduce(0) { $0 + $1.force } / count
        let sample = path[path.count / 2]
        let duration = path[path.count - 1].timeOffset

        let outline = shape.outline()
        let points = outline.enumerated().map { index, location in
            PKStrokePoint(location: location, timeOffset: duration * Double(index) / Double(outline.count),
                          size: CGSize(width: width, height: height), opacity: opacity, force: force,
                          azimuth: sample.azimuth, altitude: sample.altitude)
        }
        // Keeping the creation date keeps the stroke linked to any audio recording.
        return PKStroke(ink: stroke.ink, path: PKStrokePath(controlPoints: points, creationDate: path.creationDate))
    }
}
