import CoreGraphics
@testable import DevServersModule
import Foundation
import Testing

/// Which address a phone opens a server at, and when there is none.
@Suite struct NetworkCodeTests {
    private func entry(_ interface: String, _ address: String, up: Bool = true, loopback: Bool = false) -> InterfaceAddress {
        InterfaceAddress(interface: interface, address: address, isUp: up, isLoopback: loopback)
    }

    @Test func lanAddressesAreWiFiAndEthernetOnly() {
        let all = [
            entry("lo0", "127.0.0.1", loopback: true),
            entry("utun4", "10.8.0.2"),
            entry("bridge100", "192.168.64.1"),
            entry("en7", "10.0.0.12"),
            entry("en0", "192.168.1.24"),
            entry("en1", "169.254.12.3"),
            entry("en2", "172.16.0.9", up: false),
        ]
        // en0 first; tunnels, bridges, self-assigned and down interfaces left out.
        #expect(LANAddresses.pick(all) == ["192.168.1.24", "10.0.0.12"])
        #expect(LANAddresses.pick([entry("lo0", "127.0.0.1", loopback: true)]).isEmpty)
    }

    @Test func interfacesGoByNumberNotAsText() {
        let all = [entry("en10", "10.0.0.10"), entry("en2", "10.0.0.2"), entry("en0", "10.0.0.1"), entry("en2", "10.0.0.3")]
        // Two addresses on one interface keep the order the system listed them in.
        #expect(LANAddresses.pick(all) == ["10.0.0.1", "10.0.0.2", "10.0.0.3", "10.0.0.10"])
    }

    @Test func onlyAServerOtherDevicesCanReachGetsANetworkAddress() {
        let lan = ["192.168.1.24", "10.0.0.12"]
        let local = DevServer(pid: 1, port: 5173, command: "node", hosts: ["127.0.0.1", "[::1]"])
        let everywhere = DevServer(pid: 2, port: 3000, command: "node", hosts: ["*"])
        let ipv6Wildcard = DevServer(pid: 3, port: 4000, command: "node", hosts: ["[::]"])
        let bound = DevServer(pid: 4, port: 8000, command: "python3", hosts: ["127.0.0.1", "10.0.0.12"])
        let tunnel = DevServer(pid: 5, port: 9000, command: "node", hosts: ["10.8.0.2"])

        #expect(local.networkURL(lanAddresses: lan) == nil)
        #expect(everywhere.networkURL(lanAddresses: lan)?.absoluteString == "http://192.168.1.24:3000")
        #expect(ipv6Wildcard.networkURL(lanAddresses: lan)?.absoluteString == "http://192.168.1.24:4000")
        // Bound to one address: that one, never the preferred one.
        #expect(bound.networkURL(lanAddresses: lan)?.absoluteString == "http://10.0.0.12:8000")
        // Bound to an address off the LAN, or no LAN at all: nothing to offer.
        #expect(tunnel.networkURL(lanAddresses: lan) == nil)
        #expect(everywhere.networkURL(lanAddresses: []) == nil)
    }

    @MainActor private final class Interfaces { var addresses = ["192.168.1.24"] }

    @MainActor @Test func theAddressesAreReadWithEachListing() async {
        let interfaces = Interfaces()
        let server = DevServer(pid: 2, port: 3000, command: "node", workingDirectory: "\(home)/Projects/docs", hosts: ["*"])
        let module = DevServersModule(
            scanner: FakeScanner([server]), open: { _ in }, copy: { _ in }, signal: { _ in false },
            lanAddresses: { interfaces.addresses }, sleep: { _ in }, home: home
        )
        #expect(module.networkURL(for: server) == nil)
        await module.refresh()
        #expect(module.networkURL(for: server)?.absoluteString == "http://192.168.1.24:3000")
        interfaces.addresses = []
        await module.refresh()
        #expect(module.networkURL(for: server) == nil)
    }

    /// The code keeps a light margin four modules wide, which a phone's camera needs to find it.
    @Test func theCodeHasAQuietZone() throws {
        let scale = 4
        let image = try #require(QRCode.image(for: "http://192.168.1.24:3000", scale: CGFloat(scale)))
        let width = image.width
        var pixels = [UInt8](repeating: 0, count: width * image.height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: image.height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: image.height))
            return true
        }
        #expect(drawn)
        func isDark(_ x: Int, _ y: Int) -> Bool { pixels[(y * width + x) * 4] < 128 }
        let margin = 4 * scale
        #expect((0..<width).allSatisfy { x in (0..<margin).allSatisfy { !isDark(x, $0) } })
        // The finder pattern's corner starts right after the margin.
        #expect(isDark(margin, margin))
        #expect(!isDark(margin - 1, margin) && !isDark(margin, margin - 1))
    }
}
