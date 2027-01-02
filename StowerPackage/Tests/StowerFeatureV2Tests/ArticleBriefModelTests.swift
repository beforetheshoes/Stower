import Foundation
@testable import StowerData
@testable import StowerFeature
import Testing

/// Briefs of made-up articles from the real model. Opt-in, like
/// `FoundationModelsIntegrationTests`. Wording differs from one system to
/// the next, so these look for the facts a brief has to carry.
@Suite(.serialized, .enabled(if: kFoundationModelTestsEnabled))
struct ArticleBriefModelTests {
    struct Sample: Sendable, CustomTestStringConvertible {
        let request: ArticleBriefRequest
        /// One of each group has to be in the brief, in any case.
        let facts: [[String]]
        /// The point has to name one of these.
        let point: [String]

        var testDescription: String { request.title }
    }

    static let samples = [
        Sample(
            request: ArticleBriefRequest(
                title: "Harborview to Close Two Ferry Routes in May",
                author: "Dana Whitlock",
                siteName: "Harborview Courier",
                plainText: """
                    Harborview's transit board voted 5 to 2 on Tuesday to close the North Pier and Gull Island \
                    ferry routes on May 4. The two routes carried 310 passengers a day last year, down from 940 in \
                    2018, and cost the city $2.1 million.

                    Riders who spoke at the meeting said the replacement bus adds 35 minutes to the trip. Board \
                    chair Luis Ortega said the city could no longer "run empty boats." A free shuttle will meet \
                    the remaining East Pier ferry until October.

                    Two members, Ana Reyes and Paul Brandt, voted against the plan and asked for a smaller boat \
                    instead. The board will look at ridership again in the fall.
                    """
            ),
            facts: [["ferry", "ferries"], ["may"], ["310", "940", "2.1", "35", "october", "ortega"]],
            point: ["ferry", "ferries"]
        ),
        Sample(
            request: ArticleBriefRequest(
                title: "Stop Grading Homework",
                author: "Miriam Castellano",
                siteName: "The Slate Board",
                plainText: """
                    I have taught ninth-grade math for 22 years, and last fall I stopped grading homework. I should \
                    have done it long ago.

                    Grades tell a student who is still learning that a mistake is a loss. When I marked every \
                    worksheet, a third of my class copied answers before the bell. Since I stopped, copying has \
                    nearly vanished, and students ask about the problems they got wrong.

                    Colleagues tell me that students will not do work that does not count. In my classes, \
                    completion fell from 88 percent to 81 percent. I can live with that. Unit test scores went up \
                    by six points.

                    I still read the homework and write comments. What I do not do is turn practice into a \
                    penalty. Other teachers should try it for one term.
                    """
            ),
            facts: [["homework"], ["grad"], ["88", "81", "six", "6", "copy", "22"]],
            point: ["castellano", "miriam"]
        ),
        Sample(
            request: ArticleBriefRequest(
                title: "Quick Pickled Red Onions",
                author: "Theo Lindqvist",
                siteName: "Small Kitchen",
                plainText: """
                    These onions take ten minutes of work and are ready to eat after one hour in the fridge.

                    Slice two red onions as thinly as you can and pack them into a clean jar. Heat one cup of \
                    vinegar, half a cup of water, two tablespoons of sugar and one tablespoon of salt until the \
                    sugar dissolves. It should steam but not boil.

                    Pour the hot liquid over the onions and press them under the surface. Let the jar cool on the \
                    counter for 30 minutes, then close it and chill it.

                    They keep for three weeks in the fridge. They are not shelf-stable, so do not store them in a \
                    cupboard. Apple cider vinegar gives a softer taste than white vinegar.
                    """
            ),
            facts: [["onion"], ["vinegar"], ["hour", "three weeks", "3 weeks", "30", "ten"]],
            point: ["onion"]
        ),
        Sample(
            request: ArticleBriefRequest(
                title: "The Lake That Sings in Winter",
                author: "Priya Raman",
                siteName: "Field Notes Quarterly",
                plainText: """
                    Every January the people of Tarn Valley hear their lake. It booms, chirps and whistles, some \
                    nights for hours.

                    Acoustician Hanna Osei spent three winters recording it with 14 microphones frozen into the \
                    ice. She found that the sounds come from cracks that open as the ice sheet shrinks on cold \
                    nights. High notes travel through the ice faster than low ones, so a single crack arrives a \
                    mile away as a falling chirp.

                    Her recordings also solved a practical problem. The pitch of the chirp depends on the \
                    thickness of the ice, and Osei's estimates came within two centimeters of drilled holes. The \
                    valley's rescue team now checks her readings before it opens the winter road.

                    Last winter the lake was quiet until February, the latest start anyone there remembers.
                    """
            ),
            facts: [["ice"], ["crack", "sound", "chirp"], ["osei", "14", "three winters", "two centimeters"]],
            point: ["lake", "ice"]
        ),
    ]

    @Test(arguments: samples)
    func aBriefSaysWhatTheArticleSays(_ sample: Sample) async throws {
        try await check(sample, with: ArticleBriefMaker(model: .live))
    }

    /// What is used for the articles the guided form is refused for.
    @Test(arguments: samples)
    func soDoesOneMadeFromPlainText(_ sample: Sample) async throws {
        var model = BriefModel.live
        model.guided = { _ in throw BriefModelError.refused }
        try await check(sample, with: ArticleBriefMaker(model: model))
    }

    private func check(_ sample: Sample, with maker: ArticleBriefMaker) async throws {
        try #require(ArticleAIClient.live.availability() == .available)
        let brief = try await maker.make(sample.request)
        print("\(sample.request.title) [\(brief.kind?.rawValue ?? "-")]\n\(brief.point)")
        for takeaway in brief.takeaways { print("- \(takeaway)") }

        #expect((3...5).contains(brief.takeaways.count))
        #expect(brief.point.split(separator: " ").count <= 40)
        let point = brief.point.lowercased()
        #expect(sample.point.contains { point.contains($0) })
        let whole = ([brief.point] + brief.takeaways).joined(separator: " ").lowercased()
        for group in sample.facts {
            #expect(group.contains { whole.contains($0) }, "None of \(group)")
        }
    }
}
