import Foundation
import MysliCore
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Sums up what a meeting was about with Apple's on-device language model
/// (Apple Intelligence, macOS 26), so the transcript never leaves the Mac.
/// Who it was with is added to the title separately.
enum MeetingTitler {
    enum Outcome: Sendable {
        case titled(String)
        /// Why there's no title, for transcribe.log.
        case skipped(String)
    }

    static func title(for document: TranscriptDocument) async -> Outcome {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            return await generate(for: document)
        }
        #endif
        return .skipped("needs macOS 26 with Apple Intelligence")
    }

    #if canImport(FoundationModels)
    @available(macOS 26.0, *)
    private static func generate(for document: TranscriptDocument) async -> Outcome {
        let model = SystemLanguageModel.default
        switch model.availability {
        case .available:
            break
        case .unavailable(.appleIntelligenceNotEnabled):
            return .skipped("Apple Intelligence is off (System Settings → Apple Intelligence & Siri)")
        case .unavailable(.deviceNotEligible):
            return .skipped("this Mac can't run Apple Intelligence")
        case .unavailable(.modelNotReady):
            return .skipped("the Apple Intelligence model is still downloading")
        case .unavailable(let other):
            return .skipped("the on-device model is unavailable (\(other))")
        }

        // The model's context is about 4,000 tokens: try a long excerpt,
        // then a shorter one if that doesn't fit (Finnish uses more tokens
        // per character than English).
        var lastError = "nothing was said"
        for budget in [6_000, 2_500] {
            guard let prompt = AutoTitle.prompt(for: document, maxCharacters: budget) else {
                return .skipped(lastError)
            }
            let session = LanguageModelSession(model: model, instructions: AutoTitle.instructions)
            do {
                let response = try await session.respond(
                    to: prompt,
                    options: GenerationOptions(temperature: 0.2, maximumResponseTokens: 40)
                )
                guard let title = AutoTitle.clean(response.content) else {
                    return .skipped("the model's answer wasn't a title: \(response.content.prefix(80))")
                }
                return .titled(title)
            } catch LanguageModelSession.GenerationError.exceededContextWindowSize {
                lastError = "the transcript didn't fit the model's context"
                continue
            } catch LanguageModelSession.GenerationError.unsupportedLanguageOrLocale {
                return .skipped("Apple Intelligence doesn't support this call's language")
            } catch {
                return .skipped("the on-device model failed: \(error)")
            }
        }
        return .skipped(lastError)
    }
    #endif
}
