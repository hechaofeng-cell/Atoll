import Foundation

struct ProcessIOStats: Identifiable, Equatable {
    let id: Int32
    let name: String
    let incoming: Double // bytes per second: read / download
    let outgoing: Double // bytes per second: write / upload
}

struct ProcessIOCounter {
    let pid: Int32
    let name: String
    let started: UInt64
    let incoming: UInt64
    let outgoing: UInt64
}

/// Missing baselines and replaced PIDs never produce artificial activity spikes.
struct ProcessIORateSampler {
    private var previous: [Int32: ProcessIOCounter] = [:]
    private var timestamp: TimeInterval?
    mutating func sample(_ counters: [ProcessIOCounter], at time: TimeInterval) -> [ProcessIOStats] {
        defer {
            previous = Dictionary(counters.map { ($0.pid, $0) }, uniquingKeysWith: { _, last in last })
            timestamp = time
        }
        guard let timestamp, time > timestamp else { return [] }
        let elapsed = time - timestamp
        return counters.compactMap { current in
            guard let prior = previous[current.pid], prior.started == current.started, prior.name == current.name else { return nil }
            let incoming = current.incoming >= prior.incoming ? Double(current.incoming - prior.incoming) / elapsed : 0
            let outgoing = current.outgoing >= prior.outgoing ? Double(current.outgoing - prior.outgoing) / elapsed : 0
            return ProcessIOStats(id: current.pid, name: current.name, incoming: incoming, outgoing: outgoing)
        }.sorted { max($0.incoming, $0.outgoing) > max($1.incoming, $1.outgoing) }
    }
    static func parseNettop(_ text: String) -> [ProcessIOCounter] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(separator: ",", omittingEmptySubsequences: false)
            guard fields.count >= 3, let dot = fields[0].lastIndex(of: "."),
                  let pid = Int32(fields[0][fields[0].index(after: dot)...]), pid > 0,
                  let incoming = UInt64(fields[1]), let outgoing = UInt64(fields[2]) else { return nil }
            return ProcessIOCounter(pid: pid, name: String(fields[0][..<dot]), started: 0, incoming: incoming, outgoing: outgoing)
        }
    }
}
