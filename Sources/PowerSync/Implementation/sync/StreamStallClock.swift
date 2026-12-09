import Foundation

/// The arithmetic of the stream liveness watch, on nanoseconds of the monotonic clock. It never traps: whatever the
/// timeout and whatever order the clock readings arrive in.
enum StreamStallClock {
    /// The longest stall timeout honoured, a day. Anything longer, infinite included, is clamped to it.
    static let maximumTimeout: TimeInterval = 86_400

    /// The shortest stall timeout honoured, a second. A shorter positive one is raised to it: a limit that rounds to
    /// zero would make the watch loop without sleeping and restart the stream over and over.
    static let minimumTimeout: TimeInterval = 1

    /// Nanoseconds on the monotonic clock, which keeps counting while the device sleeps and does not follow
    /// changes of the system clock.
    static func now() -> UInt64 {
        clock_gettime_nsec_np(CLOCK_MONOTONIC)
    }

    /// The timeout in nanoseconds, between ``minimumTimeout`` and ``maximumTimeout``. Zero for a timeout that is not
    /// positive or not a number, which turns the watch off.
    static func limit(forTimeout timeout: TimeInterval) -> UInt64 {
        guard timeout > 0 else { return 0 }
        return UInt64(max(minimumTimeout, min(timeout, maximumTimeout)) * 1_000_000_000)
    }

    /// Nanoseconds left until a wait that began at `waitingSince` (or at `now`, when nothing waits) has lasted
    /// `limit`; zero once that moment has come.
    static func remaining(waitingSince: UInt64?, now: UInt64, limit: UInt64) -> UInt64 {
        let deadline = (waitingSince ?? now) &+ limit
        return deadline > now ? deadline - now : 0
    }

    /// Whether a wait that began at `waitingSince` has lasted `limit` at `now`.
    static func hasStalled(waitingSince: UInt64?, now: UInt64, limit: UInt64) -> Bool {
        guard let waitingSince else { return false }
        return waitingSince &+ limit <= now
    }
}
