import Foundation

/// The pure logic the module runs on, as values: `PhonesLogic` in the app; tests swap one closure where they want
/// to check the module's effects apart from its parsing. Each closure is the `PhonesLogic` function of its name.
struct PhonesRules: Sendable {
    var appleDevices: @Sendable (_ devicectlTable: String) -> [AppleDevice]
    var androidDevices: @Sendable (_ adbList: String) -> [AndroidDevice]
    var usbKinds: @Sendable (_ ioreg: String) -> Set<PhoneKind>
    var listeners: @Sendable (_ lsof: String) -> [Listener]
    var targets: @Sendable (_ metroJSON: Data) -> [MetroTarget]
    var macAddresses: @Sendable (_ ifconfig: String) -> MacAddresses
    var cableInterfaces: @Sendable (_ ioregTree: String) -> [PhoneKind: [String]]
    var androidPackage: @Sendable (_ pmList: String, _ projectName: String) -> String?
    var appleBundleID: @Sendable (_ appsJSON: Data, _ projectName: String) -> String?
    var isReleaseCopy: @Sendable (_ dumpsys: String) -> Bool
    var connectErrorDevicectl: @Sendable (_ text: String) -> String
    var connectErrorAdb: @Sendable (_ text: String) -> String
    var rawError: @Sendable (_ text: String) -> String?
    /// `PhonesLogic.livePorts(of:…)`: the ports a phone's app is listed on, the connection still alive.
    var livePorts: @Sendable (
        _ phone: Phone, _ targetsByPort: [Int: [MetroTarget]], _ known: [String: String], _ established: String?,
        _ addresses: MacAddresses, _ cableInterfaces: [PhoneKind: Set<String>], _ usb: Set<PhoneKind>
    ) -> [Int]
    /// `PhonesLogic.learnIDs(byPhone:…)`, the shape `device-ids.json` keeps.
    var learnIDs: @Sendable (
        _ known: [String: [String]], _ pending: [ConnectRecord], _ targetsByPort: [Int: [MetroTarget]], _ phones: [Phone]
    ) -> [String: [String]]
    var targetOwners: @Sendable (_ byPhone: [String: [String]]) -> [String: String]
    var phones: @Sendable (_ apple: [AppleDevice], _ android: [AndroidDevice], _ usb: Set<PhoneKind>) -> [Phone]
    /// `PhonesLogic.owner(server:folder:parents:sessions:)`.
    var owner: @Sendable (_ server: Listener, _ folder: String?, _ parents: [Int32: Int32], _ sessions: [SessionFile]) -> String?
    var buildTarget: @Sendable (_ platform: SessionFile.Build.Platform, _ target: String?, _ phones: [Phone]) -> Phone?
    var shortBranch: @Sendable (_ branch: String?) -> String
    var state: @Sendable (_ phone: Phone, _ myPort: Int?, _ connect: ConnectRecord?, _ now: Date) -> PhoneState

    static let standard = PhonesRules(
        appleDevices: { PhonesLogic.appleDevices(devicectlTable: $0) },
        androidDevices: { PhonesLogic.androidDevices(adbList: $0) },
        usbKinds: { PhonesLogic.usbKinds(ioreg: $0) },
        listeners: { PhonesLogic.listeners(lsof: $0) },
        targets: { PhonesLogic.targets(metroJSON: $0) },
        macAddresses: { PhonesLogic.macAddresses(ifconfig: $0) },
        cableInterfaces: { PhonesLogic.cableInterfaces(ioregTree: $0) },
        androidPackage: { PhonesLogic.androidPackage(pmList: $0, projectName: $1) },
        appleBundleID: { PhonesLogic.appleBundleID(appsJSON: $0, projectName: $1) },
        isReleaseCopy: { PhonesLogic.isReleaseCopy(dumpsys: $0) },
        connectErrorDevicectl: { PhonesLogic.connectError(devicectl: $0) },
        connectErrorAdb: { PhonesLogic.connectError(adb: $0) },
        rawError: { PhonesLogic.rawError($0) },
        livePorts: {
            PhonesLogic.livePorts(
                of: $0, targetsByPort: $1, known: $2, established: $3, addresses: $4, cableInterfaces: $5, usb: $6
            )
        },
        learnIDs: { PhonesLogic.learnIDs(byPhone: $0, pending: $1, targetsByPort: $2, phones: $3) },
        targetOwners: { PhonesLogic.targetOwners($0) },
        phones: { PhonesLogic.phones(apple: $0, android: $1, usb: $2) },
        owner: { PhonesLogic.owner(server: $0, folder: $1, parents: $2, sessions: $3) },
        buildTarget: { PhonesLogic.buildTarget(platform: $0, target: $1, phones: $2) },
        shortBranch: { PhonesLogic.shortBranch($0) },
        state: { PhonesLogic.state(of: $0, myPort: $1, connect: $2, now: $3) }
    )
}

extension PhonesRules {
    /// The phone a build went to (`buildTarget`); none for a build to a Simulator or an emulator, whatever is in reach.
    func phone(for build: SessionFile.Build, in phones: [Phone]) -> Phone? {
        build.onSimulator ? nil : buildTarget(build.platform, build.target, phones)
    }
}
