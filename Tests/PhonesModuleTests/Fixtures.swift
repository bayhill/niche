// Tool output shaped like what devicectl, ioreg, adb, Metro, ifconfig, lsof and ps print, with invented names, ids,
// users and addresses: not copied from anyone's machine. The same shapes are in the build-watch plugin's own tests,
// whose expectations are noted beside each. Shared by the parser and matcher tests. Whitespace is significant:
// leading spaces (`psTable`, `ioregNetworkTree`), tabs (`ifconfig`) and the "Å" in "Åsa's" are as the tools print
// them. Do not reformat.

enum Fixtures {
    /// `xcrun devicectl list devices`, the text table: two real devices (one reachable, one not) and a simulator.
    static let devicectlList = #"""
Name                         Hostname   Identifier                                    State         Model                                              Reality
Åsa's iPhone                            00008130-0019A4E23C58802E (UDID)              connected     iPhone 15 (iPhone15,4)                             physical
iPad                                    00008103-000E35D80C61001E (UDID)              unavailable   iPad Pro (12.9-inch) (6th generation) (iPad14,5)   physical
iPhone Duo                              3F1C2A7E-9B40-4D6E-A1C8-0E52D7B9A4F6 (UDID)   connected     iPhone Duo (iPhone19,4)                            simulated

"""#

    /// `ioreg -w0 -t -r -c IONetworkInterface`, iPhone and iPad both plugged in: iPhone en9 and en14, iPad en17; en8 is a USB LAN adapter.
    static let ioregNetworkTree = #"""
+-o Root  <class IORegistryEntry>
          +-o usb-drd0@2280000  <class AppleARMIODevice>
                +-o iPhone@00100000  <class IOUSBHostDevice, id 0x1>
                      +-o en9  <class IOEthernetInterface, id 0x9>
+-o Root  <class IORegistryEntry>
                +-o iPhone@00100000  <class IOUSBHostDevice, id 0x1>
                  +-o NCM Data@4  <class IOUSBHostInterface>
                    +-o AppleUSBNCMData  <class AppleUSBNCMData>
                      +-o en14  <class IOEthernetInterface, id 0x100033b42>
+-o Root  <class IORegistryEntry>
                +-o iPad@01200000  <class IOUSBHostDevice, id 0x2>
                  +-o NCM Data@3  <class IOUSBHostInterface>
                      +-o en17  <class IOEthernetInterface, id 0x100033a4c>
+-o Root  <class IORegistryEntry>
                +-o USB 10/100/1000 LAN@1  <class IOUSBHostDevice>
                      +-o en8  <class IOEthernetInterface, id 0x3>

"""#

    /// `ioreg -p IOUSB -l -w0`, the lines that matter: an iPhone on USB, and a LAN adapter that is no phone.
    static let ioregUSB = #"""
          "USB Product Name" = "iPhone"
  |           "USB Product Name" = "USB 10_100_1000 LAN"

"""#

    /// `adb devices -l`: one on USB with its model, one over Wi-Fi with none, one offline (not listed).
    static let adbDevices = #"""
List of devices attached
RF8T1 device usb:1-1 product:x model:SM_S911B device:y
10.10.100.5:5555 device
X offline

"""#

    /// Metro's `/json/list` on one port: a simulator (two pages, ids `sim-1`, `sim-2`) and a real iPhone (logical device id `abc`).
    static let metroList = #"""
[{"deviceName":"iPhone Duo","id":"sim-1"},{"deviceName":"iPhone Duo","id":"sim-2"},{"deviceName":"iPhone","id":"abc-1","reactNative":{"logicalDeviceId":"abc"}},{"deviceName":"iPhone","id":"abc-2","reactNative":{"logicalDeviceId":"abc"}}]
"""#

    /// `ifconfig`: loopback (ignored), Wi-Fi en0 (10.10.100.98, fe80::4a2:61f0:b3e7:12c5 scope 0xe) and the cable en14 (172.20.34.106).
    static let ifconfig = #"""
lo0: flags=8049<UP,LOOPBACK> mtu 16384
	inet 127.0.0.1 netmask 0xff000000
	inet6 fe80::1%lo0 prefixlen 64 scopeid 0x1
en0: flags=8863<UP> mtu 1500
	inet6 fe80::4a2:61f0:b3e7:12c5%en0 prefixlen 64 secured scopeid 0xe
	inet 10.10.100.98 netmask 0xffffff00 broadcast 10.10.100.255
en14: flags=8863<UP> mtu 1500
	inet6 fe80::8e31:5d07:a4c2:6b19%en14 prefixlen 64 secured scopeid 0x1d
	inet 172.20.34.106 netmask 0xffff0000 broadcast 172.20.255.255

"""#

    /// `ifconfig` on a network with global IPv6: Wi-Fi en0 has a link-local, a global and a temporary address
    /// (2001:db8:4a2:1::1c5, 2001:db8:4a2:1:9d04:2e6a:c17f:b385) and a unique local one (fd12:3456:789a::5).
    static let ifconfigGlobalIPv6 = #"""
lo0: flags=8049<UP,LOOPBACK> mtu 16384
	inet6 ::1 prefixlen 128
	inet 127.0.0.1 netmask 0xff000000
en0: flags=8863<UP> mtu 1500
	inet6 fe80::4a2:61f0:b3e7:12c5%en0 prefixlen 64 secured scopeid 0xe
	inet6 2001:db8:4a2:1::1c5 prefixlen 64 autoconf secured
	inet6 2001:db8:4a2:1:9d04:2e6a:c17f:b385 prefixlen 64 autoconf temporary
	inet6 fd12:3456:789a::5 prefixlen 64 autoconf secured
	inet 10.10.100.98 netmask 0xffffff00 broadcast 10.10.100.255

"""#

    /// Connections on 8081 to the Mac's global address, its unique local one, one it no longer has, and loopback.
    static let lsofEstablishedGlobalIPv6 = #"""
node 9465 alex 51u IPv6 0x6 0t0 TCP [2001:db8:4a2:1::1c5]:8081->[2001:db8:4a2:1::77]:53470 (ESTABLISHED)
node 9465 alex 52u IPv6 0x7 0t0 TCP [fd12:3456:789a::5]:8082->[fd12:3456:789a::9]:53471 (ESTABLISHED)
node 9465 alex 53u IPv6 0x8 0t0 TCP [2001:db8:ffff::1]:8083->[2001:db8:ffff::2]:53472 (ESTABLISHED)
node 9465 alex 54u IPv6 0x9 0t0 TCP [::1]:8084->[::1]:53473 (ESTABLISHED)

"""#

    /// `lsof -nP -iTCP -sTCP:ESTABLISHED`: loopback, and two dead connections on old cable addresses.
    static let lsofEstablishedOldCable = #"""
node 9465 alex 14u IPv6 0x1 0t0 TCP [::1]:8081->[::1]:61534 (ESTABLISHED)
node 9465 alex 20u IPv6 0x3 0t0 TCP 172.20.235.187:8081->172.20.12.201:56135 (ESTABLISHED)
node 9465 alex 45u IPv6 0x4 0t0 TCP 172.20.92.238:8081->172.20.12.201:56340 (ESTABLISHED)

"""#

    /// `lsofEstablishedOldCable` plus one live connection on the current cable address (en14).
    static let lsofEstablishedCable = #"""
node 9465 alex 14u IPv6 0x1 0t0 TCP [::1]:8081->[::1]:61534 (ESTABLISHED)
node 9465 alex 20u IPv6 0x3 0t0 TCP 172.20.235.187:8081->172.20.12.201:56135 (ESTABLISHED)
node 9465 alex 45u IPv6 0x4 0t0 TCP 172.20.92.238:8081->172.20.12.201:56340 (ESTABLISHED)
node 9465 alex 19u IPv6 0x2 0t0 TCP 172.20.34.106:8081->172.20.12.201:56456 (ESTABLISHED)

"""#

    /// One connection in on the Wi-Fi's IPv6 link-local address (the `.local` name), on 8081; `serverLinks` is wifi.
    static let lsofEstablishedByName = #"""
node 9465 alex 50u IPv6 0x5 0t0 TCP [fe80:e::4a2:61f0:b3e7:12c5]:8081->[fe80:e::9d04:2e6a:c17f:b385]:53462 (ESTABLISHED)

"""#

    /// `lsof -nP -iTCP -sTCP:LISTEN`: app servers on 8081 and 8082; 5173 is out of range; 8085 is not node.
    static let lsofListen = #"""
node 9465 alex 15u IPv6 0x1 0t0 TCP *:8081 (LISTEN)
node 7001 alex 15u IPv6 0x2 0t0 TCP *:8082 (LISTEN)
node 7002 alex 15u IPv4 0x3 0t0 TCP 127.0.0.1:5173 (LISTEN)
ControlCe 500 alex 9u IPv4 0x4 0t0 TCP *:8085 (LISTEN)

"""#

    /// `ps -A -o pid=,ppid=,comm=`: two Claude processes (7367, 39236) under VS Code, each with a server (9465, 40618); 50000 has no Claude above it. Decision 2 reads the parent chain with libproc instead; the tree is the same.
    static let psTable = #"""
    1     0 /sbin/launchd
 7001     1 /Applications/Visual Studio Code.app/Contents/MacOS/Code
 7034  7001 /Applications/Visual Studio Code.app/Contents/Frameworks/Code Helper (Plugin).app/Contents/MacOS/Code Helper (Plugin)
 7367  7034 /Users/alex/.vscode/extensions/anthropic.claude-code-2.1.334-darwin-arm64/resources/native-binary/claude
39236  7034 /Users/alex/.vscode/extensions/anthropic.claude-code-2.1.334-darwin-arm64/resources/native-binary/claude
 9444  7367 /bin/zsh
 9445  9444 npm exec react-native start --reset-cache
 9465  9445 node
40589 39236 /bin/zsh
40590 40589 npm exec react-native start --port 8082 --reset-cache
40618 40590 node
50000     1 node

"""#

    /// `psTable` plus a server Start it began from 39236 and left under launchd: npm exec 50010, node 50011.
    static let psTableStartedServer = #"""
    1     0 /sbin/launchd
 7001     1 /Applications/Visual Studio Code.app/Contents/MacOS/Code
 7034  7001 /Applications/Visual Studio Code.app/Contents/Frameworks/Code Helper (Plugin).app/Contents/MacOS/Code Helper (Plugin)
 7367  7034 /Users/alex/.vscode/extensions/anthropic.claude-code-2.1.334-darwin-arm64/resources/native-binary/claude
39236  7034 /Users/alex/.vscode/extensions/anthropic.claude-code-2.1.334-darwin-arm64/resources/native-binary/claude
 9444  7367 /bin/zsh
 9445  9444 npm exec react-native start --reset-cache
 9465  9445 node
40589 39236 /bin/zsh
40590 40589 npm exec react-native start --port 8082 --reset-cache
40618 40590 node
50000     1 node
50010     1 npm exec react-native start --port 8083
50011 50010 node

"""#

    /// `servers/8083.owner`: `"<metroPid> <claudePid>"`.
    static let ownerMarker = #"""
50010 39236

"""#

    /// `xcrun devicectl device info apps --json-output`, trimmed: the project `harbour-app` is `harbourApp`; `@acme/maps` is `com.apple.x`.
    static let devicectlApps = #"""
{"apps":[{"bundleIdentifier" : "com.apple.x", "name" : "Maps"},{"bundleIdentifier" : "harbourApp", "name" : "Harbour"}]}
"""#

    /// `adb shell pm list packages`: the project `harbour-app` is `com.example.harbourapp`.
    static let adbPackageList = #"""
package:com.android.chrome
package:com.example.harbourapp

"""#

    /// `adb shell dumpsys package <pkg>` for a release install (no DEBUGGABLE): a release copy.
    static let dumpsysRelease = #"""
    versionName=3.0.1
    pkgFlags=[ HAS_CODE ALLOW_CLEAR_USER_DATA ]

"""#

    /// `dumpsys package` for a debug build.
    static let dumpsysDebug = #"""
    pkgFlags=[ DEBUGGABLE HAS_CODE ALLOW_CLEAR_USER_DATA ALLOW_BACKUP ]

"""#

    /// `dumpsys package` for a package that is not installed: not a release copy.
    static let dumpsysMissing = #"""
Unable to find package: x
"""#

    /// devicectl launch failure: the phone is locked.
    static let launchErrorLocked = #"""
ERROR: The device is locked.
"""#

    /// devicectl launch failure: the phone cannot be reached.
    static let launchErrorNotFound = #"""
ERROR: Device was not found
"""#

    /// devicectl launch failure with nothing recognisable; `rawError` keeps the line.
    static let launchErrorOther = #"""
ERROR: something odd (com.apple.dt.CoreDeviceError error 1.)
"""#

    /// adb: USB debugging not allowed yet.
    static let adbErrorUnauthorized = #"""
error: device unauthorized.
"""#

    /// adb: the device has gone.
    static let adbErrorNotFound = #"""
error: device 'RF8T1' not found
"""#

    /// A React Native app's package.json (with an ios or android folder: an app folder; without: a library).
    static let appPackageJSON = #"""
{"name":"harbour-app","dependencies":{"react-native":"0.80.0"}}
"""#

    /// A library's package.json: react-native only as a peer; never an app folder.
    static let libraryPackageJSON = #"""
{"peerDependencies":{"react-native":"*"}}
"""#
}

/// The UTF-8 length of each fixture as extracted, so an editor that trims or re-indents one is caught.
let fixtureLengths: [(String, Int)] = [
    ("devicectlList", 641),
    ("ioregNetworkTree", 938),
    ("ioregUSB", 97),
    ("adbDevices", 114),
    ("metroList", 237),
    ("ifconfig", 444),
    ("ifconfigGlobalIPv6", 445),
    ("lsofEstablishedGlobalIPv6", 381),
    ("lsofEstablishedOldCable", 255),
    ("lsofEstablishedCable", 345),
    ("lsofEstablishedByName", 121),
    ("lsofListen", 219),
    ("psTable", 672),
    ("psTableStartedServer", 741),
    ("ownerMarker", 12),
    ("devicectlApps", 120),
    ("adbPackageList", 58),
    ("dumpsysRelease", 70),
    ("dumpsysDebug", 72),
    ("dumpsysMissing", 25),
    ("launchErrorLocked", 28),
    ("launchErrorNotFound", 27),
    ("launchErrorOther", 60),
    ("adbErrorUnauthorized", 27),
    ("adbErrorNotFound", 31),
    ("appPackageJSON", 63),
    ("libraryPackageJSON", 41),
]

let fixtureValues: [String: String] = [
    "devicectlList": Fixtures.devicectlList,
    "ioregNetworkTree": Fixtures.ioregNetworkTree,
    "ioregUSB": Fixtures.ioregUSB,
    "adbDevices": Fixtures.adbDevices,
    "metroList": Fixtures.metroList,
    "ifconfig": Fixtures.ifconfig,
    "ifconfigGlobalIPv6": Fixtures.ifconfigGlobalIPv6,
    "lsofEstablishedGlobalIPv6": Fixtures.lsofEstablishedGlobalIPv6,
    "lsofEstablishedOldCable": Fixtures.lsofEstablishedOldCable,
    "lsofEstablishedCable": Fixtures.lsofEstablishedCable,
    "lsofEstablishedByName": Fixtures.lsofEstablishedByName,
    "lsofListen": Fixtures.lsofListen,
    "psTable": Fixtures.psTable,
    "psTableStartedServer": Fixtures.psTableStartedServer,
    "ownerMarker": Fixtures.ownerMarker,
    "devicectlApps": Fixtures.devicectlApps,
    "adbPackageList": Fixtures.adbPackageList,
    "dumpsysRelease": Fixtures.dumpsysRelease,
    "dumpsysDebug": Fixtures.dumpsysDebug,
    "dumpsysMissing": Fixtures.dumpsysMissing,
    "launchErrorLocked": Fixtures.launchErrorLocked,
    "launchErrorNotFound": Fixtures.launchErrorNotFound,
    "launchErrorOther": Fixtures.launchErrorOther,
    "adbErrorUnauthorized": Fixtures.adbErrorUnauthorized,
    "adbErrorNotFound": Fixtures.adbErrorNotFound,
    "appPackageJSON": Fixtures.appPackageJSON,
    "libraryPackageJSON": Fixtures.libraryPackageJSON,
]
