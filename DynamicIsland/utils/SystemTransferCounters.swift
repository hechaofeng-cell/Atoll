import Foundation
import Darwin

struct InterfaceByteCounters {
    let incoming: UInt64
    let outgoing: UInt64
}

enum SystemTransferCounters {
    /// ifaddrs exposes 32-bit counters, which wrap after 4 GiB. Use the 64-bit
    /// route snapshot so sustained downloads do not periodically drop to zero.
    static func network() -> [String: InterfaceByteCounters] {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var size = 0
        guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0, size > 0 else { return [:] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, u_int(mib.count), &buffer, &size, nil, 0) == 0 else { return [:] }
        var counters: [String: InterfaceByteCounters] = [:]
        buffer.withUnsafeBytes { bytes in
            var offset = 0
            while offset + MemoryLayout<if_msghdr>.size <= size {
                let header = bytes.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                let length = Int(header.ifm_msglen)
                guard length > 0, offset + length <= size else { break }
                if Int32(header.ifm_type) == RTM_IFINFO2, length >= MemoryLayout<if_msghdr2>.size {
                    let info = bytes.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    var name = [CChar](repeating: 0, count: Int(IFNAMSIZ))
                    if if_indextoname(UInt32(info.ifm_index), &name) != nil {
                        counters[String(cString: name)] = InterfaceByteCounters(incoming: info.ifm_data.ifi_ibytes, outgoing: info.ifm_data.ifi_obytes)
                    }
                }
                offset += length
            }
        }
        return counters
    }
}
