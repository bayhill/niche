import Foundation

/// Folders compared by what is in them, for the plugin copies Niche keeps up to date from its bundle.
public enum FolderContents {
    /// Whether both folders hold the same files with the same bytes, by path inside each. An empty or missing `a` is
    /// never the same, so a copy is still made from it.
    public static func same(_ a: URL, _ b: URL) -> Bool {
        func files(_ root: URL) -> [String: Data] {
            var out: [String: Data] = [:]
            let rootPath = root.resolvingSymlinksInPath().path
            guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else { return out }
            for case let url as URL in e where (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                let path = url.resolvingSymlinksInPath().path
                out[String(path.dropFirst(rootPath.count))] = try? Data(contentsOf: url)
            }
            return out
        }
        let fa = files(a)
        return !fa.isEmpty && fa == files(b)
    }
}
