import Foundation
import SWCompression

/// Extracts .dylib files from a Debian package (.deb tweak).
/// A .deb is an `ar` archive holding data.tar(.gz/.xz/.bz2/.lzma).
enum DebExtractor {
    static func extractDylibs(from debURL: URL, to folder: URL) throws -> [URL] {
        let data = try Data(contentsOf: debURL)
        guard let tarData = try dataTar(fromAr: data) else { return [] }
        let entries = try TarContainer.open(container: tarData)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var out: [URL] = []
        var seen = Set<String>()
        for entry in entries {
            let name = entry.info.name
            guard name.lowercased().hasSuffix(".dylib"), let content = entry.data else { continue }
            let fileName = (name as NSString).lastPathComponent
            if seen.contains(fileName) { continue }
            seen.insert(fileName)
            let dest = folder.appendingPathComponent(fileName)
            try content.write(to: dest)
            out.append(dest)
        }
        return out
    }

    private static func dataTar(fromAr data: Data) throws -> Data? {
        // ar magic
        guard data.count > 8, String(data: data.prefix(8), encoding: .ascii) == "!<arch>\n" else {
            return nil
        }
        var offset = 8
        while offset + 60 <= data.count {
            let header = data.subdata(in: offset..<(offset + 60))
            guard let headerText = String(data: header, encoding: .ascii) else { break }
            let name = String(headerText.prefix(16)).trimmingCharacters(in: .whitespaces)
            let sizeText = String(headerText.dropFirst(48).prefix(10))
                .trimmingCharacters(in: .whitespaces)
            guard let size = Int(sizeText) else { break }
            let bodyStart = offset + 60
            let bodyEnd = min(bodyStart + size, data.count)
            if name.hasPrefix("data.tar") {
                let body = data.subdata(in: bodyStart..<bodyEnd)
                if name.hasSuffix(".gz") {
                    return try GzipArchive.unarchive(archive: body)
                } else if name.hasSuffix(".xz") {
                    return try XZArchive.unarchive(archive: body)
                } else if name.hasSuffix(".bz2") {
                    return try BZip2.decompress(data: body)
                } else if name == "data.tar" || name == "data.tar/" {
                    return body
                } else {
                    // .lzma / .zst etc.: try XZ then gzip as a best effort.
                    if let d = try? XZArchive.unarchive(archive: body) { return d }
                    return try? GzipArchive.unarchive(archive: body)
                }
            }
            offset = bodyStart + size + (size % 2)
        }
        return nil
    }
}
