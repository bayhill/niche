import Foundation
import NotchCore
import NotchCoreTesting
import Testing
@testable import PhonesModule

@Suite("Build-watch contract")
struct ContractTests {
    @Test func aFullSessionFile() throws {
        let json = #"""
        { "version": 1, "sessionId": "5d1c-a", "cwd": "/Users/alex/Projects/app", "branch": "HB-1205-tidy-the-settings",
          "projectName": "harbour-app", "isAppFolder": true, "pid": 39236, "updatedAt": 1764763200000,
          "build": { "platform": "iOS", "target": "Åsa's iPhone", "phase": "Compiling", "status": "failed",
                     "startedAt": 1764763100000, "endedAt": 1764763190000, "estimateMs": 152345.5, "progress": 0.4,
                     "error": "error: No profiles for 'harbourApp' were found", "errorKind": "signing",
                     "port": 8082, "isLost": false },
          "apps": { "ios": "harbourApp", "android": "com.example.harbourapp", "androidPort": 8082 } }
        """#
        let file = try BuildWatchJSON.decodeSession(Data(json.utf8))
        #expect(file.version == SessionFile.currentVersion)
        #expect(file.sessionID == "5d1c-a" && file.cwd == "/Users/alex/Projects/app")
        #expect(file.branch == "HB-1205-tidy-the-settings" && file.projectName == "harbour-app")
        #expect(file.isAppFolder && file.pid == 39236)
        #expect(file.updatedDate == Date(timeIntervalSince1970: 1_764_763_200))
        let build = try #require(file.build)
        #expect(build.platform == .iOS && build.status == .failed && build.target == "Åsa's iPhone")
        #expect(build.estimateMs == 152_345.5 && build.progress == 0.4 && build.port == 8082)
        #expect(build.errorKind == .signing && build.isLost == false)
        #expect(build.endedDate == Date(timeIntervalSince1970: 1_764_763_190))
        #expect(file.apps == SessionFile.Apps(ios: "harbourApp", android: "com.example.harbourapp", androidPort: 8082))

        // What Niche writes back reads the same.
        #expect(try BuildWatchJSON.decodeSession(BuildWatchJSON.encode(file)) == file)
    }

    /// What a newer plugin adds: whether the estimate is a guess, a finished build's outcome, a stopped build. An
    /// outcome this Niche does not know reads as installed; an older plugin's file, without them, as before.
    @Test func estimateGuessOutcomeAndStopped() throws {
        func build(_ fields: String) throws -> SessionFile.Build {
            let json = #"{ "version": 1, "sessionId": "s", "cwd": "/tmp/x", "updatedAt": 1, "build": { "platform": "iOS", "status": "done", "startedAt": 1"#
                + fields + " } }"
            return try #require(try BuildWatchJSON.decodeSession(Data(json.utf8)).build)
        }
        let guessed = try build(#", "estimateIsGuess": true, "outcome": "opened""#)
        #expect(guessed.estimateIsGuess && guessed.outcome == .opened)
        #expect(try build(#", "outcome": "beamed""#).outcome == .installed)
        let old = try build("")
        #expect(!old.estimateIsGuess && old.outcome == nil && !old.onSimulator, "an older plugin's build is a phone's")
        #expect(try build(#", "onSimulator": true"#).onSimulator)
        #expect(old.revisedEstimateMs == nil, "an older plugin's build has no revised estimate")
        #expect(try build(#", "estimateMs": 60000, "revisedEstimateMs": 240000"#).revisedEstimateMs == 240_000)
        let stopped = try BuildWatchJSON.decodeSession(Data(#"{ "version": 1, "sessionId": "s", "cwd": "/tmp/x", "updatedAt": 1, "build": { "platform": "iOS", "status": "failed", "startedAt": 1, "errorKind": "stopped" } }"#.utf8)).build
        #expect(stopped?.isStopped == true)
    }

    @Test func aMinimalSessionFile() throws {
        let json = #"{ "version": 1, "sessionId": "s", "cwd": "/tmp/x", "updatedAt": 1 }"#
        let file = try BuildWatchJSON.decodeSession(Data(json.utf8))
        #expect(file == SessionFile(sessionID: "s", cwd: "/tmp/x", updatedAt: 1))
        #expect(file.isAppFolder == false && file.pid == nil && file.build == nil && file.apps == SessionFile.Apps())

        let nulls = #"{ "version": 1, "sessionId": "s", "cwd": "/tmp/x", "branch": null, "pid": null, "updatedAt": 1, "build": null, "apps": {} }"#
        #expect(try BuildWatchJSON.decodeSession(Data(nulls.utf8)) == file)

        let android = #"{ "platform": "Android", "status": "running", "startedAt": 5 }"#
        let build = try JSONDecoder().decode(SessionFile.Build.self, from: Data(android.utf8))
        #expect(build == SessionFile.Build(platform: .android, status: .running, startedAt: 5))
    }

    @Test func unknownFieldsAndErrorKindsAreTolerated() throws {
        let json = #"""
        { "version": 1, "sessionId": "s", "cwd": "/tmp/x", "updatedAt": 2, "isAppFolder": true, "somethingNew": [1, 2],
          "build": { "platform": "Android", "status": "failed", "startedAt": 1, "errorKind": "cosmic-rays",
                     "explained": "dropped from the contract", "logPath": "/tmp/out", "extra": { "a": 1 } },
          "apps": { "ios": null, "future": true } }
        """#
        let file = try BuildWatchJSON.decodeSession(Data(json.utf8))
        #expect(file.isAppFolder)
        #expect(file.build?.errorKind == .unknown)
        #expect(file.build?.platform == .android)
        #expect(file.apps == SessionFile.Apps())
    }

    @Test func aFileMissingWhatIsRequiredIsRejected() {
        #expect(throws: (any Error).self) { try BuildWatchJSON.decodeSession(Data(#"{ "version": 1, "cwd": "/x", "updatedAt": 1 }"#.utf8)) }
        #expect(throws: (any Error).self) { try BuildWatchJSON.decodeSession(Data("not json".utf8)) }
    }

    @Test func everyErrorKindReadsBack() throws {
        for kind in BuildErrorKind.allCases {
            let data = try BuildWatchJSON.encode([kind])
            #expect(try JSONDecoder().decode([BuildErrorKind].self, from: data) == [kind])
        }
        #expect(String(decoding: try BuildWatchJSON.encode([BuildErrorKind.diskFull]), as: UTF8.self) == #"["disk-full"]"#)
    }

    @Test func aRequestRoundTripsWithExplicitNulls() throws {
        let request = BuildWatchRequest(kind: .debugBack, serial: "RFCW80K2TQM", port: 8082, at: 1_764_763_200_123)
        let data = try BuildWatchJSON.encode(request)
        #expect(String(decoding: data, as: UTF8.self) == #"{"at":1764763200123,"kind":"debug-back","platform":null,"port":8082,"serial":"RFCW80K2TQM","version":1}"#)
        #expect(try BuildWatchJSON.decodeRequest(data) == request)

        let bare = BuildWatchRequest(kind: .askFix, at: 7)
        let bareData = try BuildWatchJSON.encode(bare)
        #expect(String(decoding: bareData, as: UTF8.self) == #"{"at":7,"kind":"ask-fix","platform":null,"port":null,"serial":null,"version":1}"#)
        #expect(try BuildWatchJSON.decodeRequest(bareData) == bare)

        // Which build is meant, when a session has two; a request from before `platform` reads as `nil`.
        let android = BuildWatchRequest(kind: .dismissBuild, platform: .android, at: 9)
        let androidData = try BuildWatchJSON.encode(android)
        #expect(String(decoding: androidData, as: UTF8.self) == #"{"at":9,"kind":"dismiss-build","platform":"Android","port":null,"serial":null,"version":1}"#)
        #expect(try BuildWatchJSON.decodeRequest(androidData) == android)
        #expect(try BuildWatchJSON.decodeRequest(Data(#"{"kind":"ask-fix","at":7}"#.utf8)) == bare)
        #expect(BuildWatchRequest.Kind.allCases.map(\.rawValue) == ["ask-fix", "debug-back", "dismiss-build", "ask-start"])
    }

    /// The version is read before the rest, so a file of another version is told apart from a broken one; a file or
    /// request without one is version 1's.
    @Test func theVersionIsReadFirstAndAMissingOneIsOne() throws {
        #expect(BuildWatchJSON.version(of: Data(#"{"version":2,"sessionId":"s","shape":"new"}"#.utf8)) == 2)
        #expect(BuildWatchJSON.version(of: Data(#"{"sessionId":"s","cwd":"/tmp/x","updatedAt":1}"#.utf8)) == 1)
        #expect(BuildWatchJSON.version(of: Data("not json".utf8)) == nil)
        #expect(BuildWatchJSON.version(of: Data(#"{"version":"1"}"#.utf8)) == nil)
        #expect(try BuildWatchJSON.decodeSession(Data(#"{"sessionId":"s","cwd":"/tmp/x","updatedAt":1}"#.utf8)).version == 1)
        #expect(try BuildWatchJSON.decodeRequest(Data(#"{"kind":"ask-fix","at":7}"#.utf8)).version == 1)
        #expect(try BuildWatchJSON.decodeRequest(Data(#"{"version":2,"kind":"ask-fix","at":7}"#.utf8)).version == 2)
    }

    @Test func theHeartbeatRoundTrips() throws {
        let beat = NicheHeartbeat(pid: 812, updatedAt: 1_764_763_200_000)
        let data = try BuildWatchJSON.encode(beat)
        #expect(String(decoding: data, as: UTF8.self) == #"{"pid":812,"updatedAt":1764763200000}"#)
        #expect(try BuildWatchJSON.decodeHeartbeat(data) == beat)
    }

    @Test func pathsLiveUnderApplicationSupport() {
        let directories = AppDirectories.rooted(at: URL(filePath: "/r", directoryHint: .isDirectory))
        let paths = BuildWatchPaths(directories: directories)
        #expect(paths.root.path == "/r/AppSupport/build-watch")
        #expect(paths.session("abc").path == "/r/AppSupport/build-watch/sessions/abc.json")
        #expect(paths.requests(for: "abc").path == "/r/AppSupport/build-watch/requests/abc")
        #expect(paths.request(for: "abc", at: 12, nonce: "x9").path == "/r/AppSupport/build-watch/requests/abc/12-x9.json")
        #expect(paths.heartbeat.path == "/r/AppSupport/build-watch/niche.json")
        #expect(paths.learnedDeviceIDs.path == "/r/AppSupport/phones/device-ids.json")
    }

    @Test func fixturesAreAsExtracted() {
        for (name, length) in fixtureLengths {
            #expect(fixtureValues[name]?.utf8.count == length, "\(name)")
        }
        #expect(Fixtures.ifconfig.contains("\n\tinet 10.10.100.98"))
        #expect(Fixtures.devicectlList.contains("\u{c5}sa's iPhone"))
    }
}
