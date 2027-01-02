import ConcurrencyExtras
import Foundation
@testable import StowerData
@testable import StowerFeature
import Testing

/// How a brief is put together around the model: guided generation first,
/// plain text when that is refused, and nothing saved that fails its check.
@Suite
struct ArticleBriefMakerTests {
    private static let article = """
        The harbor light was built in 1871. Mara Voss repaired its lens over four winters. \
        The town opens the tower on Sundays and 1,200 people came last year.
        """
    private static let good = ArticleBrief(
        point: "Mara Voss repaired the 1871 harbor light's lens by hand.",
        takeaways: ["It took four winters.", "1,200 people visited last year.", "The tower opens on Sundays."],
        kind: .story
    )
    private static let goodText = """
        Kind: story
        Point: Mara Voss repaired the harbor light's lens.
        Takeaways:
        - It took four winters.
        - The tower opens on Sundays.
        """

    private func request(_ text: String = Self.article) -> ArticleBriefRequest {
        ArticleBriefRequest(title: "Lens repair", author: "Jo Lind", siteName: "Harbor News", plainText: text)
    }

    @Test
    func usesGuidedGenerationAndTellsItWhoWroteTheArticle() async throws {
        let prompts = LockIsolated([String]())
        let maker = ArticleBriefMaker(
            model: .stub { prompt in
                prompts.withValue { $0.append(prompt) }
                return Self.good
            }
        )
        #expect(try await maker.make(request()) == Self.good)
        let prompt = try #require(prompts.value.first)
        #expect(prompts.value.count == 1)
        #expect(prompt.contains("Title: Lens repair"))
        #expect(prompt.contains("Author: Jo Lind"))
        #expect(prompt.contains("Site: Harbor News"))
        #expect(prompt.contains(Self.article))
    }

    @Test
    func fallsBackToPlainTextWhenGuidedGenerationIsRefused() async throws {
        let maker = ArticleBriefMaker(
            model: .stub(
                guided: { _ in throw BriefModelError.refused },
                plain: { _ in Self.goodText }
            )
        )
        let brief = try await maker.make(request())
        #expect(brief.point == "Mara Voss repaired the harbor light's lens.")
        #expect(brief.takeaways.count == 2)
    }

    @Test
    func aRefusalInPlainTextMeansNoBrief() async {
        let plainCalls = LockIsolated(0)
        let maker = ArticleBriefMaker(
            model: .stub(
                guided: { _ in throw BriefModelError.refused },
                plain: { _ in
                    plainCalls.withValue { $0 += 1 }
                    return "I'm sorry, but I can't assist with that."
                }
            )
        )
        await #expect(throws: BriefModelError.noUsableBrief) { try await maker.make(request()) }
        #expect(plainCalls.value == 2)
    }

    @Test
    func dropsATakeawayWithAnInventedNumber() async throws {
        var draft = Self.good
        draft.takeaways.append("Visitors rated it 10/10.")
        let maker = ArticleBriefMaker(model: .stub { [draft] _ in draft })
        #expect(try await maker.make(request()) == Self.good)
    }

    @Test
    func anotherTryIsMadeForMoreTakeawaysAndTheBetterOneKept() async throws {
        let calls = LockIsolated(0)
        let maker = ArticleBriefMaker(
            model: .stub { _ in
                calls.withValue { $0 += 1 }
                var draft = Self.good
                draft.takeaways = calls.value == 1 ? Array(Self.good.takeaways.prefix(2)) : ["It took four winters."]
                return draft
            }
        )
        #expect(try await maker.make(request()).takeaways.count == 2)
        #expect(calls.value == 2)
    }

    @Test
    func anInventedNumberInThePointIsRetriedOnce() async throws {
        let calls = LockIsolated(0)
        let maker = ArticleBriefMaker(
            model: .stub { _ in
                calls.withValue { $0 += 1 }
                var draft = Self.good
                if calls.value == 1 { draft.point = "Mara Voss repaired 12 lenses." }
                return draft
            }
        )
        #expect(try await maker.make(request()) == Self.good)
        #expect(calls.value == 2)
    }

    @Test
    func aThirdInventedNumberInThePointGivesUp() async {
        let calls = LockIsolated(0)
        let maker = ArticleBriefMaker(
            model: .stub { _ in
                calls.withValue { $0 += 1 }
                var draft = Self.good
                draft.point = "Mara Voss repaired 12 lenses."
                return draft
            }
        )
        await #expect(throws: BriefModelError.noUsableBrief) { try await maker.make(request()) }
        #expect(calls.value == 3)
    }

    /// 1,200 is in the article, but it is not how many lenses there were.
    @Test
    func aNumberUsedForSomethingElseIsRetriedAndThenLeftOut() async throws {
        let prompts = LockIsolated([String]())
        let maker = ArticleBriefMaker(
            model: .stub { prompt in
                prompts.withValue { $0.append(prompt) }
                var draft = Self.good
                draft.point = "Mara Voss repaired the harbor light's lens for 1,200 people."
                draft.takeaways.append("Mara Voss repaired lenses for 1,200 winters.")
                return draft
            }
        )
        let brief = try await maker.make(request())
        #expect(brief.point == "Mara Voss repaired the harbor light's lens.")
        #expect(brief.takeaways == Self.good.takeaways)
        #expect(prompts.value.count == 2)
        #expect(prompts.value[1].hasSuffix(ArticleBriefMaker.withoutNumbers))
    }

    @Test
    func aPointThatNeverHoldsUpGetsOneMoreTry() async throws {
        let points = LockIsolated(["Mara Voss repaired 1,200 lenses and sailed.", "Voss repaired 1,200 lenses, then sailed."])
        let maker = ArticleBriefMaker(
            model: .stub { _ in
                let point = points.withValue { $0.isEmpty ? Self.good.point : $0.removeFirst() }
                return ArticleBrief(point: point, takeaways: Self.good.takeaways, kind: Self.good.kind)
            }
        )
        #expect(try await maker.make(request()) == Self.good)
    }

    @Test
    func theTimeOfOneStepIsLeftOutOfAHowTo() async throws {
        let article = "Let the dough rise for 2 hours. Shape the crusty bread and bake it for 30 minutes."
        let maker = ArticleBriefMaker(
            model: .stub { _ in
                ArticleBrief(
                    point: "You can make crusty bread at home in 30 minutes.",
                    takeaways: ["Let the dough rise for 2 hours.", "Shape the bread.", "Bake the bread for 30 minutes."],
                    kind: .howTo
                )
            }
        )
        let brief = try await maker.make(request(article))
        #expect(brief.point == "You can make crusty bread at home.")
        #expect(brief.takeaways.count == 3)
    }

    @Test
    func aLongArticleIsMadeFromPointsOfEachPart() async throws {
        let long = (1...40).map { "Paragraph \($0). \(Self.article)" }.joined(separator: "\n\n")
        let partsRead = LockIsolated(0)
        let prompts = LockIsolated([String]())
        let maker = ArticleBriefMaker(
            model: .stub(
                guided: { prompt in
                    prompts.withValue { $0.append(prompt) }
                    return Self.good
                },
                points: { _ in
                    partsRead.withValue { $0 += 1 }
                    return "- Voss repaired the lens over four winters."
                },
                fits: { $0.count < 3000 },
                partBudget: 700
            )
        )
        let stages = LockIsolated([ArticleBriefProgress]())
        let brief = try await maker.make(request(long)) { stage in
            stages.withValue { $0.append(stage) }
        }
        #expect(brief == Self.good)
        #expect(partsRead.value > 1)
        #expect(prompts.value.count == 1)
        #expect(prompts.value[0].contains("- Voss repaired the lens over four winters."))
        #expect(!prompts.value[0].contains("Paragraph 1."))
        #expect(stages.value.first == .readingPart(1, of: partsRead.value))
        #expect(stages.value.last == .writing)
    }

    @Test
    func anArticleThatOverflowsAnywayIsReadInParts() async throws {
        let calls = LockIsolated(0)
        let maker = ArticleBriefMaker(
            model: .stub(
                guided: { _ in
                    calls.withValue { $0 += 1 }
                    if calls.value == 1 { throw BriefModelError.tooLong }
                    return Self.good
                },
                points: { _ in "- Voss repaired the lens." }
            )
        )
        #expect(try await maker.make(request()) == Self.good)
    }

    @Test
    func aPartTheModelRefusesIsSkipped() async throws {
        let long = (1...40).map { "Paragraph \($0). \(Self.article)" }.joined(separator: "\n\n")
        let partsRead = LockIsolated(0)
        let maker = ArticleBriefMaker(
            model: .stub(
                guided: { _ in Self.good },
                points: { _ in
                    partsRead.withValue { $0 += 1 }
                    if partsRead.value == 1 { throw BriefModelError.refused }
                    return "- Voss repaired the lens."
                },
                fits: { $0.count < 3000 },
                partBudget: 700
            )
        )
        #expect(try await maker.make(request(long)) == Self.good)
    }

    @Test
    func rateLimitingIsPassedOnRatherThanCountedAsABadBrief() async {
        let date = Date(timeIntervalSince1970: 5)
        let maker = ArticleBriefMaker(
            model: .stub { _ in throw BriefModelError.rateLimited(until: date) }
        )
        await #expect(throws: BriefModelError.rateLimited(until: date)) { try await maker.make(request()) }
    }

    @Test
    func anArticleWithNoTextHasNoBrief() async {
        let maker = ArticleBriefMaker(model: .stub { _ in Self.good })
        await #expect(throws: BriefModelError.noUsableBrief) { try await maker.make(request("  \n ")) }
    }
}

extension BriefModel {
    static func stub(
        guided: @escaping @Sendable (String) async throws -> ArticleBrief,
        plain: @escaping @Sendable (String) async throws -> String = { _ in throw BriefModelError.refused },
        points: @escaping @Sendable (String) async throws -> String = { _ in throw BriefModelError.refused },
        fits: @escaping @Sendable (String) async throws -> Bool = { _ in true },
        partBudget: Int = 2000
    ) -> Self {
        Self(guided: guided, plain: plain, points: points, fits: fits) { partBudget }
    }
}
