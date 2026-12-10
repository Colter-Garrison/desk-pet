import AppKit
import ImageIO

/// One row of a Codex pet sheet: 8 columns of 192x208 cells, timings from Codex's pet spec.
struct Anim: Equatable {
    let row: Int
    let durations: [Int]
    /// Play once and hold the last frame instead of looping.
    var holds = false
    /// Between loops, hold the first frame this long, picked at random from the range.
    var rest: ClosedRange<Int>? = nil

    var frames: Int { durations.count }

    private static func even(_ ms: Int, _ count: Int, last: Int) -> [Int] {
        Array(repeating: ms, count: count - 1) + [last]
    }

    static let idle = Anim(row: 0, durations: [280, 110, 110, 140, 140, 320])
    static let walkRight = Anim(row: 1, durations: even(120, 8, last: 220))
    static let walkLeft = Anim(row: 2, durations: even(120, 8, last: 220))
    static let wave = Anim(row: 3, durations: even(140, 4, last: 280))
    static let jump = Anim(row: 4, durations: even(140, 5, last: 280))
    static let failed = Anim(row: 5, durations: even(140, 8, last: 240), holds: true)
    // Calmer too, but with shorter pauses than working or review, since it needs you.
    static let waiting = Anim(row: 6, durations: even(220, 6, last: 340), rest: 2500...4500)
    // Slower than Codex's 120 ms, with a still pose between loops, so working reads as
    // thinking rather than constant bobbing.
    static let working = Anim(row: 7, durations: even(230, 6, last: 320), rest: 3500...6000)
    // Same calm pacing as working: a slow look-over, then a long still pause.
    static let review = Anim(row: 8, durations: even(240, 6, last: 360), rest: 4500...8000)
}

@MainActor
final class SpriteSheet {
    static let columns = 8
    static let cellAspect = 208.0 / 192.0

    let image: CGImage
    let rows: Int
    private let cellW: Int
    private let cellH: Int
    private var cache: [Int: CGImage] = [:]

    /// Rows 9 and 10 hold 16 look directions (v2 sheets only).
    var hasLookRows: Bool { rows >= 11 }

    init?(url: URL) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let cellW = image.width / Self.columns
        let cellH = Int((Double(cellW) * Self.cellAspect).rounded())
        guard cellW > 0, cellH > 0, image.height / cellH >= 9 else { return nil }
        self.image = image
        self.cellW = cellW
        self.cellH = cellH
        self.rows = image.height / cellH
    }

    func frame(row: Int, col: Int) -> CGImage? {
        guard row < rows, col < Self.columns else { return nil }
        let key = row * Self.columns + col
        if let hit = cache[key] { return hit }
        let rect = CGRect(x: col * cellW, y: row * cellH, width: cellW, height: cellH)
        let cell = image.cropping(to: rect)
        cache[key] = cell
        return cell
    }

    /// The look frame for a direction, 0 = up, counted clockwise in 16 steps.
    func look(_ index: Int) -> CGImage? {
        guard hasLookRows else { return nil }
        return frame(row: 9 + index / 8, col: index % 8)
    }
}

@MainActor
@Observable
final class Animator {
    private(set) var row = 0
    private(set) var col = 0
    private(set) var isPlayingOneShot = false
    private(set) var base: Anim = .idle

    @ObservationIgnored private var oneShot: Anim?
    @ObservationIgnored private var walking: Anim?
    @ObservationIgnored private var task: Task<Void, Never>?

    var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    func setBase(_ anim: Anim) {
        guard anim != base else { return }
        base = anim
        if oneShot == nil && walking == nil { restart() }
    }

    func play(_ anim: Anim) {
        guard !reduceMotion, walking == nil else { return }
        oneShot = anim
        restart()
    }

    /// Loops a walk while the pet is being dragged; nil goes back to what it was doing.
    func walk(_ anim: Anim?) {
        guard anim != walking, anim == nil || !reduceMotion else { return }
        walking = anim
        oneShot = nil
        restart()
    }

    private func restart() {
        task?.cancel()
        task = Task { @MainActor [weak self] in await self?.run() }
    }

    private func run() async {
        // Look frames stay off while a walk or a one-shot is playing.
        isPlayingOneShot = walking != nil || oneShot != nil
        if let walking {
            while await play(frames: walking) {}
            return
        }
        if let shot = oneShot {
            // A cancelled pass leaves the state to whatever replaced it.
            guard await play(frames: shot) else { return }
            isPlayingOneShot = false
            oneShot = nil
        }
        while !Task.isCancelled {
            let anim = base
            if reduceMotion {
                show(anim.row, anim.holds ? anim.frames - 1 : 0)
                return
            }
            guard await play(frames: anim), !anim.holds else { return }
            if let rest = anim.rest {
                show(anim.row, 0)
                try? await Task.sleep(for: .milliseconds(Int.random(in: rest)))
                if Task.isCancelled { return }
            }
        }
    }

    /// Steps through one pass of the row. False when cancelled part way.
    private func play(frames anim: Anim) async -> Bool {
        for (i, ms) in anim.durations.enumerated() {
            show(anim.row, i)
            try? await Task.sleep(for: .milliseconds(ms))
            if Task.isCancelled { return false }
        }
        return true
    }

    private func show(_ r: Int, _ c: Int) {
        if row != r { row = r }
        if col != c { col = c }
    }
}
