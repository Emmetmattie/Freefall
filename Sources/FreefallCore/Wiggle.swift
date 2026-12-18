import Foundation

/// Spots a quick side-to-side shake of the pointer: several direction changes, each a real move,
/// all within about a second. A pointer just passing by never counts.
public struct WiggleDetector {
    public var minSwing: Double = 14          // points the pointer must travel before a turn counts
    public var turnsNeeded = 4
    public var window: TimeInterval = 1.0
    public var cooldown: TimeInterval = 2.5

    private var lastX: Double?
    private var direction = 0                 // -1 left, 1 right
    private var extreme = 0.0                 // where the current swing started
    private var turns: [TimeInterval] = []
    private var lastFire: TimeInterval = -.infinity

    public init() {}

    /// Feed every pointer move. `inZone` is whether it is at the notch. Returns true once per wiggle.
    public mutating func feed(x: Double, time: TimeInterval, inZone: Bool) -> Bool {
        guard inZone else { reset(); return false }
        defer { lastX = x }
        guard let last = lastX else { extreme = x; return false }
        let dx = x - last
        guard dx != 0 else { return false }
        let dir = dx > 0 ? 1 : -1
        if direction == 0 { direction = dir; extreme = last; return false }
        if dir != direction {
            if abs(last - extreme) >= minSwing { turns.append(time) }   // the swing that just ended was big enough
            direction = dir
            extreme = last
        }
        turns.removeAll { time - $0 > window }
        if turns.count >= turnsNeeded, time - lastFire > cooldown {
            lastFire = time
            turns.removeAll()
            return true
        }
        return false
    }

    public mutating func reset() { lastX = nil; direction = 0; turns.removeAll() }
}
