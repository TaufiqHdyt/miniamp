import Foundation

extension LibraryScanner {
    struct FileStat: Sendable, Hashable {
        var path: String
        var size: Int64
        var modified: Double
        var isEvicted = false
    }

    private static let resourceKeys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]

    /// Every audio file under `directory`, skipping hidden files and package contents.
    static func list(_ directory: String, isEvicted: (String) -> Bool) throws -> [FileStat] {
        let root = URL(fileURLWithPath: directory, isDirectory: true)
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: resourceKeys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { throw ScanError.folderUnavailable(directory) }
        var files: [FileStat] = []
        // Build paths from the root string so they keep its exact spelling (FSEvents compares against it).
        let base = directory.hasSuffix("/") ? directory : directory + "/"
        let rootComponents = root.standardizedFileURL.pathComponents.count
        for case let url as URL in enumerator {
            guard audioExtensions.contains(url.pathExtension.lowercased()),
                  let values = try? url.resourceValues(forKeys: Set(resourceKeys)),
                  values.isRegularFile == true
            else { continue }
            let relative = url.standardizedFileURL.pathComponents.dropFirst(rootComponents).joined(separator: "/")
            let path = LibraryPaths.normalized(base + relative)
            files.append(FileStat(path: path, size: Int64(values.fileSize ?? 0),
                                  modified: values.contentModificationDate?.timeIntervalSince1970 ?? 0,
                                  isEvicted: isEvicted(path)))
        }
        return files
    }

    static func stat(_ path: String, isEvicted: (String) -> Bool) -> FileStat? {
        let path = LibraryPaths.normalized(path)
        let url = URL(fileURLWithPath: path)
        guard audioExtensions.contains(url.pathExtension.lowercased()),
              let values = try? url.resourceValues(forKeys: Set(resourceKeys)),
              values.isRegularFile == true
        else { return nil }
        return FileStat(path: path, size: Int64(values.fileSize ?? 0),
                        modified: values.contentModificationDate?.timeIntervalSince1970 ?? 0,
                        isEvicted: isEvicted(path))
    }

    static func isDirectory(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// True for paths a folder scan skips: anything with a hidden component below the root.
    static func isHiddenOrIgnored(_ path: String, under root: String) -> Bool {
        guard path.count > root.count else { return false }
        return path.dropFirst(root.count).split(separator: "/").contains { $0.hasPrefix(".") }
    }
}
