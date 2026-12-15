import Testing
import Foundation
@testable import GhostedCore

@Suite("Onboarding")
struct OnboardingTests {

    @Test("Steps run in a fixed order, each with text and a symbol")
    func order() {
        #expect(OnboardingStep.allCases.first == .welcome)
        #expect(OnboardingStep.allCases.last == .connect)
        #expect(OnboardingStep.count == 7)
        for step in OnboardingStep.allCases {
            #expect(!step.title.isEmpty && !step.summary.isEmpty && !step.symbol.isEmpty)
            #expect(!step.instructions.isEmpty)
        }
    }

    @Test("next and previous walk the whole list and stop at the ends")
    func walking() {
        var step = OnboardingStep.welcome
        var seen = [step]
        while let n = step.next { step = n; seen.append(n) }
        #expect(seen == OnboardingStep.allCases)
        #expect(OnboardingStep.welcome.previous == nil)
        #expect(OnboardingStep.connect.next == nil)
        #expect(OnboardingStep.diskImage.previous == .pairingFile)
        #expect(OnboardingStep.welcome.position == 1 && OnboardingStep.connect.position == 7)
    }

    @Test("The background step states the limits instead of promising more")
    func honestLimits() {
        let text = BackgroundLimits.lines.joined(separator: " ").lowercased()
        #expect(text.contains("swipe"))
        #expect(text.contains("cannot be guaranteed"))
        #expect(text.contains("7 days"))
        #expect(OnboardingStep.background.instructions == BackgroundLimits.lines)
    }

    @Test("Completion is remembered, and can be reset")
    func progress() throws {
        let suite = "ghosted.test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(!OnboardingProgress.isCompleted(defaults: defaults))
        OnboardingProgress.markCompleted(defaults: defaults)
        #expect(OnboardingProgress.isCompleted(defaults: defaults))
        OnboardingProgress.reset(defaults: defaults)
        #expect(!OnboardingProgress.isCompleted(defaults: defaults))
    }
}
