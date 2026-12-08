import Foundation

/// Where snapshots go: `$TMPDIR` as the shell set it. Foundation's temporary directory ignores `TMPDIR`, so runs from
/// different checkouts at once would otherwise overwrite each other's PNGs.
let snapshotTemp: URL = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(filePath: $0, directoryHint: .isDirectory) }
    ?? FileManager.default.temporaryDirectory
