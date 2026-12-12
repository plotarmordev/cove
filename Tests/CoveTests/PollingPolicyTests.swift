import Dispatch
import Testing
@testable import Cove

@Test func activeVMsPollLessOftenThanEveryFewSecondsAndStoppedVMsBackOff() {
    let policy = PollingPolicy()
    #expect(policy.interval(for: .running) == .seconds(10))
    #expect(policy.interval(for: .starting) == .seconds(10))
    #expect(policy.interval(for: .stopped) == .seconds(30))
    #expect(policy.interval(for: .unknown) == .seconds(30))
}

@Test func displayAndSystemSleepGatePollingIndependently() {
    var policy = PollingPolicy()
    policy.setSleeping(true, source: .display)
    #expect(policy.interval(for: .running) == nil)
    policy.setSleeping(true, source: .system)
    policy.setSleeping(false, source: .display)
    #expect(policy.interval(for: .stopped) == nil)
    policy.setSleeping(false, source: .system)
    #expect(policy.interval(for: .running) == .seconds(10))
    policy.setSleeping(true, source: .system)
    policy.setSleeping(true, source: .display)
    policy.setSleeping(false, source: .system)
    #expect(policy.interval(for: .running) == nil)
    policy.setSleeping(false, source: .display)
    #expect(policy.interval(for: .stopped) == .seconds(30))
}
