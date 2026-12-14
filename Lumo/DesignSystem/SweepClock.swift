import Observation
import QuartzCore
import SwiftUI
import UIKit

/// One shared clock for all grid sweep cards (a single CADisplayLink instead of one animation per card).
///
/// - AFTER is the resting state: unranked, off-screen and not-yet-started cards show AFTER.
/// - Cards register while ≥60% visible; each gets a rank = its position among the visible cards
///   (reading order). `SweepWave` starts one card every 1.6s and loops, so at most 2 cards are off AFTER.
/// - `scrollDidMove()` pauses the clock; it resumes 0.3s after the last call and restarts the wave.
///   Cards caught mid-sweep first ease back to AFTER over `resetDuration` (ease-out), then the wave starts.
/// - `restart(_:)` (after a press-and-hold) keeps one card on AFTER until its next turn.
/// - Off when disabled (Reduce Motion) or in Low Power Mode; cards then show the after image.
/// - The display link only runs while there is something to animate.
@MainActor
@Observable
final class SweepClock {
    /// Seconds since the current wave started. Frozen while paused.
    private(set) var elapsed: TimeInterval = 0
    /// Visible card id → rank (0 = first visible card in grid order).
    private(set) var ranks: [String: Int] = [:]
    private(set) var isPaused = false
    private(set) var isEnabled = true
    private(set) var isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled

    let wave: SweepWave
    /// How long mid-sweep cards take to ease back to AFTER when the wave restarts.
    let resetDuration: TimeInterval = 0.25
    /// Where each card was when the wave restarted (only cards that were not on AFTER).
    private var resetFrom: [String: CGFloat] = [:]
    /// Cards that skip their current turn (released after a press): id → cycle index to skip.
    private var skippedCycle: [String: Int] = [:]
    /// Delay before the wave starts (= resetDuration when something had to ease back).
    private var waveDelay: TimeInterval = 0

    /// True when cards should sweep; false = static after image (long-press shows before).
    var isAnimating: Bool { isEnabled && !isLowPowerMode }

    @ObservationIgnored private var visible: [String: Int] = [:]
    @ObservationIgnored private var epoch: CFTimeInterval = CACurrentMediaTime()
    @ObservationIgnored private var displayLink: CADisplayLink?
    @ObservationIgnored private var resumeTask: Task<Void, Never>?
    @ObservationIgnored private var powerObserver: NSObjectProtocol?

    init(wave: SweepWave = SweepWave()) {
        self.wave = wave
        powerObserver = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
                self?.updateDisplayLink()
            }
        }
    }

    /// Progress for a card (0 = before, 1 = after); AFTER when the card has no rank.
    func progress(for id: String) -> CGFloat {
        guard let rank = ranks[id] else { return 1 }
        if elapsed < waveDelay, let from = resetFrom[id] {
            let t = elapsed / waveDelay
            let easeOut = 1 - (1 - t) * (1 - t)
            return from + (1 - from) * CGFloat(easeOut)
        }
        let time = elapsed - waveDelay
        if let skipped = skippedCycle[id], skipped == wave.cycleIndex(rank: rank, count: ranks.count, time: time) {
            return 1
        }
        return wave.progress(rank: rank, count: ranks.count, time: time)
    }

    /// Register or unregister a card. `order` is its index in the grid.
    func setVisible(_ id: String, order: Int, _ isVisible: Bool) {
        if isVisible {
            guard visible[id] != order else { return }
            visible[id] = order
        } else {
            guard visible.removeValue(forKey: id) != nil else { return }
        }
        if !isPaused { restartWave() }
        updateDisplayLink()
    }

    /// Keep one card on AFTER for the rest of its current turn (it sweeps again on its next turn).
    func restart(_ id: String) {
        guard let rank = ranks[id],
              let cycle = wave.cycleIndex(rank: rank, count: ranks.count, time: elapsed - waveDelay)
        else { return }
        skippedCycle[id] = cycle
    }

    /// Call on every scroll offset change.
    func scrollDidMove() {
        if !isPaused {
            isPaused = true
            updateDisplayLink()
        }
        resumeTask?.cancel()
        resumeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self else { return }
            isPaused = false
            restartWave()
            updateDisplayLink()
        }
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        restartWave()
        updateDisplayLink()
    }

    // MARK: Private

    private func restartWave() {
        // Remember cards caught mid-sweep so they ease back to AFTER instead of jumping.
        var from: [String: CGFloat] = [:]
        for id in ranks.keys where visible[id] != nil {
            let current = progress(for: id)
            if current < 0.999 { from[id] = current }
        }
        resetFrom = from
        skippedCycle = [:]
        waveDelay = from.isEmpty ? 0 : resetDuration

        let ordered = visible.sorted { $0.value < $1.value }.map(\.key)
        let newRanks = Dictionary(uniqueKeysWithValues: ordered.enumerated().map { ($1, $0) })
        if newRanks != ranks { ranks = newRanks }
        epoch = CACurrentMediaTime()
        elapsed = 0
    }

    private func updateDisplayLink() {
        let shouldRun = isAnimating && !isPaused && !visible.isEmpty
        if shouldRun, displayLink == nil {
            let link = CADisplayLink(target: DisplayLinkTarget { [weak self] in MainActor.assumeIsolated { self?.tick() } },
                                     selector: #selector(DisplayLinkTarget.step(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            link.add(to: .main, forMode: .common)
            displayLink = link
        } else if !shouldRun, let link = displayLink {
            link.invalidate()
            displayLink = nil
        }
    }

    private func tick() {
        elapsed = CACurrentMediaTime() - epoch
    }
}

/// CADisplayLink needs an NSObject target; this forwards to a closure.
private final class DisplayLinkTarget: NSObject {
    private let action: () -> Void

    init(_ action: @escaping () -> Void) {
        self.action = action
    }

    @objc func step(_ link: CADisplayLink) {
        action()
    }
}
