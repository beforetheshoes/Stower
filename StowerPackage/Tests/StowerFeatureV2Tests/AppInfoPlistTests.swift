import Foundation
import Testing

@Suite
struct AppInfoPlistTests {
    /// Without `audio` iOS suspends the app, and Listen with it, as soon as
    /// the screen locks. It has to be in the file: a list there replaces the
    /// one in the build settings.
    @Test
    func listenKeepsPlayingWhenTheScreenLocks() throws {
        let plist = URL(filePath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "Stower/Info.plist")
        let info = try #require(
            try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil)
                as? [String: Any]
        )
        let modes = try #require(info["UIBackgroundModes"] as? [String])
        #expect(modes.contains("audio"))
        #expect(modes.contains("remote-notification"))
    }
}
