import Dependencies
import Foundation

/// Whether now is a good time to make briefs nobody is waiting for.
struct BriefConditions: Sendable {
    /// False where there is no model to use: Apple Intelligence is off, still
    /// loading, or not on this device.
    var isModelAvailable: @Sendable () -> Bool
    /// False in Low Power Mode and while the device is hot.
    var hasPowerToSpare: @Sendable () -> Bool
}

private enum BriefConditionsKey: DependencyKey {
    static var liveValue: BriefConditions {
        BriefConditions(
            isModelAvailable: { ArticleAIClient.live.availability() == .available },
            hasPowerToSpare: {
                let process = ProcessInfo.processInfo
                guard !process.isLowPowerModeEnabled else { return false }
                return process.thermalState == .nominal || process.thermalState == .fair
            }
        )
    }

    /// No model, so no test makes briefs without asking to.
    static var testValue: BriefConditions {
        BriefConditions(isModelAvailable: { false }, hasPowerToSpare: { true })
    }
}

extension DependencyValues {
    var briefConditions: BriefConditions {
        get { self[BriefConditionsKey.self] }
        set { self[BriefConditionsKey.self] = newValue }
    }
}
