import Foundation

/// Lists the Mac's IPv4 addresses (for example "192.168.0.10 (en0)"),
/// so you know what to type on the phone.
enum LocalNetworkAddresses {
    static func currentIPv4Addresses() -> [String] {
        var addresses: [String] = []
        var interfaceListPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaceListPointer) == 0, let firstInterface = interfaceListPointer else {
            return []
        }
        defer { freeifaddrs(interfaceListPointer) }

        var currentInterface: UnsafeMutablePointer<ifaddrs>? = firstInterface
        while let interface = currentInterface {
            let interfaceFlags = Int32(interface.pointee.ifa_flags)
            let isUp = (interfaceFlags & IFF_UP) != 0
            let isLoopback = (interfaceFlags & IFF_LOOPBACK) != 0

            if isUp, !isLoopback,
               let socketAddress = interface.pointee.ifa_addr,
               socketAddress.pointee.sa_family == UInt8(AF_INET) {
                var hostNameBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let result = getnameinfo(socketAddress, socklen_t(socketAddress.pointee.sa_len),
                                         &hostNameBuffer, socklen_t(hostNameBuffer.count),
                                         nil, 0, NI_NUMERICHOST)
                if result == 0 {
                    let ipAddress = stringFromCharacterBuffer(hostNameBuffer)
                    let interfaceName = String(cString: interface.pointee.ifa_name)
                    addresses.append("\(ipAddress) (\(interfaceName))")
                }
            }
            currentInterface = interface.pointee.ifa_next
        }
        return addresses
    }

    private static func stringFromCharacterBuffer(_ characterBuffer: [CChar]) -> String {
        let bytes = characterBuffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }
}
