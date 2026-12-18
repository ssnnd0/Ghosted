import Testing
import Foundation
@testable import GhostedCore

@Suite("Status and stability")
struct GhostedStatusTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("A clean running session is steady, a session that is not running is unknown")
    func clean() {
        let t = StabilityTracker()
        #expect(t.stability(for: .running, now: now) == .steady)
        #expect(t.stability(for: .off, now: now) == .unknown)
        #expect(t.stability(for: .starting, now: now) == .unknown)
        #expect(t.stability(for: .ready, now: now) == .unknown)
    }

    @Test("Drops make it shaky, then unstable; old drops age out")
    func drops() {
        var t = StabilityTracker()
        t.recordDrop(at: now)
        #expect(t.stability(for: .running, now: now) == .shaky)
        t.recordDrop(at: now + 10)
        #expect(t.stability(for: .running, now: now + 10) == .shaky)
        t.recordDrop(at: now + 20)
        #expect(t.stability(for: .running, now: now + 20) == .unstable)
        let later = now + 20 + StabilityTracker.window + 1
        #expect(t.recentDrops(now: later) == 0)
        #expect(t.stability(for: .running, now: later) == .steady)
    }

    @Test("Recovering is shaky on a first drop and unstable on repeats; blocked is always unstable")
    func recovering() {
        var t = StabilityTracker()
        t.recordDrop(at: now)
        #expect(t.stability(for: .recovering, now: now) == .shaky)
        t.recordDrop(at: now + 5)
        #expect(t.stability(for: .recovering, now: now + 5) == .unstable)
        #expect(StabilityTracker().stability(for: .blocked, now: now) == .unstable)
    }

    @Test("Reset forgets earlier drops")
    func reset() {
        var t = StabilityTracker()
        t.recordDrop(at: now)
        t.reset()
        #expect(t.recentDrops(now: now) == 0)
    }

    @Test("A status that stopped updating is stale, but only while something is running")
    func stale() {
        let live = GhostedStatus(run: .running, stability: .steady, mode: "drive", updatedAt: now)
        #expect(!live.isStale(now: now + GhostedStatus.staleAfter))
        #expect(live.isStale(now: now + GhostedStatus.staleAfter + 1))
        #expect(live.headline(now: now + 500) == "Not updating")
        #expect(!GhostedStatus.off(at: now).isStale(now: now + 9999))
    }

    @Test("Wording reads naturally")
    func wording() {
        var s = GhostedStatus(run: .running, stability: .shaky, mode: "drive", recentDrops: 1, updatedAt: now)
        #expect(s.headline(now: now) == "Running")
        #expect(s.summary(now: now) == "Drive · 1 drop in 10 min")
        s.recentDrops = 0; s.stability = .steady
        #expect(s.summary(now: now) == "Drive · Steady")
        s.run = .blocked; s.detail = "Pairing file rejected"
        #expect(s.summary(now: now) == "Pairing file rejected")
        #expect(GhostedStatus.off(at: now).summary(now: now) == "Using your real location")
    }

    @Test("A status survives the round trip the widget depends on")
    func roundTrip() throws {
        let s = GhostedStatus(run: .recovering, stability: .unstable, mode: "walk",
                              runningSince: now - 90, recentDrops: 3, detail: "Retrying", updatedAt: now)
        let data = try #require(GhostedStatusStore.encode(s))
        #expect(GhostedStatusStore.decode(data) == s)
        #expect(GhostedStatusStore.decode(Data("nope".utf8)) == nil)
    }
}
