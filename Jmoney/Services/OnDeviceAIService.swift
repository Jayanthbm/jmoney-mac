import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Feature-gated on-device AI wrapper using Apple Intelligence (`FoundationModels`)
/// when available on supported Apple Silicon Macs (macOS 26+).
/// Silently returns `isAvailable == false` on older macOS versions or unsupported hardware.
enum OnDeviceAIService {
    struct ParsedEntry: Sendable, Equatable {
        let amount: Double
        let note: String
        let type: String
    }

    static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            return SystemLanguageModel.default.isAvailable
        }
        #endif
        return false
    }

    /// Generates a short plain-English spending insight from pre-computed local totals.
    /// Returns `nil` when on-device AI is unavailable.
    static func spendingInsight(summary: String) async -> String? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), SystemLanguageModel.default.isAvailable {
            let session = LanguageModelSession(
                instructions: "Give one concise, practical personal finance insight in under 25 words based only on the provided INR totals."
            )
            return try? await session.respond(to: summary).content
        }
        #endif
        return nil
    }
}
