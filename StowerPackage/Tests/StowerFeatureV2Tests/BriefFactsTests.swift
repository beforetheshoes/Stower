@testable import StowerFeature
import Testing

/// A number that is in the article can still be used for the wrong thing.
@Suite
struct BriefFactsTests {
    private static let news = """
        President Ilse Marr has signed a law to bar Vardan ferries from Norland ports until at least 2041, her office said.

        The law also extends the limits on Vardan barges and tugs to 2033.

        On the same day Marr put a duty on zinc brought into Norland. From 1 March zinc will carry a duty of 15%, rising to 30% a year later.

        On Friday morning zinc prices jumped, with the most traded contract on the Port Sele exchange up by almost 9%.

        The harbor board voted 5 to 2 for the change. Running the two oldest routes costs the city $2.1 million a year.
        """

    private func facts(_ text: String = Self.news, author: String? = nil) -> BriefFacts {
        BriefFacts(article: text, author: author)
    }

    @Test(arguments: [
        "President Ilse Marr signed a law barring Vardan ferries from Norland ports until at least 2041.",
        "Limits on Vardan barges and tugs now last until 2033.",
        "The law bars Vardan ferries until 2041 and extends the limits on barges to 2033.",
        "Marr put a 15% duty on zinc, rising to 30% after a year.",
        "Zinc prices jumped almost 9% on the Port Sele exchange.",
        "The harbor board voted 5 to 2 for the change.",
        "The two oldest routes cost the city $2.1 million a year.",
        "The law bars Vardan ferries from Norland ports.",
    ])
    func keepsANumberUsedAsTheArticleUsesIt(sentence: String) {
        #expect(facts().supports(sentence))
    }

    @Test(arguments: [
        "Norland prices jumped almost 9%.",
        "Norland prices jumped almost 9% on the Port Sele exchange.",
        "President Ilse Marr signed a law barring Vardan ferries from Norland ports until at least 2033.",
        "Limits on Vardan barges and tugs last until 2041.",
        "Zinc prices jumped by 30% on the Port Sele exchange.",
        "The harbor board voted to put a duty of 9% on ferries.",
        "The limit on Vardan tugs lasts until 2041.",
        "Ilse Marr signed 12 laws.",
    ])
    func catchesANumberUsedForSomethingElse(sentence: String) {
        #expect(!facts().supports(sentence))
    }

    @Test
    func theAuthorsNameStandsForI() {
        let essay = """
            I have taught math for 22 years, and last fall I stopped grading homework.

            Completion fell from 88 percent to 81 percent.
            """
        #expect(facts(essay, author: "Mira Castell").supports("Mira Castell has taught math for 22 years."))
        #expect(!facts(essay, author: "Mira Castell").supports("Mira Castell has taught math for 81 years."))
    }

    /// Correct sentences that are easily taken for wrong ones.
    private static let review = """
        Inspectors say the crew of Ferry 9 was tired, and that Ferry 9 kept its schedule all winter.

        The newest boat did better still. It was able to:

        Answer every question in the May 2025 Coast Guard drill.

        Turn within its own length in 30 out of 30 tries.

        In the end, I think it is unlikely (2%?) that Ferry 9 actually sinks. A ferry has little chance to
        show what it can do, and I estimate little.

        Set the oven to 220°F while the kelp dries.

        Dry the kelp for 20 to 25 minutes, until crisp. It keeps well in a jar.

        Then chill it for an hour, or for up to 6 days. The longer it is in the refrigerator, the saltier it gets.

        On Monday Marr signed an order to put a duty on tin from Vardan. From 1 March refined tin will carry 12%.
        """

    @Test(arguments: [
        "Ferry 9 turned within its own length in 30 out of 30 tries.",
        "Ferry 9 answered every question in the May 2025 Coast Guard drill.",
        "Jo Lind sees a 2% chance that Ferry 9 sinks.",
        "Jo Lind estimates a 2% chance Ferry 9 will sink.",
        "Drying takes 20 to 25 minutes at 220°F.",
        "The kelp dries for 20 to 25 minutes at 220°F.",
        "Chill the kelp for up to 6 days in the refrigerator to make it saltier.",
        "Marr signed an order to put a 12% duty on refined tin.",
    ])
    func keepsWhatTheArticleSaysInMoreThanOnePlace(sentence: String) {
        #expect(facts(Self.review, author: "Jo Lind").supports(sentence))
    }

    @Test
    func aNumberThatIsNoTemperatureIsNotUsedAsOne() {
        #expect(!facts(Self.review).supports("The kelp dries for 20 to 25 minutes at 30°F."))
    }

    @Test
    func aVeryShortSentenceIsEnough() {
        let soup = """
            Kelp Soup

            Serves 6.

            2 cans barley

            Simmer the kelp and the barley until the broth turns cloudy. Canned barley saves time.
            """
        #expect(facts(soup).supports("This kelp soup serves 6 and uses canned barley to cook quickly."))
        #expect(!facts(soup).supports("This kelp soup uses 6 canned barley."))
    }

    @Test
    func bothEndsOfARangeComeFromOneSentence() {
        let bread = """
            Bake the loaf for 25 to 35 minutes. Stir the dough for 30 to 60 seconds.

            Let the loaf rise before you bake it; this takes about 60 minutes. Shape the loaf 30 minutes before you bake.
            """
        #expect(facts(bread).supports("The loaf bakes for 25 to 35 minutes."))
        #expect(!facts(bread).supports("The loaf takes 30 to 60 minutes to bake."))
        #expect(!facts(bread).supports("The loaf takes 30–60 minutes to bake."))
        // Not a range, but a change that the article may tell in two steps.
        let waves = "At the harbor the waves were 4.2 meters high. At the village the waves were 1.1 meters high."
        #expect(facts(waves).supports("The waves fell from 4.2 to 1.1 meters high at the village."))
    }

    @Test
    func hoursAreNotDays() {
        let dough = "Let the dough rise for 2 hours. Chill it for at least 2 hours, or for up to about 7 days."
        #expect(facts(dough).supports("The dough is chilled for at least 2 hours or up to 7 days."))
        #expect(!facts(dough).supports("The dough is chilled for 2 to 7 days."))
    }

    // MARK: How long a how-to takes

    private static let bread = """
        About 80 minutes before you want to eat, shape the dough, let it rise, then bake for 30 minutes.

        Let the dough rise for 2 hours. Chill it for at least 2 hours.
        """

    @Test(arguments: [
        "You can bake a crusty loaf in 80 minutes.",
        "You can bake a crusty loaf in an hour and 20 minutes.",
        "The loaf bakes for 30 minutes.",
        "The loaf takes two hours.",
    ])
    func theTimeOfAStepIsNotTheTimeOfTheWhole(point: String) {
        #expect(facts(Self.bread).givesPartialTime(point))
    }

    @Test(arguments: [
        ("You can bake a crusty loaf without kneading.", Self.bread),
        ("You can bake 2 loaves from one bowl.", Self.bread),
        ("You can bake a crusty loaf in 5 hours.", Self.bread + "\n\nTotal time\n5 hours"),
        ("You can bake a crusty loaf in 5 hours.", Self.bread + "\n\nFrom start to finish it takes five hours."),
        // How long it keeps is no time to set aside.
        ("You can make pickles that keep for three weeks in the fridge.", "They keep for three weeks in the fridge."),
        ("Re-cane a chair so the seat lasts about 15 years.", "A well-laid seat lasts about 15 years."),
        ("The soup is ready in 40 minutes.", "Chop for 10 minutes. The soup is ready in 40 minutes."),
    ])
    func aStatedTotalIsKept(point: String, article: String) {
        #expect(!facts(article).givesPartialTime(point))
    }

    // MARK: Without the number

    @Test(arguments: [
        ("The recipe makes crusty white bread in 90 minutes before serving.", "The recipe makes crusty white bread."),
        ("Ilse Marr signed a law barring Vardan ferries until at least 2033.", "Ilse Marr signed a law barring Vardan ferries."),
        ("The city will close its two oldest routes, saving $9 million.", nil),
        ("Prices rose by 9%.", nil),
        ("The board voted 5 to 2 to close the old ferry routes.", nil),
        ("You can bake bread in 90 minutes and freeze it for 3 months.", nil),
    ] as [(String, String?)])
    func leavesOutAClosingPhrase(point: String, expected: String?) {
        #expect(BriefFacts.withoutClosingNumber(point) == expected)
    }
}
