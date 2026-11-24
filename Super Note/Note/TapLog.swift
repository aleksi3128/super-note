import UIKit

/// Journal des contacts à plusieurs doigts sur le canvas, pour régler le tap
/// à deux doigts (annuler) d'après la vraie façon de taper.
///
/// Une ligne JSON par contact dans `Library/Application Support/TapLog.jsonl`,
/// plus des événements : annulation par le geste, rétablissement juste après
/// (signe d'un faux déclenchement).
final class TapLog {
    static let shared = TapLog()

    private let url: URL
    private let queue = DispatchQueue(label: "TapLog")
    private let formatter = ISO8601DateFormatter()
    /// Dernière annulation déclenchée par le tap à deux doigts.
    private(set) var lastGestureUndo: Date?

    private init() {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        url = folder.appending(path: "TapLog.jsonl")
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    }

    func noteGestureUndo() {
        lastGestureUndo = Date()
        write(["event": "gestureUndo"])
    }

    /// Rétablir peu après une annulation par le geste : probablement un faux tap.
    func noteRedo() {
        guard let lastGestureUndo else { return }
        let delay = Date().timeIntervalSince(lastGestureUndo)
        guard delay < 15 else { return }
        write(["event": "redoAfterGestureUndo", "secondsAfterUndo": round3(delay)])
    }

    func write(_ record: [String: Any]) {
        var record = record
        record["time"] = formatter.string(from: Date())
        queue.async { [url] in
            guard let data = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]) else { return }
            if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 3_000_000 {
                try? FileManager.default.removeItem(at: url)
            }
            if !FileManager.default.fileExists(atPath: url.path) {
                FileManager.default.createFile(atPath: url.path, contents: nil)
            }
            guard let handle = try? FileHandle(forWritingTo: url) else { return }
            _ = try? handle.seekToEnd()
            handle.write(data + Data("\n".utf8))
            try? handle.close()
        }
    }
}

func round3(_ value: Double) -> Double { (value * 1000).rounded() / 1000 }

/// Observe sans jamais reconnaître : chaque séquence de contacts au doigt
/// d'au moins deux points est mesurée puis écrite dans le journal.
final class TouchLogRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private struct Track {
        var start: CGPoint
        var began: TimeInterval
        var maxMove: CGFloat = 0
        var minRadius: CGFloat
        var maxRadius: CGFloat
        var ended: TimeInterval?
        var cancelled = false
    }

    /// État du crayon au moment du premier contact.
    var pencilState: () -> (drawing: Bool, secondsSinceActivity: Double?) = { (false, nil) }

    private var tracks: [ObjectIdentifier: Track] = [:]
    private var order: [ObjectIdentifier] = []
    private var sequenceStart: TimeInterval = 0
    private var wallStart = Date()
    private var pencilAtStart: (drawing: Bool, secondsSinceActivity: Double?) = (false, nil)

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        delegate = self
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if tracks.isEmpty {
            sequenceStart = event.timestamp
            wallStart = Date()
            pencilAtStart = pencilState()
        }
        for touch in touches {
            let id = ObjectIdentifier(touch)
            tracks[id] = Track(
                start: touch.location(in: view), began: event.timestamp,
                minRadius: touch.majorRadius, maxRadius: touch.majorRadius
            )
            order.append(id)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        for touch in touches {
            guard var track = tracks[ObjectIdentifier(touch)] else { continue }
            let point = touch.location(in: view)
            track.maxMove = max(track.maxMove, hypot(point.x - track.start.x, point.y - track.start.y))
            track.minRadius = min(track.minRadius, touch.majorRadius)
            track.maxRadius = max(track.maxRadius, touch.majorRadius)
            tracks[ObjectIdentifier(touch)] = track
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        finish(touches, at: event.timestamp, cancelled: false)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        finish(touches, at: event.timestamp, cancelled: true)
    }

    private func finish(_ touches: Set<UITouch>, at timestamp: TimeInterval, cancelled: Bool) {
        for touch in touches {
            guard var track = tracks[ObjectIdentifier(touch)] else { continue }
            track.ended = timestamp
            track.cancelled = cancelled
            tracks[ObjectIdentifier(touch)] = track
        }
        guard tracks.values.allSatisfy({ $0.ended != nil }) else { return }
        if tracks.count >= 2 { log(endedAt: timestamp) }
        state = .failed
    }

    override func reset() {
        super.reset()
        tracks = [:]
        order = []
    }

    private func log(endedAt end: TimeInterval) {
        let ordered = order.compactMap { tracks[$0] }
        let begins = ordered.map(\.began)
        let points = ordered.map(\.start)
        var maxSpread: CGFloat = 0
        for i in points.indices {
            for j in points.indices where j > i {
                maxSpread = max(maxSpread, hypot(points[i].x - points[j].x, points[i].y - points[j].y))
            }
        }
        var record: [String: Any] = [
            "event": "multiTouch",
            "touches": ordered.count,
            "durationS": round3(end - sequenceStart),
            "staggerS": round3((begins.max() ?? 0) - (begins.min() ?? 0)),
            "spreadPt": Double(maxSpread.rounded()),
            "maxMovePt": ordered.map { Double($0.maxMove.rounded()) },
            "radiusPt": ordered.map { [Double($0.minRadius.rounded()), Double($0.maxRadius.rounded())] },
            "cancelled": ordered.map(\.cancelled),
            "pencilDrawing": pencilAtStart.drawing,
        ]
        if let since = pencilAtStart.secondsSinceActivity { record["secondsSincePencil"] = round3(since) }
        let started = wallStart
        // Le geste d'annulation est traité juste après : on attend un peu pour savoir s'il a eu lieu.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            if let undo = TapLog.shared.lastGestureUndo, undo >= started { record["triggeredUndo"] = true } else { record["triggeredUndo"] = false }
            TapLog.shared.write(record)
        }
    }
}
