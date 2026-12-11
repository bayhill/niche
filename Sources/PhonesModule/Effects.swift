import Darwin
import Foundation
import NotchCore

// Everything the module does to the system, each behind a seam so tests run none of it: the tools it runs (through
// `CommandRunning`, by absolute path), the login shell's PATH, Metro's HTTP list, the process table (NotchCore's
// `ProcessTableReading`), and the files it writes for the plugin.

// MARK: - Tools

/// Where the tools are. The system ones have fixed paths; adb and git are found on the login shell's PATH,
/// which an app started from the Dock does not have.
struct ToolPaths: Sendable, Equatable {
    static let xcrun = URL(filePath: "/usr/bin/xcrun")
    static let lsof = URL(filePath: "/usr/sbin/lsof")
    static let ioreg = URL(filePath: "/usr/sbin/ioreg")
    static let ifconfig = URL(filePath: "/sbin/ifconfig")
    static let scutil = URL(filePath: "/usr/sbin/scutil")
    static let dscacheutil = URL(filePath: "/usr/bin/dscacheutil")
    static let nettop = URL(filePath: "/usr/bin/nettop")
    static let zsh = URL(filePath: "/bin/zsh")
    static let systemGit = URL(filePath: "/usr/bin/git")
    /// What PATH is when the login shell does not answer.
    static let fallbackPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

    /// The login shell's PATH, where adb and git are looked for.
    var path: String
    var adb: URL?
    var git: URL
    /// The login shell did not answer in time, so `path` is the fallback; worth asking once more.
    var shellTimedOut = false

    /// Reads the login shell's PATH (and ANDROID_HOME) once, then finds the tools on it.
    /// - Parameters:
    ///   - home: the home folder, for `~/Library/Android/sdk`.
    ///   - isExecutable: whether a path is an executable file.
    static func resolve(
        runner: any CommandRunning, home: URL, appEnvironment: [String: String],
        isExecutable: @Sendable (String) -> Bool
    ) async -> ToolPaths {
        // Interactive, so the PATH set in .zshrc counts too; a marker, because .zshrc can print things first.
        let script = #"printf '\n__NICHE__%s\n__NICHE__%s\n' "$PATH" "$ANDROID_HOME""#
        let result = await runner.run(zsh, arguments: ["-lic", script], environment: nil, timeout: .seconds(10))
        let (shellPath, androidHome) = parse(shellOutput: result.succeeded ? result.text : "")
        let path = shellPath ?? appEnvironment["PATH"].flatMap { $0.isEmpty ? nil : "\($0):\(fallbackPath)" } ?? fallbackPath
        let dirs = path.split(separator: ":").map(String.init).filter { !$0.isEmpty }

        func find(_ name: String, extra: [String] = []) -> URL? {
            for dir in dirs + extra {
                let candidate = (dir as NSString).appendingPathComponent(name)
                if isExecutable(candidate) { return URL(filePath: candidate) }
            }
            return nil
        }
        var adbDirs: [String] = []
        for sdk in [androidHome, appEnvironment["ANDROID_HOME"]].compactMap({ $0 }) where !sdk.isEmpty {
            adbDirs.append((sdk as NSString).appendingPathComponent("platform-tools"))
        }
        adbDirs += [
            "/opt/homebrew/share/android-commandlinetools/platform-tools",
            home.appending(path: "Library/Android/sdk/platform-tools").path,
        ]
        return ToolPaths(
            path: path, adb: find("adb", extra: adbDirs), git: find("git") ?? systemGit,
            shellTimedOut: result.timedOut
        )
    }

    /// The PATH and ANDROID_HOME between the markers, or `nil` for each that is missing or empty.
    static func parse(shellOutput: String) -> (path: String?, androidHome: String?) {
        let values = shellOutput.components(separatedBy: "\n").compactMap { line -> String? in
            guard let range = line.range(of: "__NICHE__") else { return nil }
            return String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
        }
        let path = values.first.flatMap { $0.isEmpty ? nil : $0 }
        let android = values.count > 1 ? (values[1].isEmpty ? nil : values[1]) : nil
        return (path, android)
    }

    static func isExecutableFile(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && !isDirectory.boolValue
            && FileManager.default.isExecutableFile(atPath: path)
    }
}

// MARK: - Metro

/// Reads an app server's `/json/list`, and hears its builds. Injected so tests serve their own.
protocol MetroReading: Sendable {
    /// The body, or `nil` when the server does not answer with 200 within its time.
    func list(port: Int) async -> Data?
    /// Each app bundle the server builds from now on, as it finishes building (`PhonesLogic.builtPlatform`). Ends when
    /// the server closes it or has none (`/events`).
    func builds(port: Int) -> AsyncStream<HeardBuild>
}

/// An app bundle a server built: for which platform ("ios", "android"), when it started, where that was heard, and
/// from which file (Metro's `entryFile`).
struct HeardBuild: Sendable, Equatable {
    var platform: String
    var startedAt: Date?
    var entryFile: String? = nil
}

extension MetroReading {
    /// Hears nothing.
    func builds(port: Int) -> AsyncStream<HeardBuild> { AsyncStream { $0.finish() } }
}

/// `URLSession`, 1.5 s for the whole exchange: a server that hangs counts as not answering, and so does one whose
/// list runs past `maxBody`.
struct URLSessionMetro: MetroReading {
    /// The most of `/json/list` read: a few kilobytes per app, so this is far more than any real list.
    static let maxBody = 512 * 1024

    private let session: URLSession

    init(timeout: TimeInterval = 1.5) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        session = URLSession(configuration: configuration)
    }

    func list(port: Int) async -> Data? {
        guard let url = URL(string: "http://localhost:\(port)/json/list") else { return nil }
        do {
            let (bytes, response) = try await session.bytes(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200, response.expectedContentLength <= Self.maxBody else {
                return nil
            }
            return try await Self.collect(bytes, limit: Self.maxBody)
        } catch {
            return nil
        }
    }

    /// Metro's `/events` WebSocket (the React Native CLI's), open until the server closes it or the stream's reader
    /// stops. It also carries the app's logs, and takes commands for the apps: only the build events are read from it
    /// (`PhonesLogic.builtPlatform`), everything else is dropped unread, and nothing is ever sent on it.
    func builds(port: Int) -> AsyncStream<HeardBuild> {
        AsyncStream { continuation in
            guard let url = URL(string: "ws://localhost:\(port)/events") else { continuation.finish(); return }
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 24 * 3600
            configuration.timeoutIntervalForResource = .infinity
            let session = URLSession(configuration: configuration)
            let socket = session.webSocketTask(with: url)
            // The stream carries the app's logs too: one large log message must not end it (the default is 1 MiB).
            socket.maximumMessageSize = 64 << 20
            socket.resume()
            let reader = Task {
                var started: [String: HeardBuild] = [:]
                while !Task.isCancelled, let message = try? await socket.receive() {
                    let data: Data
                    switch message {
                    case .data(let bytes): data = bytes
                    case .string(let text): data = Data(text.utf8)
                    @unknown default: continue
                    }
                    if let built = PhonesLogic.builtPlatform(data, started: &started) { continuation.yield(built) }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                reader.cancel()
                socket.cancel(with: .goingAway, reason: nil)
                session.invalidateAndCancel()
            }
        }
    }

    /// The bytes of `body`, or `nil` as soon as there are more than `limit`: the rest is never read.
    static func collect<Body: AsyncSequence>(_ body: Body, limit: Int) async throws -> Data? where Body.Element == UInt8 {
        var data = Data()
        for try await byte in body {
            guard data.count < limit else { return nil }
            data.append(byte)
        }
        return data
    }
}

// MARK: - A server's project

extension PhonesModule {
    /// The React Native app in `folder` (`PhonesLogic.appProjectName`): its package.json, at most 1 MB, and whether
    /// an `ios` or `android` folder is beside it. Reads two names in the folder and nothing else.
    nonisolated static func readProject(folder: String) -> String? {
        let root = URL(filePath: folder, directoryHint: .isDirectory)
        let file = root.appending(path: "package.json", directoryHint: .notDirectory)
        let fm = FileManager.default
        guard let size = (try? fm.attributesOfItem(atPath: file.path))?[.size] as? NSNumber, size.intValue <= 1_000_000,
              let data = try? Data(contentsOf: file) else { return nil }
        let hasNative = ["ios", "android"].contains { name in
            var isFolder: ObjCBool = false
            return fm.fileExists(atPath: root.appending(path: name).path, isDirectory: &isFolder) && isFolder.boolValue
        }
        return PhonesLogic.appProjectName(packageJSON: data, hasNativeFolder: hasNative)
    }
}

// MARK: - Processes

// The process table (a server's parent chain and folder, whether a session's process is alive) is NotchCore's
// `ProcessTableReading`, read in the app by `SystemProcessTable`.

// MARK: - Files

/// Writing the contract's files: tmp + rename, folders 0700, files 0600.
enum PrivateFiles {
    /// Writes `data` to `url` atomically, readable only by the user. The temporary name does not end in `.json`,
    /// so the plugin, which lists `*.json`, never reads a half-written request.
    static func write(_ data: Data, to url: URL) throws {
        let folder = url.deletingLastPathComponent()
        try makeFolder(folder)
        let tmp = folder.appending(path: ".\(url.lastPathComponent).\(UUID().uuidString.prefix(8)).tmp")
        let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let written = data.withUnsafeBytes { raw -> Int in
            guard let base = raw.baseAddress else { return 0 }
            var offset = 0
            while offset < raw.count {
                let n = Darwin.write(fd, base + offset, raw.count - offset)
                if n < 0 { if errno == EINTR { continue }; return -1 }
                offset += n
            }
            return offset
        }
        fchmod(fd, 0o600)  // `open`'s mode passes through the umask
        close(fd)
        guard written == data.count else {
            unlink(tmp.path)
            throw POSIXError(.EIO)
        }
        guard rename(tmp.path, url.path) == 0 else {
            let code = errno
            unlink(tmp.path)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }

    /// Creates the folder (and any missing parents) 0700, and sets an existing one to 0700.
    static func makeFolder(_ folder: URL) throws {
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        chmod(folder.path, 0o700)
    }
}
