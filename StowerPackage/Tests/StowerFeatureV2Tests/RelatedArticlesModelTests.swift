import Foundation
@testable import StowerData
@testable import StowerFeature
import Testing

/// Files 60 sample articles with the real model and counts the pairs the
/// library would call related. Opt-in, like `FoundationModelsIntegrationTests`.
///
/// "Wrong" means labelled differently. Some of those pairs are still fair
/// company, such as two articles about city streets.
@Suite(.serialized, .enabled(if: kFoundationModelTestsEnabled))
struct RelatedArticlesModelTests {
    @Test(arguments: ["chosen on", "held out"])
    func mostOfferedPairsBelongTogether(_ name: String) async throws {
        let samples = name == "held out" ? RelatedArticleSample.heldOut : RelatedArticleSample.chosenOn
        let client = ArticleTopicsClient.live
        var filed = [(sample: RelatedArticleSample, topics: ArticleTopics)]()
        for sample in samples {
            filed.append((sample, try await client.topics(sample.source)))
        }

        var pairs = [(line: String, likeness: Float, belongs: Bool)]()
        for (index, first) in filed.enumerated() {
            for second in filed[(index + 1)...] {
                pairs.append(
                    (
                        "\(first.sample.source.title) | \(second.sample.source.title)",
                        first.topics.likeness(to: second.topics),
                        first.sample.label == second.sample.label
                    )
                )
            }
        }
        pairs.sort { $0.likeness > $1.likeness }
        let offered = pairs.filter { $0.likeness >= ArticleTopics.relatedLikeness }
        let right = offered.count(where: \.belongs)

        print("\(name): \(right) right of \(offered.count) offered, \(pairs.count(where: \.belongs)) pairs belong")
        for pair in pairs.prefix(offered.count + 12) {
            print(String(format: "%.3f", pair.likeness), pair.belongs ? "right" : "WRONG", pair.line)
        }
        for entry in filed {
            print(entry.sample.label, entry.topics.subject ?? "-", entry.topics.topics)
        }
        #expect(offered.count >= 5)
        #expect(Double(right) >= 0.7 * Double(offered.count))
    }
}
