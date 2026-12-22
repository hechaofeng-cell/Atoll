/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * Originally from boring.notch project
 * Modified and adapted for Atoll (DynamicIsland)
 * See NOTICE for details.
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program. If not, see <https://www.gnu.org/licenses/>.
 */

import Foundation

// Access model types
@_exported import struct Foundation.URL


final class ShelfPersistenceService {
    static let shared = ShelfPersistenceService()

    private let fileURL: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    // All pending state and disk access are serialized on this queue.
    private let queue = DispatchQueue(label: "Atoll.shelf.persistence", qos: .utility)
    private var pending: [ShelfItem]?
    private var scheduled = false
    private var cleanup: [ShelfItem] = []
    private var needsBackup = false
    private var readFailed = false
    private var retries = 0

    private convenience init() {
        let fm = FileManager.default
        let support = try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let dir = (support ?? fm.temporaryDirectory).appendingPathComponent("DynamicIsland", isDirectory: true).appendingPathComponent("Shelf", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        self.init(fileURL: dir.appendingPathComponent("items.json"))
    }

    init(fileURL: URL) {
        self.fileURL = fileURL
        decoder.dateDecodingStrategy = .iso8601
        encoder.dateEncodingStrategy = .iso8601
    }

    func load() -> [ShelfItem] {
        queue.sync { readItems() }
    }

    private func readItems() -> [ShelfItem] {
        if let pending { return pending }
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        } catch {
            readFailed = true
            NSLog("Shelf unavailable; preserving existing file: %@", error.localizedDescription)
            return []
        }
        
        // Try to decode as array first (normal case)
        if let items = try? decoder.decode([ShelfItem].self, from: data) {
            return items
        }
        
        needsBackup = true
        // If array decoding fails, try to decode individual items
        do {
            // Parse as JSON array to get individual item data
            guard let jsonArray = try JSONSerialization.jsonObject(with: data) as? [Any] else {
                print("⚠️ Shelf persistence file is not a valid JSON array")
                return []
            }
            
            var validItems: [ShelfItem] = []
            var failedCount = 0
            
            for (index, jsonItem) in jsonArray.enumerated() {
                do {
                    let itemData = try JSONSerialization.data(withJSONObject: jsonItem, options: .fragmentsAllowed)
                    let item = try decoder.decode(ShelfItem.self, from: itemData)
                    validItems.append(item)
                } catch {
                    failedCount += 1
                    print("⚠️ Failed to decode shelf item at index \(index): \(error.localizedDescription)")
                }
            }
            
            if failedCount > 0 {
                print("📦 Successfully loaded \(validItems.count) shelf items, discarded \(failedCount) corrupted items")
            }
            
            return validItems
        } catch {
            print("❌ Failed to parse shelf persistence file: \(error.localizedDescription)")
            return []
        }
    }

    func save(_ items: [ShelfItem], removing removed: [ShelfItem] = []) {
        queue.async {
            self.pending = items
            self.cleanup.append(contentsOf: removed.filter(\.isTemporary))
            self.retries = 0
            self.schedule(after: .milliseconds(250))
        }
    }

    // A fixed window also bounds the delay during a continuous stream of changes.
    private func schedule(after delay: DispatchTimeInterval) {
        guard !scheduled else { return }
        scheduled = true
        queue.asyncAfter(deadline: .now() + delay) {
            self.scheduled = false
            self.commit()
        }
    }

    func flush() {
        queue.sync { commit() }
    }

    private func commit() {
        guard let items = pending, !readFailed else { return }
        do {
            let data = try encoder.encode(items)
            if needsBackup {
                try FileManager.default.copyItem(at: fileURL,
                    to: fileURL.appendingPathExtension("recovery-\(UUID().uuidString)"))
                needsBackup = false
            }
            try data.write(to: fileURL, options: .atomic)
            pending = nil
            if !cleanup.isEmpty {
                let candidates = cleanup
                cleanup.removeAll()
                DispatchQueue.main.async {
                    // Recheck the current shelf in case an item was re-added during the write.
                    let live = ShelfStateViewModel.shared.items
                    let ids = Set(live.map(\.id))
                    let keys = Set(live.map(\.identityKey))
                    for item in candidates where !ids.contains(item.id) && !keys.contains(item.identityKey) {
                        item.cleanupStoredData()
                    }
                }
            }
        } catch {
            NSLog("Shelf save failed: %@", error.localizedDescription)
            if retries < 2 {
                retries += 1
                schedule(after: .seconds(retries))
            }
        }
    }
}
