import Foundation
import SystemConfiguration
import CoreWLAN

struct NetworkLinkDetails: Equatable {
    var interface: String?
    var router: String?
    var dns: [String] = []
    var ssid: String?
    var rssi: Int?
    var noise: Int?
    var channel: Int?
    var transmitRate: Double?
    var isWiFi = false
}

enum NetworkLinkCollector {
    static func collect() -> NetworkLinkDetails {
        var details = NetworkLinkDetails()
        guard let global = SCDynamicStoreCopyValue(nil, "State:/Network/Global/IPv4" as CFString) as? [String: Any] else { return details }
        details.interface = global["PrimaryInterface"] as? String
        details.router = global["Router"] as? String
        if let dns = SCDynamicStoreCopyValue(nil, "State:/Network/Global/DNS" as CFString) as? [String: Any] {
            details.dns = dns["ServerAddresses"] as? [String] ?? []
        }
        if let name = details.interface,
           let wifi = CWWiFiClient.shared().interfaces()?.first(where: { $0.interfaceName == name }) {
            details.isWiFi = true
            details.ssid = wifi.ssid() // nil if macOS has not granted Location access
            details.rssi = wifi.powerOn() ? wifi.rssiValue() : nil
            details.noise = wifi.powerOn() ? wifi.noiseMeasurement() : nil
            details.channel = wifi.wlanChannel()?.channelNumber
            details.transmitRate = wifi.powerOn() ? wifi.transmitRate() : nil
        }
        return details
    }
}
