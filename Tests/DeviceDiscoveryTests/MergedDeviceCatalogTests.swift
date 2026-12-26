import CaptureContracts
import Testing
@testable import DeviceDiscovery

private func device(_ id: String) -> DeviceDescriptor {
    DeviceDescriptor(id: DeviceID(rawValue: id), kind: .usb, name: id, edidSupport: .readOnly(reason: ""))
}

private final class Fixed: DeviceCatalog {
    let list: [DeviceDescriptor]
    init(_ ids: [String]) { list = ids.map(device) }
    func devices() -> AsyncStream<[DeviceDescriptor]> {
        AsyncStream { $0.yield(list); $0.finish() }
    }
    func rescan() async {}
}

struct MergedDeviceCatalogTests {
    @Test func keepsCatalogOrderAndDropsRepeatedIDs() {
        #expect(MergedDeviceCatalog.merge([[device("b"), device("a")], [device("a"), device("c")]]).map(\.name) == ["b", "a", "c"])
    }

    @Test func streamsEveryCatalog() async {
        var last: [DeviceDescriptor] = []
        for await list in MergedDeviceCatalog([Fixed(["usb"]), Fixed(["ndi"])]).devices() { last = list }
        #expect(last.map(\.name) == ["usb", "ndi"])
    }
}
