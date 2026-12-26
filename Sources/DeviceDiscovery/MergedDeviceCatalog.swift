import CaptureContracts

/// Several catalogs as one list, in the order the catalogs were given.
public final class MergedDeviceCatalog: DeviceCatalog {
    private let catalogs: [any DeviceCatalog]

    public init(_ catalogs: [any DeviceCatalog]) { self.catalogs = catalogs }

    public func devices() -> AsyncStream<[DeviceDescriptor]> {
        let streams = catalogs.map { $0.devices() }
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let latest = Latest(count: streams.count)
            let task = Task {
                if streams.isEmpty { continuation.yield([]) }
                await withTaskGroup(of: Void.self) { group in
                    for (index, stream) in streams.enumerated() {
                        group.addTask {
                            // A slow catalog must not hold back the others, so each update is published at once.
                            for await list in stream { await latest.set(list, at: index, publish: continuation) }
                        }
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func rescan() async {
        await withTaskGroup(of: Void.self) { group in
            for catalog in catalogs { group.addTask { await catalog.rescan() } }
        }
    }

    static func merge(_ lists: [[DeviceDescriptor]]) -> [DeviceDescriptor] {
        var seen: Set<DeviceID> = []
        return lists.joined().filter { seen.insert($0.id).inserted }
    }

    private actor Latest {
        private var lists: [[DeviceDescriptor]]
        init(count: Int) { lists = Array(repeating: [], count: count) }

        /// Publishing inside the actor keeps updates from overtaking each other.
        func set(_ list: [DeviceDescriptor], at index: Int, publish: AsyncStream<[DeviceDescriptor]>.Continuation) {
            lists[index] = list
            publish.yield(MergedDeviceCatalog.merge(lists))
        }
    }
}
