import Foundation

/// Two phones, two servers and one running build, invented for `--fixtures`, the playground and screenshots. No real device, path or
/// user.
enum PhonesSamples {
    static let home = "/Users/sample"

    static func snapshot(now: Date) -> Snapshot {
        let ms = Double(now.milliseconds)
        let sessions = [
            SessionFile(
                sessionID: "sample-session-1", cwd: "\(home)/Projects/harbour-app", branch: "HB-1204-tidy-the-settings",
                projectName: "harbour-app", isAppFolder: true, pid: 51_200, updatedAt: ms,
                build: SessionFile.Build(
                    platform: .iOS, target: "Test iPhone", phase: "Compiling", status: .running,
                    startedAt: ms - 42_000, estimateMs: 150_000, progress: 0.28, port: 8082
                ),
                apps: SessionFile.Apps(ios: "harbourApp", android: "com.example.harbour")
            ),
            SessionFile(
                sessionID: "sample-session-2", cwd: "\(home)/Projects/harbour-app-main", branch: "develop",
                projectName: "harbour-app", isAppFolder: true, pid: 51_310, updatedAt: ms
            ),
        ]
        let servers = [
            AppServer(port: 8081, pid: 61_001, folder: "\(home)/Projects/harbour-app-main", branch: "develop", ownerSessionID: "sample-session-2"),
            AppServer(port: 8082, pid: 61_002, folder: "\(home)/Projects/harbour-app", branch: "HB-1204-tidy-the-settings", ownerSessionID: "sample-session-1"),
        ]
        let phones = [
            Phone(name: "Test iPhone", kind: .iPhone, id: "00000000-0000000000000001", link: .cable, livePort: 8082),
            Phone(name: "Pixel 8", kind: .android, id: "SAMPLE0001", link: .cable, livePort: 8081),
        ]
        return Snapshot(phones: phones, servers: servers, sessions: sessions, macName: "sample-mac.local", checkedAt: now)
    }
}
