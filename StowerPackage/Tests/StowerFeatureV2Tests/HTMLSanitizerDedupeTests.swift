import Foundation
@testable import StowerData
@testable import StowerFeature
import Testing

@Suite
struct HTMLSanitizerDedupeTests {
    private func figure(_ url: String) -> ReaderBlock {
        .figure(media: MediaDescriptor(kind: .image, sourceURL: url))
    }

    @Test
    func mediaIdentityIgnoresResizeParametersAndHostCase() {
        #expect(
            mediaIdentity("https://CDN.example.com/photos/a.jpg?w=750")
                == mediaIdentity("https://cdn.example.com/photos/a.jpg?w=1736&fm=webp")
        )
        #expect(mediaIdentity("https://cdn.example.com/a.jpg") != mediaIdentity("https://cdn.example.com/b.jpg"))
        #expect(mediaIdentity("https://one.example.com/a.jpg") != mediaIdentity("https://two.example.com/a.jpg"))
    }

    /// WordPress serves a site's own files from its image service, with the
    /// site's address first in the path.
    @Test(arguments: ["i0.wp.com", "i1.wp.com", "i2.wp.com", "i3.wp.com", "I0.WP.com"])
    func aPhotoOnTheWordPressImageServiceIsTheSitesOwn(host: String) {
        let served = "https://\(host)/www.example.com/uploads/lead-scaled.jpg"
        #expect(mediaIdentity(served + "?w=780&ssl=1") == mediaIdentity("https://www.example.com/uploads/lead-scaled.jpg"))
        #expect(mediaIdentity(served) != mediaIdentity("https://www.example.com/uploads/other-scaled.jpg"))
        #expect(mediaIdentity(served) != mediaIdentity("https://other.example.com/uploads/lead-scaled.jpg"))
        #expect(mediaIdentity(served) != mediaIdentity("https://\(host)/other.example.com/uploads/lead-scaled.jpg"))
    }

    @Test(arguments: ["i4.wp.com", "s0.wp.com", "i0.wp.com.example.net", "cdn.example.net"])
    func otherHostsKeepTheirOwnPhotos(host: String) {
        #expect(mediaIdentity("https://\(host)/www.example.com/lead.jpg") != mediaIdentity("https://www.example.com/lead.jpg"))
    }

    /// Brightspot gives each size its own path, and keeps the address of the
    /// original file in the query.
    @Test(arguments: ["dims3", "dims4"])
    func aPhotoResizedByBrightspotIsItsOriginal(service: String) {
        func served(_ size: String, _ original: String) -> String {
            "https://assets.example.com/\(service)/default/752d809/2147483647/strip/true/resize/\(size)!/quality/85/?url=\(original)"
        }
        let lead = "https%3A%2F%2Ffiles.example.net%2F2b%2F90%2Flead.jpg"
        #expect(mediaIdentity(served("1200x630", lead) + "&na.image_optimisation=0") == mediaIdentity(served("420x280", lead)))
        #expect(mediaIdentity(served("420x280", lead)) == mediaIdentity("https://files.example.net/2b/90/lead.jpg"))
        let other = "https%3A%2F%2Ffiles.example.net%2F2b%2F91%2Flead.jpg"
        #expect(mediaIdentity(served("420x280", lead)) != mediaIdentity(served("420x280", other)))
        // Without an address to go by, the path is all there is.
        #expect(mediaIdentity(served("1200x630", "lead.jpg")) != mediaIdentity(served("420x280", "lead.jpg")))
    }

    @Test
    func anAddressInTheQueryOfAnotherServiceDoesNotCount() {
        let query = "?url=https%3A%2F%2Ffiles.example.net%2Flead.jpg"
        #expect(mediaIdentity("https://example.com/a.jpg" + query) != mediaIdentity("https://example.com/b.jpg" + query))
    }

    @Test
    func mediaIdentityFallsBackToTheWholeStringWhenThereIsNoHostOrPath() {
        #expect(mediaIdentity("not a url") == "not a url")
        #expect(mediaIdentity("https://example.com") == "https://example.com")
    }

    @Test
    func theSamePhotoAtTwoSizesIsKeptOnce() {
        let blocks = dedupeBlocks([
            figure("https://cdn.example.com/a.jpg?w=1736"),
            .paragraph([.text("Caption")]),
            figure("https://cdn.example.com/a.jpg?w=750"),
            figure("https://cdn.example.com/b.jpg"),
        ])

        #expect(blocks == [
            figure("https://cdn.example.com/a.jpg?w=1736"),
            .paragraph([.text("Caption")]),
            figure("https://cdn.example.com/b.jpg"),
        ])
    }

    @Test
    func repeatedProseIsOnlyCollapsedWhenConsecutive() {
        let yes = ReaderBlock.paragraph([.text("Yes.")])
        let question = ReaderBlock.paragraph([.text("Is it?")])

        // Back-to-back duplicates are a parsing artifact…
        #expect(dedupeBlocks([yes, yes, question]) == [yes, question])
        // …but a refrain that recurs later is the author's.
        #expect(dedupeBlocks([yes, question, yes]) == [yes, question, yes])
    }

    @Test
    func mediaAndEmbedListsKeepTheFirstOfEachIdentity() {
        let media = dedupeMedia([
            MediaDescriptor(kind: .image, sourceURL: "https://cdn.example.com/a.jpg?w=1"),
            MediaDescriptor(kind: .image, sourceURL: "https://cdn.example.com/a.jpg?w=2"),
            MediaDescriptor(kind: .image, sourceURL: "https://cdn.example.com/b.jpg"),
        ])
        #expect(media.map(\.sourceURL) == [
            "https://cdn.example.com/a.jpg?w=1",
            "https://cdn.example.com/b.jpg",
        ])

        let embeds = dedupeEmbeds([
            EmbedDescriptor(provider: "YouTube", embedURL: "https://youtube.com/embed/1"),
            EmbedDescriptor(provider: "YouTube", embedURL: "https://youtube.com/embed/1"),
            EmbedDescriptor(provider: "Vimeo", embedURL: "https://vimeo.com/2"),
        ])
        #expect(embeds.map(\.embedURL) == ["https://youtube.com/embed/1", "https://vimeo.com/2"])
    }
}
