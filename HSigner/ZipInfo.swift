import Foundation
import SWCompression

struct IPAInfo {
    var name: String
    var bundleID: String
    var version: String
    var build: String
}

/// Minimal ZIP central-directory reader used to pull Info.plist out of an IPA
/// without loading the whole package into memory.
enum ZipReader {
    static func extractEntry(from fileURL: URL, matching predicate: (String) -> Bool) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        defer { try? handle.close() }
        let fileSize = (try? handle.seekToEnd()) ?? 0
        guard fileSize > 22 else { return nil }

        // Find End Of Central Directory record.
        let tailSize = Swift.min(fileSize, UInt64(65557))
        try? handle.seek(toOffset: fileSize - tailSize)
        guard let tail = try? handle.read(upToCount: Int(tailSize)) else { return nil }
        var eocdOffset: Int? = nil
        if tail.count >= 22 {
            for i in stride(from: tail.count - 22, through: 0, by: -1) {
                if tail[i] == 0x50 && tail[i + 1] == 0x4B && tail[i + 2] == 0x05 && tail[i + 3] == 0x06 {
                    eocdOffset = i
                    break
                }
            }
        }
        guard let eocd = eocdOffset else { return nil }
        func u16(_ d: Data, _ o: Int) -> Int { Int(d[o]) | (Int(d[o + 1]) << 8) }
        func u32(_ d: Data, _ o: Int) -> UInt64 {
            UInt64(d[o]) | (UInt64(d[o + 1]) << 8) | (UInt64(d[o + 2]) << 16) | (UInt64(d[o + 3]) << 24)
        }
        let entryCount = u16(tail, eocd + 10)
        let cdSize = u32(tail, eocd + 12)
        let cdOffset = u32(tail, eocd + 16)
        guard cdSize > 0, cdSize < 64 * 1024 * 1024 else { return nil }
        try? handle.seek(toOffset: cdOffset)
        guard let cd = try? handle.read(upToCount: Int(cdSize)) else { return nil }

        var pos = 0
        var best: (name: String, method: Int, compSize: UInt64, localOffset: UInt64)? = nil
        for _ in 0..<entryCount {
            guard pos + 46 <= cd.count,
                  cd[pos] == 0x50, cd[pos + 1] == 0x4B, cd[pos + 2] == 0x01, cd[pos + 3] == 0x02
            else { break }
            let method = u16(cd, pos + 10)
            let compSize = u32(cd, pos + 20)
            let nameLen = u16(cd, pos + 28)
            let extraLen = u16(cd, pos + 30)
            let commentLen = u16(cd, pos + 32)
            let localOffset = u32(cd, pos + 42)
            guard pos + 46 + nameLen <= cd.count else { break }
            let nameData = cd.subdata(in: (pos + 46)..<(pos + 46 + nameLen))
            let name = String(data: nameData, encoding: .utf8) ?? ""
            if predicate(name) {
                if best == nil || name.count < best!.name.count {
                    best = (name, method, compSize, localOffset)
                }
            }
            pos += 46 + nameLen + extraLen + commentLen
        }
        guard let entry = best, entry.compSize < 32 * 1024 * 1024 else { return nil }

        try? handle.seek(toOffset: entry.localOffset)
        guard let local = try? handle.read(upToCount: 30), local.count == 30 else { return nil }
        let lNameLen = u16(local, 26)
        let lExtraLen = u16(local, 28)
        try? handle.seek(toOffset: entry.localOffset + 30 + UInt64(lNameLen + lExtraLen))
        guard let comp = try? handle.read(upToCount: Int(entry.compSize)) else { return nil }
        switch entry.method {
        case 0:
            return comp
        case 8:
            return try? Deflate.decompress(data: comp)
        default:
            return nil
        }
    }

    static func ipaInfo(from fileURL: URL) -> IPAInfo? {
        guard let data = extractEntry(from: fileURL, matching: { name in
            let parts = name.split(separator: "/")
            return parts.count == 3 && parts[0] == "Payload"
                && parts[1].hasSuffix(".app") && parts[2] == "Info.plist"
        }) else { return nil }
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let dict = plist as? [String: Any] else { return nil }
        let name = (dict["CFBundleDisplayName"] as? String)
            ?? (dict["CFBundleName"] as? String)
            ?? fileURL.deletingPathExtension().lastPathComponent
        return IPAInfo(
            name: name,
            bundleID: dict["CFBundleIdentifier"] as? String ?? "",
            version: dict["CFBundleShortVersionString"] as? String ?? "1.0",
            build: dict["CFBundleVersion"] as? String ?? "1"
        )
    }
}

/// Parses a .mobileprovision (CMS-wrapped plist) for display purposes.
struct ProvisionInfo {
    var name: String = ""
    var teamName: String = ""
    var appID: String = ""
    var expiry: Date? = nil

    static func parse(_ data: Data) -> ProvisionInfo {
        var info = ProvisionInfo()
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8)) else { return info }
        let xml = data.subdata(in: start.lowerBound..<end.upperBound)
        guard let plist = try? PropertyListSerialization.propertyList(from: xml, format: nil),
              let dict = plist as? [String: Any] else { return info }
        info.name = dict["Name"] as? String ?? ""
        info.teamName = dict["TeamName"] as? String ?? ""
        info.expiry = dict["ExpirationDate"] as? Date
        if let ent = dict["Entitlements"] as? [String: Any] {
            info.appID = ent["application-identifier"] as? String ?? ""
        }
        return info
    }
}
