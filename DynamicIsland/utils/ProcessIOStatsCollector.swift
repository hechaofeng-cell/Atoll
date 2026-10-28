import Foundation
import Darwin

/// Serialized by StatsManager, with separate baselines for network and disk.
final class ProcessIOStatsCollector {
    private var networkSampler = ProcessIORateSampler()
    private var diskSampler = ProcessIORateSampler()
    private let diskSMART = DiskSMARTCollector()
    private var generation: UUID?

    func collect(network: Bool, disk: Bool, generation: UUID) -> (network: [ProcessIOStats]?, disk: [ProcessIOStats]?, health: [DiskHealthStats]) {
        if self.generation != generation {
            networkSampler = ProcessIORateSampler()
            diskSampler = ProcessIORateSampler()
            self.generation = generation
        }
        var networkResult: [ProcessIOStats]?
        var diskResult: [ProcessIOStats]?
        if network, let output = nettop() {
            let counters = ProcessIORateSampler.parseNettop(output)
            networkResult = Array(networkSampler.sample(counters, at: ProcessInfo.processInfo.systemUptime).prefix(8))
        } else { networkSampler = ProcessIORateSampler() }
        if disk {
            let counters = diskCounters()
            diskResult = Array(diskSampler.sample(counters, at: ProcessInfo.processInfo.systemUptime).prefix(8))
        } else { diskSampler = ProcessIORateSampler() }
        return (networkResult, diskResult, disk ? diskSMART.collect() : [])
    }

    private func nettop() -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/nettop")
        process.arguments = ["-P", "-L", "1", "-n", "-J", "bytes_in,bytes_out"]
        process.environment = ProcessInfo.processInfo.environment.merging(["LC_ALL": "C"]) { _, new in new }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        defer { try? pipe.fileHandleForReading.close() }
        do { try process.run() } catch { return nil }
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 4, execute: timeout)
        let hardTimeout = DispatchWorkItem { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5, execute: hardTimeout)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timeout.cancel()
        hardTimeout.cancel()
        guard process.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func diskCounters() -> [ProcessIOCounter] {
        let bytes = proc_listallpids(nil, 0)
        guard bytes > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(bytes) + 128)
        let count = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard count > 0 else { return [] }
        return pids.prefix(min(Int(count), pids.count)).compactMap { pid in
            guard pid > 0 else { return nil }
            var usage = rusage_info_v4()
            let result = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
                }
            }
            guard result == 0 else { return nil }
            var name = [CChar](repeating: 0, count: 1024)
            guard proc_name(pid, &name, UInt32(name.count)) > 0 else { return nil }
            return ProcessIOCounter(pid: pid, name: String(cString: name), started: usage.ri_proc_start_abstime,
                                    incoming: usage.ri_diskio_bytesread, outgoing: usage.ri_diskio_byteswritten)
        }
    }
}
