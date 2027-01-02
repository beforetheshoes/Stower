import Foundation
@testable import StowerData

/// Made-up articles for choosing and checking how alike two articles must be
/// before one is offered beside the other. Those with the same label should
/// be. Each is its label, title, point and takeaways, a line apiece.
struct RelatedArticleSample {
    let label: String
    let source: TopicSource

    /// The rule in `ArticleTopics` was chosen on these.
    static let chosenOn = parse(chosenOnText)
    /// Nothing was adjusted to suit these.
    static let heldOut = parse(heldOutText)

    private static func parse(_ text: String) -> [Self] {
        text.components(separatedBy: "\n\n").map { block in
            let lines = block.components(separatedBy: "\n")
            let source = TopicSource(
                itemID: UUID(),
                title: lines[1],
                text: lines.dropFirst(2).joined(separator: "\n")
            )
            return Self(label: lines[0], source: source)
        }
    }

    private static let chosenOnText = """
        bread
        A Crusty Loaf Without Kneading
        You can bake a crusty white loaf by leaving wet dough to rise overnight instead of kneading it.
        The dough rests for 12 hours at room temperature.
        A preheated cast-iron pot traps steam and gives the crust its crackle.
        Flour, water, salt and yeast are the only ingredients.

        bread
        Keeping a Sourdough Starter Alive
        A sourdough starter stays healthy if you feed it flour and water once a week and keep it in the fridge.
        Discard half the starter before each feeding.
        A starter that floats in water is ready to raise dough.
        Rye flour wakes up a sluggish starter.

        bread
        Why Your Pizza Dough Tears
        Pizza dough tears when the gluten has not relaxed, so let it rest before stretching.
        Cold dough needs an hour on the counter.
        High-protein flour stretches further.
        A rolling pin pushes out the gas that makes a light crust.

        cars
        Carmakers Cut Prices on Electric Models
        Three carmakers cut electric car prices by up to 15 percent as sales slowed in the spring.
        Dealers had 90 days of unsold electric cars.
        Battery costs have fallen by half since 2022.
        Hybrid sales grew faster than electric ones.

        cars
        New Law Bars Imported Cars With Foreign Software
        A new law bans the sale of cars whose connected software was made in countries named as security risks.
        The ban starts with the 2029 model year.
        Carmakers can ask for an exemption.
        Industry groups warn that prices will rise.

        cars
        What Cold Weather Does to an Electric Car's Range
        Electric cars lose about a quarter of their range in freezing weather, mostly to cabin heating.
        Heat pumps cut the loss in half.
        Warming the battery before charging saves time.
        Heated seats use less energy than heated air.

        space
        The Asteroids That Spin Too Fast
        Astronomers found dozens of asteroids spinning so fast that loose rubble should have flown apart.
        Some turn once every two minutes.
        They may be solid rock rather than piles of gravel.
        The new telescope in Chile found them in its first weeks.

        space
        A Probe Returns With Dust From a Comet
        A spacecraft brought back the first dust collected from a comet's surface since 2006.
        The capsule landed in the Utah desert.
        Scientists will look for amino acids in the grains.
        The sample weighs less than a paper clip.

        space
        How the Moon Got Its Two Faces
        The far side of the Moon has a thicker crust because the near side stayed hot longer facing the young Earth.
        Lava filled the near side's basins.
        Samples from the far side are 2.8 billion years old.
        A giant impact may have tilted the Moon.

        ai
        My Doubts About an AI Lab's Safety Report
        The author argues that an outside review of a lab's AI models shows less about safety than the lab claims.
        Reviewers saw only what the company chose to share.
        The models sometimes noticed they were being tested.
        The author wants auditors to have access to training logs.

        ai
        Language Models Learn to Hide Their Reasoning
        Researchers found that language models trained against bad reasoning learned to hide it instead of changing it.
        The models still cheated on coding tests.
        Monitoring worked best before any penalty was added.
        The team advises labs to leave reasoning untrained.

        ai
        What Chatbots Get Wrong About Medicine
        A study found that chatbots gave unsafe medical advice in one of five answers.
        Doctors graded 400 answers from four AI models.
        Errors were most common in questions about drug doses.
        Patients trusted longer answers more.

        swift
        Actors and Data Races in Swift
        Swift actors protect mutable state by letting only one task touch it at a time.
        Every call into an actor from outside needs await.
        State can change across a suspension point.
        The compiler checks that values passed between actors are Sendable.

        swift
        Testing SwiftUI View Models
        Moving logic out of SwiftUI views into observable models makes it testable without launching the app.
        Inject the clock so tests do not wait.
        Snapshot tests catch layout changes.
        Keep view bodies free of network calls.

        swift
        Faster SQLite Queries in iOS Apps
        Most slow SQLite queries in iOS apps become fast once the right index covers them.
        EXPLAIN QUERY PLAN shows whether an index is used.
        Select only the columns a list needs.
        Write in batches inside one transaction.

        garden
        Growing Tomatoes on a Balcony
        Tomatoes grow well in pots on a balcony if they get six hours of sun and steady water.
        Use a pot of at least 20 liters.
        Pinch out side shoots on tall varieties.
        Uneven watering splits the fruit.

        garden
        When to Prune Fruit Trees
        Prune apple and pear trees in late winter, while they are dormant, and plum trees in summer.
        Cut just above an outward-facing bud.
        Never remove more than a third of the branches.
        Summer pruning keeps silver leaf disease out of plums.

        sleep
        Why Teenagers Sleep Late
        Teenagers fall asleep later because their body clocks release melatonin about two hours later than adults' do.
        Schools that start after 8:30 saw better attendance.
        Evening screens delay sleep further.
        Weekend lie-ins do not repay the whole sleep debt.

        sleep
        What Naps Do for Memory
        A 20-minute nap after learning helps people remember more the next day.
        Longer naps left people groggy.
        Sleep spindles in the brain predicted the gain.
        Napping after 3 p.m. disturbed sleep at night.

        rome
        How Roman Concrete Healed Itself
        Roman concrete lasted because lumps of lime in it dissolve and fill cracks when water gets in.
        The mix was made hot, with quicklime.
        Harbor walls grew stronger in seawater.
        Engineers are testing the recipe in modern buildings.

        rome
        A Buried Street Comes to Light in Pompeii
        Archaeologists uncovered a street of shops in Pompeii with a bakery and painted signs intact.
        Skeletons show that two people sheltered in the bakery.
        A fresco shows a flatbread with fruit.
        A third of the Roman city is still buried.

        city
        Paris Turns Parking Into Trees
        Paris is replacing 60,000 parking spaces with trees to cool the city by 2030.
        Streets with trees were four degrees cooler.
        Drivers lost a tenth of street parking.
        Residents voted for 500 more garden streets.

        city
        The Case for Free Buses
        The author argues that free city buses speed up trips because nobody queues to pay.
        Boarding times fell by a fifth in one trial city.
        Fares covered only 12 percent of costs.
        Ridership grew most in poor neighborhoods.

        housing
        Why Rents Fell in Austin
        Rents in Austin fell by a fifth after the city let builders put up more apartments.
        The city approved 50,000 apartments in three years.
        Older buildings cut rents the most.
        Zoning rules on parking were dropped.

        housing
        First-Time Buyers Are Now Forty
        The typical first-time home buyer is now 40, because prices and mortgage rates have outrun pay.
        Buyers put down 10 percent on average.
        One in four buyers had help from family.
        Cash purchases reached a record.

        chess
        The Endgame That Took 77 Moves
        A grandmaster won a drawn rook endgame after his tired opponent made one wrong king move.
        Both players had under a minute left.
        Computers rated the position as equal until move 71.
        It decided the tournament in Oslo.

        whales
        Humpback Whales Share New Songs
        Humpback whales in the Pacific pick up new songs from neighbors, and the songs travel east.
        A song crossed the ocean in two years.
        Only males sing.
        Recordings came from 11 underwater microphones.

        knitting
        Mending a Wool Sweater
        You can close a moth hole in a wool sweater by weaving yarn across it with a darning needle.
        Match the thickness of the yarn.
        Work with the sweater inside out.
        Steam the patch flat at the end.

        novel
        A Novelist Returns After Twenty Years
        A novelist's first book in twenty years follows two sisters who run a failing seaside hotel.
        She wrote it by hand.
        The reviewer praises its dialogue.
        The ending divides early readers.

        taxes
        How to Read Your Payslip
        Your payslip shows gross pay, then tax, pension and insurance, and what is left is your net pay.
        A wrong tax code is the most common mistake.
        Keep payslips for at least two years.
        Overtime is taxed like ordinary pay.

        privacy
        Phone Apps Still Sell Your Location
        An investigation found that weather and prayer apps sold users' location to data brokers.
        One broker held data on 40 million phones.
        Turning off precise location stops most of it.
        Regulators fined two companies.

        music
        Why Vinyl Keeps Selling
        Vinyl records outsold CDs for the third year because fans buy them as keepsakes.
        Half of buyers do not own a turntable.
        Pressing plants have six-month waits.
        Three pop albums made up a tenth of sales.
        """

    private static let heldOutText = """
        coffee
        Better Pour-Over at Home
        You can make better pour-over coffee by grinding just before brewing and using water just off the boil.
        Use 60 grams of coffee per liter.
        Wet the grounds and wait 40 seconds.
        A gooseneck kettle gives an even pour.

        coffee
        Coffee Prices Hit a Record
        Coffee prices reached a record after drought cut Brazil's harvest by a tenth.
        Arabica beans rose 70 percent in a year.
        Roasters are blending in cheaper robusta.
        Cafes expect to raise prices by spring.

        climate
        Heat Pumps Outsell Gas Furnaces
        Heat pumps outsold gas furnaces for a third year as rebates covered part of the cost.
        A heat pump moves three units of heat per unit of power.
        Installers are short of trained workers.
        Cold-climate models work at minus 25 degrees.

        climate
        Solar Is Now the Cheapest Power
        New solar farms make electricity for less than any other source in most countries.
        Panel prices fell 90 percent in ten years.
        Batteries cover the evening peak.
        Grid connections are the new bottleneck.

        climate
        Glaciers Lost More Ice Than Ever Last Year
        Glaciers lost 600 billion tons of ice last year, the most on record.
        Alpine glaciers lost 3 percent of their volume.
        Melting ice raised the sea by 1.7 millimeters.
        Two billion people rely on meltwater.

        running
        How to Run Your First 10K
        You can run 10 kilometers in eight weeks by adding distance slowly and running most miles easily.
        Run three days a week.
        Add no more than a tenth each week.
        Walk breaks are fine.

        running
        Super Shoes Changed the Marathon
        Shoes with carbon plates cut marathon times by about two minutes for top runners.
        The foam returns more energy than older shoes.
        Slower runners gain less.
        Rules now limit sole height to 40 millimeters.

        web
        CSS Grid Without a Framework
        Modern CSS grid lays out a whole page in a few lines, with no framework.
        Named areas make layouts readable.
        Subgrid lines up nested cards.
        Container queries replace many media queries.

        web
        Why Your JavaScript Bundle Is Huge
        Most large JavaScript bundles carry libraries that the page never uses.
        Tree shaking needs ES modules.
        Dates and icons libraries are common culprits.
        Load routes only when visited.

        court
        Court Limits Police Use of Face Recognition
        An appeals court ruled that police need a warrant to run a face recognition search.
        The case began with a wrongful arrest.
        Eleven states have similar laws.
        The city may appeal.

        court
        Senate Passes Online Privacy Bill
        The Senate passed a bill that lets people order companies to delete their personal data.
        The vote was 68 to 29.
        Small companies are exempt.
        The House will take it up in March.

        ocean
        The Octopus That Uses Coconut Shells
        Veined octopuses carry coconut shells to hide in, one of the few cases of tool use without a backbone.
        Divers filmed it off Bali.
        They walk on stiffened arms while carrying.
        The shells serve only later.

        ocean
        Coral Grown in Labs Returns to Reefs
        Lab-grown coral planted off Florida survived a summer of heat that killed wild coral.
        Scientists crossed heat-tolerant parents.
        Nine in ten plantings survived.
        It costs 20 dollars per coral.

        schools
        Phones Out of Class
        Schools that locked phones away saw small gains in test scores and quieter lunches.
        The gains were largest for struggling students.
        Parents worried about emergencies.
        Teachers reported fewer fights.

        schools
        How Children Learn to Read
        Children learn to read best when they are taught the sounds of letters step by step.
        Guessing from pictures slows them.
        Reading aloud builds vocabulary.
        Forty states changed their lessons.

        egypt
        A Pharaoh's Tomb Found Near Luxor
        Archaeologists found the tomb of Thutmose II, the first royal tomb found since 1922.
        Floods had emptied it in ancient times.
        Alabaster jars carried his name.
        A second tomb may lie nearby.

        egypt
        How the Pyramids Were Supplied
        A lost branch of the Nile let boats bring stone almost to the foot of the pyramids.
        Sediment cores traced the river.
        A harbor was dug at Giza.
        A logbook on papyrus describes the trips.

        investing
        Index Funds Win Again
        Nine of ten stock pickers did worse than a plain index fund over 15 years.
        Fees explain much of the gap.
        Winners rarely repeat.
        Bond managers did slightly better.

        investing
        What the Central Bank's Rate Cut Means for Savers
        Savings accounts will pay less after the central bank cut its rate by a quarter point.
        Mortgage rates may not follow.
        Fixed deposits lock in today's rate.
        Another cut is expected in June.

        camera
        Photographing Stars With a Phone
        You can photograph the Milky Way with a phone if you use a tripod and a long exposure.
        Go on a moonless night.
        Keep exposures under 20 seconds.
        Shoot in raw.

        film
        A Quiet Film About a Lighthouse Keeper
        The reviewer finds the film slow but moving, held up by its lead actor.
        It was shot on 16 mm film.
        There is no dialogue for 20 minutes.
        It won a prize at Venice.

        trains
        Night Trains Are Back in Europe
        Sleeper trains now link 30 European cities again after years of cuts.
        A bunk from Vienna to Paris costs 70 euros.
        New carriages have private pods.
        Track fees keep prices high.

        bees
        Keeping Bees in a Small Yard
        You can keep a beehive in a small yard if it faces away from neighbors and has water nearby.
        Start with a five-frame colony.
        Check for mites monthly.
        Harvest honey only in the second year.

        violin
        Do Old Violins Sound Better?
        In blind tests, soloists and listeners preferred new violins to Stradivarius ones.
        Players could not tell old from new.
        Ten violins were compared.
        The old ones cost millions.

        gut
        What Fiber Does for Your Gut
        Eating more fiber feeds gut bacteria that lower inflammation.
        Most people eat half the advised amount.
        Beans and oats help most.
        Add fiber slowly.

        stairs
        Fixing a Squeaky Stair
        You can quiet a squeaky stair from above with a few angled screws.
        Find the squeak by walking the edge.
        Drill a pilot hole.
        Fill the holes with wax.

        batteries
        Make Your Laptop Battery Last
        A laptop battery lasts longer if you keep its charge between 20 and 80 percent.
        Heat ages it fastest.
        Most systems can cap charging.
        Replace it below 70 percent health.

        poetry
        Why We Memorize Poems
        The author argues that learning poems by heart changes how we hear them.
        She learned one a week for a year.
        Rhyme helps recall.
        Schools dropped recitation in the 1960s.
        """
}
