import Foundation
import RedcarModel
import Synchronization

/// One client for each device, however often it connects: what it was shown before the connection broke is
/// still what its owner looked at when they press Push.
public final class DeviceClients: Sendable {
    private struct Key: Hashable { var id: UUID, name: String }
    private let make: @Sendable (String?) -> any HostClient
    private let known = Mutex<[Key: any HostClient]>([:])

    /// `make` is given the device's name.
    public init(make: @escaping @Sendable (String?) -> any HostClient) { self.make = make }

    public subscript(device: TrustStore.Device) -> any HostClient {
        known.withLock { known in
            let key = Key(id: device.id, name: device.name), client = known[key] ?? make(device.name)
            known[key] = client
            return client
        }
    }
}
