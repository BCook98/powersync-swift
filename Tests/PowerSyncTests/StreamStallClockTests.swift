import Foundation
@testable import PowerSync
import Testing

struct StreamStallClockTests {
    private let second: UInt64 = 1_000_000_000

    @Test func aDeadlineExactlyAtOrJustPastNowLeavesNothingToWait() {
        // The deadline is 5 s after the wait began; the clock is read at the deadline, a nanosecond past it and far past it.
        for now in [10 * second + 5 * second, 15 * second + 1, 100 * second] {
            #expect(StreamStallClock.remaining(waitingSince: 10 * second, now: now, limit: 5 * second) == 0)
            #expect(StreamStallClock.hasStalled(waitingSince: 10 * second, now: now, limit: 5 * second))
        }
    }

    @Test func aDeadlineJustBeforeNowStillHasTheDifferenceToWait() {
        #expect(StreamStallClock.remaining(waitingSince: 10 * second, now: 15 * second - 1, limit: 5 * second) == 1)
        #expect(!StreamStallClock.hasStalled(waitingSince: 10 * second, now: 15 * second - 1, limit: 5 * second))
    }

    @Test func nothingWaitingWaitsTheWholeLimitAndNeverStalls() {
        #expect(StreamStallClock.remaining(waitingSince: nil, now: 7 * second, limit: 3 * second) == 3 * second)
        #expect(!StreamStallClock.hasStalled(waitingSince: nil, now: 1_000 * second, limit: 3 * second))
    }

    @Test func aWaitThatBeganAtTheEdgeOfTheClockRangeDoesNotOverflow() {
        #expect(StreamStallClock.remaining(waitingSince: .max - 1, now: .max, limit: 60 * second) == 0)
        _ = StreamStallClock.hasStalled(waitingSince: .max, now: 0, limit: .max)
    }

    @Test(arguments: [TimeInterval.infinity, 1e300, Double.greatestFiniteMagnitude, 86_401, 86_400])
    func hugeTimeoutsAreClampedToADay(timeout: TimeInterval) {
        #expect(StreamStallClock.limit(forTimeout: timeout) == 86_400 * second)
    }

    @Test(arguments: [TimeInterval.nan, 0, -1, -TimeInterval.infinity])
    func timeoutsThatAreNotPositiveMeanNoLimit(timeout: TimeInterval) {
        #expect(StreamStallClock.limit(forTimeout: timeout) == 0)
    }

    @Test func anOrdinaryTimeoutIsConvertedToNanoseconds() {
        #expect(StreamStallClock.limit(forTimeout: 60) == 60 * second)
        #expect(StreamStallClock.limit(forTimeout: 2.5) == 2_500_000_000)
    }

    /// A limit of zero would make the watch loop without sleeping, so a short positive timeout is raised to a second.
    @Test(arguments: [0.3, 0.001, 1e-9, 1e-300, Double.leastNonzeroMagnitude, 1])
    func aShortPositiveTimeoutIsRaisedToASecond(timeout: TimeInterval) {
        #expect(StreamStallClock.limit(forTimeout: timeout) == second)
    }
}
