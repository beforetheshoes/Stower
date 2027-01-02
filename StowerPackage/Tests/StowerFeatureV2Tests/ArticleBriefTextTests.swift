import Foundation
@testable import StowerData
@testable import StowerFeature
import Testing

/// The plain-code half of a brief: reading what the model wrote, and checking
/// it against the article.
@Suite
struct ArticleBriefTextTests {
    // MARK: - Reading plain text

    @Test
    func readsTheAskedForLayout() {
        let brief = BriefTextParser.brief(from: """
            Kind: news
            Point: The US banned new Chinese cars until at least 2042.
            Takeaways:
            - The law stops imports, manufacture and sales.
            - Carmakers had lobbied for it for two years.
            - Existing cars may stay on the road.
            """)
        #expect(brief?.kind == .news)
        #expect(brief?.point == "The US banned new Chinese cars until at least 2042.")
        #expect(brief?.takeaways.count == 3)
        #expect(brief?.takeaways.first == "The law stops imports, manufacture and sales.")
    }

    @Test
    func copesWithStrayLabelsMarkdownAndBlankLines() {
        let brief = BriefTextParser.brief(from: """
            **Article:** No-Knead Crusty White Bread

            **Kind:** recipe

            **Point:**
            You can bake a crusty loaf from dough that keeps in the fridge for 7 days.

            ### Key takeaways
            1. Mix flour, water, salt and yeast without kneading.
            2) Chill the dough for at least 2 hours.
            • **Bake at 450°F:** it takes 25 to 35 minutes.

            Recipe: Make crusty bread.
            """)
        #expect(brief?.kind == .howTo)
        #expect(brief?.point == "You can bake a crusty loaf from dough that keeps in the fridge for 7 days.")
        #expect(brief?.takeaways == [
            "Mix flour, water, salt and yeast without kneading.",
            "Chill the dough for at least 2 hours.",
            "Bake at 450°F: it takes 25 to 35 minutes.",
        ])
    }

    @Test
    func readsTakeawaysWithoutBulletsAndKeepsFiveAtMost() {
        let brief = BriefTextParser.brief(from: """
            Kind: Explainer
            Main point: Tides follow the Moon because its pull differs across the Earth.
            Takeaways:
            The near side of the Earth is pulled hardest.
            Takeaway 2: The far side is pulled least.
            Spring tides come when the Sun and Moon line up.
            Neap tides come a week later.
            Coastlines change the height of a tide.
            A sixth point that is one too many.
            """)
        #expect(brief?.kind == .explainer)
        #expect(brief?.takeaways.count == 5)
        #expect(brief?.takeaways[1] == "The far side is pulled least.")
    }

    @Test
    func anUnknownKindIsLeftOutRatherThanGuessed() {
        let brief = BriefTextParser.brief(from: """
            Kind: miscellany
            Point: Mara Voss restored a lighthouse lens by hand.
            Takeaways:
            - She spent four winters on it.
            """)
        #expect(brief?.kind == nil)
        #expect(brief?.point == "Mara Voss restored a lighthouse lens by hand.")
    }

    @Test(arguments: [
        "I'm sorry, but I can't assist with that request.",
        "I’m sorry, I cannot help with this.",
        "I apologize, but I am unable to summarize this article.",
        "As an AI language model, I can't discuss this.",
        "Kind: news\nPoint: I'm sorry, but I can't help with that.\nTakeaways:\n- None.",
        "Sorry, I can’t provide a summary of this content.",
        "",
        "Kind: news",
    ])
    func aRefusalIsNeverABrief(text: String) {
        #expect(BriefTextParser.brief(from: text) == nil)
    }

    @Test
    func aRefusalAmongTheTakeawaysIsDropped() {
        let brief = BriefTextParser.brief(from: """
            Kind: news
            Point: The council voted to close the bridge.
            Takeaways:
            - The vote was held on Monday.
            - I'm sorry, but I can't help with the rest.
            """)
        #expect(brief?.takeaways == ["The vote was held on Monday."])
    }

    /// An inch mark ends the sentence early in guided output, and the rest of
    /// it comes back as the next takeaway.
    @Test
    func aSentenceCutInTwoIsDropped() {
        let brief = BriefTextParser.tidied(
            ArticleBrief(
                point: "This recipe makes two loaves of crusty bread.",
                takeaways: [
                    "Let the dough rise for 2 hours.",
                    "Slash the bread, making a cut 1/2",
                    ", and cool it on a rack.",
                    "“Patience” is the only skill it needs.",
                ]
            )
        )
        #expect(brief?.takeaways == ["Let the dough rise for 2 hours.", "“Patience” is the only skill it needs."])
    }

    @Test
    func aTakeawayThatRepeatsThePointIsDropped() {
        let brief = BriefTextParser.tidied(
            ArticleBrief(
                point: "The board voted 5 to 2 to close the North Pier ferry on May 4.",
                takeaways: [
                    "The transit board voted 5 to 2 to close the North Pier ferry on May 4.",
                    "The board will look at the North Pier ferry again in the fall.",
                ]
            )
        )
        #expect(brief?.takeaways == ["The board will look at the North Pier ferry again in the fall."])
    }

    // MARK: - Whose view it is

    private static let essay = "I stopped grading homework. My students learned more, and I'd do it again. I mean it."

    @Test
    func anArticleInTheFirstPersonSaysWhoIsSpeaking() throws {
        let note = try #require(
            ArticleBriefRequest(title: "Homework", author: "Jo Lind", plainText: Self.essay).voiceNote
        )
        #expect(note.contains("Begin the point with \"Jo Lind\""))
        let unsigned = try #require(ArticleBriefRequest(title: "Homework", plainText: Self.essay).voiceNote)
        #expect(unsigned.contains("Begin the point with \"The author\""))
    }

    @Test(arguments: [
        "The council met on Monday. “I am against it, and I told my neighbors so,” Mara Voss said. “I mean it.”",
        "Slice the onions. Pour the liquid over them.",
        "World War I ended in 1918. Henry I and Edward I were kings of England.",
    ])
    func quotedPeopleAndKingsDoNotCount(text: String) {
        #expect(ArticleBriefRequest(title: "Title", author: "Jo Lind", plainText: text).voiceNote == nil)
    }

    @Test
    func aRecipeIsAnnouncedAsOne() {
        let recipe = "I love these. Mix 2 cups of flour, 1 tablespoon of salt, 2 tsp yeast and a cup of water. I do."
        let request = ArticleBriefRequest(title: "Bread", author: "Jo Lind", plainText: recipe)
        #expect(request.prompt("Article").hasSuffix(ArticleBriefRequest.recipeNote))
        let news = ArticleBriefRequest(title: "Cup final", plainText: "The cup went to Harbor Town. The cup is silver.")
        #expect(news.prompt("Article") == "Title: Cup final\n\nArticle")
    }

    @Test
    func pointsFromAChunkAreReadAsAList() {
        #expect(BriefTextParser.points(from: """
            Here are the specific points:

            - Voss paid $4,000 for the lens.
            - The town owns the tower.
            """) == ["Voss paid $4,000 for the lens.", "The town owns the tower."])
        #expect(BriefTextParser.points(from: "I'm sorry, but I can't assist with that.").isEmpty)
    }

    // MARK: - Numbers

    @Test(arguments: [
        ("It costs 1,000 dollars.", "The price is $1000."),
        ("It costs 1000 dollars.", "The price is 1,000 dollars."),
        ("About forty percent agreed.", "40% agreed."),
        ("About 40 per cent agreed.", "Forty percent agreed."),
        ("They raised $1.5 million.", "It raised 1,500,000 dollars."),
        ("They raised $1.5bn.", "It raised $1.5 billion."),
        ("Twenty-five people came.", "25 people came."),
        ("Three hundred and twelve ships sailed.", "312 ships sailed."),
        ("It rose 10.0 points.", "It rose 10 points."),
        ("In the 1990s it grew.", "It grew during the 1990s."),
        ("He finished 21st.", "He finished 21st of the field."),
        ("She scored it 9/10.", "She gave it 9 out of 10."),
        ("Both sides agreed.", "The two sides agreed."),
        ("A dozen eggs.", "It takes 12 eggs."),
        ("Rest it 2–7 days.", "Rest it for 2 to 7 days."),
        ("No figures here.", "One of them left, and no one followed."),
    ])
    func acceptsTheSameNumberWrittenAnotherWay(article: String, sentence: String) {
        #expect(BriefNumbers(article).supports(sentence), "\(sentence) against \(article)")
    }

    @Test(arguments: [
        ("It was rated highly by 10 people in 10 towns.", "It was rated 10/10."),
        ("They found 66 asteroids.", "They found 67 asteroids."),
        ("It rose 4 percent.", "It rose 40 percent."),
        ("It holds 1,500 people.", "It holds 15,000 people."),
        ("They raised $1.5 million.", "They raised $1.5 billion."),
        ("No figures here.", "Seven towns took part."),
        ("No figures here.", "It began in 2019."),
    ])
    func catchesANumberTheArticleDoesNotHave(article: String, sentence: String) {
        #expect(!BriefNumbers(article).supports(sentence), "\(sentence) against \(article)")
    }

    // MARK: - Finding the passage behind a takeaway

    private static let blocks = [
        SpeechBlock(index: 0, kind: .heading, text: "Lens repair at the harbor light"),
        SpeechBlock(
            index: 1,
            kind: .paragraph,
            text: "The harbor light was built in 1871 and went dark after a storm in 1962."
        ),
        SpeechBlock(
            index: 3,
            kind: .paragraph,
            text: "Mara Voss repaired the cracked lens by hand over four winters, using glass from an old mill."
        ),
        SpeechBlock(
            index: 4,
            kind: .paragraph,
            text: "The town council now opens the tower on Sundays and uses the ticket money for paint."
        ),
    ]

    @Test
    func linksATakeawayToThePassageItCameFrom() {
        let links = BriefLinker.blockIndexes(
            for: [
                "Mara Voss spent four winters repairing the lens by hand.",
                "Ticket money from Sunday openings pays for paint.",
            ],
            in: Self.blocks
        )
        #expect(links == [3, 4])
    }

    @Test
    func leavesATakeawayUnlinkedWhenNothingMatchesWell() {
        let links = BriefLinker.blockIndexes(
            for: ["Volunteers elsewhere face similar problems with funding.", ""],
            in: Self.blocks
        )
        #expect(links == [nil, nil])
    }
}
