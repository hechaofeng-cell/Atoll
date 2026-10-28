import SwiftUI
import AppKit

struct ProcessIOList: View {
    let processes: [ProcessIOStats]?
    let incomingLabel: String
    let outgoingLabel: String
    var body: some View {
        if let processes {
            if processes.isEmpty {
                Text("Collecting process activity…").font(.caption).foregroundStyle(.secondary)
            } else {
                VStack(spacing: 8) {
                    HStack {
                        Text("Process")
                        Spacer()
                        Text(incomingLabel).frame(width: 72, alignment: .trailing)
                        Text(outgoingLabel).frame(width: 72, alignment: .trailing)
                    }.font(.caption2).foregroundStyle(.secondary)
                    ForEach(processes) { process in
                        HStack(spacing: 8) {
                            let app = NSRunningApplication(processIdentifier: process.id)
                            Group {
                                if let icon = app?.icon { Image(nsImage: icon).resizable().scaledToFit() }
                                else { Image(systemName: "app").foregroundStyle(.secondary) }
                            }.frame(width: 18, height: 18)
                            VStack(alignment: .leading) {
                                Text(app?.localizedName ?? process.name).lineLimit(1).truncationMode(.tail).help(process.name)
                                Text("PID \(process.id)").font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            Text(StatsFormatting.throughput(process.incoming / 1_048_576)).frame(width: 72, alignment: .trailing)
                            Text(StatsFormatting.throughput(process.outgoing / 1_048_576)).frame(width: 72, alignment: .trailing)
                        }.font(.caption).monospacedDigit()
                    }
                }
            }
        } else {
            Text("Process measurements are unavailable or still loading. macOS may restrict access to other users’ processes.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
