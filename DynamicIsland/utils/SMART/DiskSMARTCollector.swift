import Foundation
import IOKit

final class DiskSMARTCollector {
    private var updated = Date.distantPast
    private var cached: [DiskHealthStats] = []
    func collect() -> [DiskHealthStats] {
        guard Date().timeIntervalSince(updated) >= 60 else { return cached }
        updated = Date()
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDevice"), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var readings: [DiskHealthStats] = []
        var service = IOIteratorNext(iterator)
        while service != 0 {
            defer { IOObjectRelease(service); service = IOIteratorNext(iterator) }
            var data = [UInt8](repeating: 0, count: 512)
            var nvme = false, known = false, failing = false
            guard AtollReadDiskSMART(service, &data, data.count, &nvme, &known, &failing) else { continue }
            var entryID: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(service, &entryID) == KERN_SUCCESS else { continue }
            let characteristics = IORegistryEntryCreateCFProperty(service, "Device Characteristics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any]
            let name = (characteristics?["Product Name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? (nvme ? "NVMe SSD" : "ATA Disk")
            if let reading = DiskHealthStats(id: String(entryID), name: name, nvme: nvme, failing: known ? failing : nil, data: data) {
                readings.append(reading)
            }
        }
        cached = readings.sorted { $0.name < $1.name }
        return cached
    }
}
