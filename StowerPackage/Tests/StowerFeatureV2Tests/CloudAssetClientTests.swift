@testable import StowerData
import Testing

@Suite
struct CloudAssetClientTests {
    /// CloudKit stops a process that asks for a container without the
    /// entitlement. The Mac's share and Safari extensions have none, and
    /// neither does this test, so making the client must not ask for one.
    @Test
    func makingTheClientDoesNotNeedICloud() {
        _ = CloudAssetClient.live(containerIdentifier: StowerDatabase.cloudKitContainerID)
    }
}
