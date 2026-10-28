import Foundation

@main
struct ProcessIOStatsRegression {
    static func main() {
        let counters = ProcessIORateSampler.parseNettop(",bytes_in,bytes_out,\napp.with.dots.42,100,200,\ninvalid,nan,2,\napp.2,-1,4,\n")
        precondition(counters.count == 1 && counters[0].pid == 42 && counters[0].name == "app.with.dots")
        var sampler = ProcessIORateSampler()
        func sample(_ input: UInt64, _ output: UInt64, started: UInt64 = 10) -> [ProcessIOCounter] {
            [ProcessIOCounter(pid: 42, name: "App", started: started, incoming: input, outgoing: output)]
        }
        precondition(sampler.sample(sample(1000, 2000), at: 1).isEmpty)
        let rates = sampler.sample(sample(3000, 6000), at: 3)
        precondition(rates[0].incoming == 1000 && rates[0].outgoing == 2000)
        let reset = sampler.sample(sample(0, 0), at: 4)
        precondition(reset[0].incoming == 0 && reset[0].outgoing == 0)
        precondition(sampler.sample(sample(90000, 90000, started: 11), at: 5).isEmpty)
        precondition(sampler.sample(sample(90000, 90000, started: 11), at: 5).isEmpty)
        print("Process IO parsing and counter regressions passed")
        var log = [UInt8](repeating: 0, count: 512)
        log[1] = 0x2c; log[2] = 1; log[3] = 98; log[5] = 7
        log[32] = 2; log[48] = 3; log[112] = 5; log[128] = 10
        let health = DiskHealthStats(id: "test", name: "Test Disk", nvme: true, failing: false, data: log)!
        precondition(abs(health.temperature! - 26.85) < 0.001 && health.lifePercentage == 93)
        precondition(health.totalReadBytes == 1_024_000 && health.totalWrittenBytes == 1_536_000)
        precondition(health.powerCycles == 5 && health.powerOnHours == 10)
        log[40] = 1 // 128-bit byte counters must retain their high half.
        let wide = DiskHealthStats(id: "test", name: "Test Disk", nvme: true, failing: false, data: log)!
        precondition(wide.totalReadBytes! > Double(UInt64.max))
        precondition(DiskHealthStats(id: "x", name: "x", nvme: true, failing: nil, data: []) == nil)
        print("SMART log and 128-bit counter regressions passed")
        let collector = ProcessIOStatsCollector()
        let generation = UUID()
        let initial = collector.collect(network: true, disk: true, generation: generation)
        precondition(initial.network?.isEmpty == true && initial.disk?.isEmpty == true)
        let next = collector.collect(network: true, disk: true, generation: generation)
        precondition(next.network != nil && next.disk != nil)
        precondition((next.network ?? []).allSatisfy { $0.incoming.isFinite && $0.incoming >= 0 && $0.outgoing >= 0 })
        precondition((next.disk ?? []).allSatisfy { $0.incoming.isFinite && $0.incoming >= 0 && $0.outgoing >= 0 })
        let restarted = collector.collect(network: true, disk: true, generation: UUID())
        precondition(restarted.network?.isEmpty == true && restarted.disk?.isEmpty == true)
        let interfaces = SystemTransferCounters.network()
        precondition(!interfaces.isEmpty)
        print("Live network/disk process sampling and 64-bit network counters passed")
        print("SMART smoke: \(next.health.count) readable physical drives")
    }
}
