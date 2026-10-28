import Foundation
import CryptoKit
import Darwin

/// Share completion claims between the installed app and any development copy.
/// A separate lock file keeps atomic ledger replacement safe across processes.
struct CodexNotificationClaims {
    let directory: URL

    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Atoll/CodexNotificationClaims", isDirectory: true)
    }

    func claim(_ eventIDs: Set<String>, now: Date = Date()) throws -> Int {
        guard !eventIDs.isEmpty else { return 0 }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let descriptor = open(directory.appendingPathComponent("claims.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { flock(descriptor, LOCK_UN) }

        let ledger = directory.appendingPathComponent("claims.json")
        var claims: [String: TimeInterval] = [:]
        if FileManager.default.fileExists(atPath: ledger.path) {
            claims = try JSONDecoder().decode([String: TimeInterval].self, from: Data(contentsOf: ledger))
        }
        let cutoff = now.timeIntervalSince1970 - 48 * 60 * 60
        claims = claims.filter { $0.value >= cutoff }
        var accepted = 0
        for event in eventIDs {
            let key = SHA256.hash(data: Data(event.utf8)).map { String(format: "%02x", $0) }.joined()
            guard claims[key] == nil else { continue }
            claims[key] = now.timeIntervalSince1970
            accepted += 1
        }
        if accepted > 0 {
            try JSONEncoder().encode(claims).write(to: ledger, options: .atomic)
        }
        return accepted
    }
}
