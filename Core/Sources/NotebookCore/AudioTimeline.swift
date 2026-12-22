#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

/// Links a recording to the strokes written while it ran, using each stroke's creation time.
public struct AudioTimeline: Sendable {
    public struct Mark: Equatable, Sendable {
        public var page: UUID
        public var start: TimeInterval
        public var end: TimeInterval
        public var bounds: CGRect
    }

    public let marks: [Mark]

    public init(recording: Recording, strokes: [(page: UUID, date: Date, duration: TimeInterval, bounds: CGRect)]) {
        marks = strokes.compactMap { stroke in
            let start = stroke.date.timeIntervalSince(recording.startedAt)
            guard start >= 0, start <= recording.duration else { return nil }
            return Mark(page: stroke.page, start: start, end: start + stroke.duration, bounds: stroke.bounds)
        }
        .sorted { $0.start < $1.start }
    }

    /// Strokes being written at `time`, or finished within the last `linger` seconds.
    public func active(at time: TimeInterval, linger: TimeInterval = 1.5) -> [Mark] {
        marks.filter { $0.start <= time && time <= $0.end + linger }
    }

    /// The page being written on at `time`.
    public func page(at time: TimeInterval) -> UUID? {
        marks.last { $0.start <= time }?.page
    }

    /// The time at which the stroke under `point` was written.
    public func time(at point: CGPoint, on page: UUID, tolerance: CGFloat = 12) -> TimeInterval? {
        marks
            .filter { $0.page == page && $0.bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(point) }
            .min { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }?
            .start
    }
}
