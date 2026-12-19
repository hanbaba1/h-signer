import Foundation
import Security

struct CertProfile: Identifiable, Codable {
    var id: UUID
    var name: String
    var teamName: String
    var appID: String
    var expiry: Date?

    var folder: URL { AppPaths.certs.appendingPathComponent(id.uuidString) }
    var p12URL: URL { folder.appendingPathComponent("cert.p12") }
    var provURL: URL { folder.appendingPathComponent("profile.mobileprovision") }
    var isWildcard: Bool { appID.hasSuffix(".*") || appID.hasSuffix("*") }
}

struct PluginItem: Identifiable {
    var id: String { url.lastPathComponent }
    var url: URL
    var name: String { url.deletingPathExtension().lastPathComponent }
    var kind: String { url.pathExtension.lowercased() }
    var sizeText: String { AppPaths.sizeText(url) }
}

struct IPAItem: Identifiable {
    var id: String { url.path }
    var url: URL
    var info: IPAInfo?
    var sizeText: String { AppPaths.sizeText(url) }
    var displayName: String { info?.name ?? url.deletingPathExtension().lastPathComponent }
}

enum AppPaths {
    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    static var certs: URL { documents.appendingPathComponent("Certs") }
    static var ipas: URL { documents.appendingPathComponent("IPAs") }
    static var plugins: URL { documents.appendingPathComponent("Plugins") }
    static var signed: URL { documents.appendingPathComponent("Signed") }

    static func ensureFolders() {
        for dir in [certs, ipas, plugins, signed] {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    static func sizeText(_ url: URL) -> String {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        let size = Int64(values?.fileSize ?? 0)
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    static func uniqueURL(in folder: URL, fileName: String) -> URL {
        var candidate = folder.appendingPathComponent(fileName)
        let base = candidate.deletingPathExtension().lastPathComponent
        let ext = candidate.pathExtension
        var i = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent(ext.isEmpty ? "\(base)-\(i)" : "\(base)-\(i).\(ext)")
            i += 1
        }
        return candidate
    }
}

/// Certificate passwords live in the Keychain, not in plain files.
enum Keychain {
    static func set(_ value: String, for key: String) {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key,
            kSecAttrService as String: "com.hanzhenghang.hsigner.cert",
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(_ key: String) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key,
            kSecAttrService as String: "com.hanzhenghang.hsigner.cert",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    static func delete(_ key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key,
            kSecAttrService as String: "com.hanzhenghang.hsigner.cert",
        ]
        SecItemDelete(query as CFDictionary)
    }
}

@MainActor
final class AppStore: ObservableObject {
    @Published var certs: [CertProfile] = []
    @Published var plugins: [PluginItem] = []
    @Published var ipas: [IPAItem] = []
    @Published var signedIPAs: [IPAItem] = []
    @Published var selectedCertID: UUID?
    @Published var selectedIPAPath: String?
    @Published var selectedPluginIDs: Set<String> = []
    @Published var selectedTab = 0
    @Published var isSigning = false
    @Published var log = ""
    @Published var message: String?

    init() {
        AppPaths.ensureFolders()
        reload()
    }

    var selectedCert: CertProfile? { certs.first { $0.id == selectedCertID } ?? certs.first }
    var selectedIPA: IPAItem? { ipas.first { $0.url.path == selectedIPAPath } }

    func reload() {
        AppPaths.ensureFolders()
        let fm = FileManager.default
        // Certificates
        var loaded: [CertProfile] = []
        if let folders = try? fm.contentsOfDirectory(at: AppPaths.certs, includingPropertiesForKeys: nil) {
            for folder in folders {
                let meta = folder.appendingPathComponent("meta.json")
                if let data = try? Data(contentsOf: meta),
                   let cert = try? JSONDecoder().decode(CertProfile.self, from: data) {
                    loaded.append(cert)
                }
            }
        }
        certs = loaded.sorted { $0.name < $1.name }
        if selectedCertID == nil { selectedCertID = certs.first?.id }
        // Plugins
        plugins = listFiles(AppPaths.plugins, exts: ["dylib", "deb"]).map { PluginItem(url: $0) }
        // IPAs
        ipas = listFiles(AppPaths.ipas, exts: ["ipa", "tipa"]).map {
            IPAItem(url: $0, info: ZipReader.ipaInfo(from: $0))
        }
        signedIPAs = listFiles(AppPaths.signed, exts: ["ipa"]).map {
            IPAItem(url: $0, info: ZipReader.ipaInfo(from: $0))
        }
    }

    private func listFiles(_ folder: URL, exts: [String]) -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files
            .filter { exts.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    // MARK: Import

    private func copyIn(_ source: URL, to folder: URL) throws -> URL {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let dest = AppPaths.uniqueURL(in: folder, fileName: source.lastPathComponent)
        try FileManager.default.copyItem(at: source, to: dest)
        return dest
    }

    func importIPA(_ url: URL) {
        do {
            let dest = try copyIn(url, to: AppPaths.ipas)
            reload()
            selectedIPAPath = dest.path
            selectedTab = 0
            message = "IPA 已导入"
        } catch {
            message = "导入失败：\(error.localizedDescription)"
        }
    }

    func importPlugin(_ url: URL) {
        do {
            _ = try copyIn(url, to: AppPaths.plugins)
            reload()
            message = "插件已导入"
        } catch {
            message = "导入失败：\(error.localizedDescription)"
        }
    }

    func importCert(p12: URL, prov: URL, password: String, name: String) {
        do {
            let id = UUID()
            let folder = AppPaths.certs.appendingPathComponent(id.uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let p12Scoped = p12.startAccessingSecurityScopedResource()
            defer { if p12Scoped { p12.stopAccessingSecurityScopedResource() } }
            let provScoped = prov.startAccessingSecurityScopedResource()
            defer { if provScoped { prov.stopAccessingSecurityScopedResource() } }
            try FileManager.default.copyItem(at: p12, to: folder.appendingPathComponent("cert.p12"))
            try FileManager.default.copyItem(at: prov, to: folder.appendingPathComponent("profile.mobileprovision"))
            let provData = (try? Data(contentsOf: prov)) ?? Data()
            let info = ProvisionInfo.parse(provData)
            let cert = CertProfile(
                id: id,
                name: name.isEmpty ? (info.name.isEmpty ? "我的证书" : info.name) : name,
                teamName: info.teamName,
                appID: info.appID,
                expiry: info.expiry
            )
            let meta = try JSONEncoder().encode(cert)
            try meta.write(to: folder.appendingPathComponent("meta.json"))
            Keychain.set(password, for: id.uuidString)
            reload()
            selectedCertID = id
            message = "证书已保存"
        } catch {
            message = "证书导入失败：\(error.localizedDescription)"
        }
    }

    /// Save a certificate obtained in-app (Apple ID 申请) as a cert entry.
    func saveCert(p12Data: Data, provData: Data, password: String, name: String) {
        do {
            let id = UUID()
            let folder = AppPaths.certs.appendingPathComponent(id.uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try p12Data.write(to: folder.appendingPathComponent("cert.p12"))
            try provData.write(to: folder.appendingPathComponent("profile.mobileprovision"))
            let info = ProvisionInfo.parse(provData)
            let cert = CertProfile(id: id, name: name, teamName: info.teamName,
                                   appID: info.appID, expiry: info.expiry)
            let meta = try JSONEncoder().encode(cert)
            try meta.write(to: folder.appendingPathComponent("meta.json"))
            Keychain.set(password, for: id.uuidString)
            reload()
            selectedCertID = id
            message = "证书已保存"
        } catch {
            message = "证书保存失败：\(error.localizedDescription)"
        }
    }

    func deleteCert(_ cert: CertProfile) {
        try? FileManager.default.removeItem(at: cert.folder)
        Keychain.delete(cert.id.uuidString)
        if selectedCertID == cert.id { selectedCertID = nil }
        reload()
    }

    func deleteFile(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
        reload()
    }

    /// Files opened from the Files app / share sheet land here.
    func handleIncoming(_ url: URL) {
        switch url.pathExtension.lowercased() {
        case "ipa", "tipa":
            importIPA(url)
        case "dylib", "deb":
            importPlugin(url)
            selectedTab = 2
        default:
            message = "不支持的文件类型：\(url.lastPathComponent)"
        }
    }

    // MARK: Signing

    func sign(customName: String, customBundleID: String,
              removeExtensions: Bool, weakInject: Bool) {
        guard let cert = selectedCert else {
            message = "先去「证书」页导入证书"
            selectedTab = 1
            return
        }
        guard let ipa = selectedIPA else {
            message = "先导入一个 IPA"
            return
        }
        guard !isSigning else { return }
        isSigning = true
        log = "开始签名 \(ipa.displayName)…\n"
        let password = Keychain.get(cert.id.uuidString)
        let chosenPlugins = plugins.filter { selectedPluginIDs.contains($0.id) }
        // Explicit (non-wildcard) profile, e.g. Apple ID free cert: the app's
        // bundle ID must match the profile, so rewrite it automatically.
        var effectiveBundleID = customBundleID
        if effectiveBundleID.isEmpty, !cert.isWildcard, cert.appID.contains(".") {
            effectiveBundleID = String(cert.appID.drop(while: { $0 != "." }).dropFirst())
        }

        Task.detached(priority: .userInitiated) {
            let result = SignerEngine.sign(
                ipa: ipa.url, cert: cert, password: password,
                plugins: chosenPlugins,
                customName: customName, customBundleID: effectiveBundleID,
                removeExtensions: removeExtensions, weakInject: weakInject
            ) { line in
                Task { @MainActor in self.log += line + "\n" }
            }
            await MainActor.run {
                self.isSigning = false
                self.reload()
                switch result {
                case .success(let out):
                    self.log += "\n签名完成：\(out.lastPathComponent)\n去「已签名」页点安装。\n"
                    self.message = "签名完成"
                    self.selectedTab = 3
                case .failure(let error):
                    self.log += "\n签名失败：\(error.localizedDescription)\n"
                    self.message = "签名失败，看日志"
                }
            }
        }
    }
}

enum SignError: LocalizedError {
    case engine(Int32)
    case pluginExtract(String)
    var errorDescription: String? {
        switch self {
        case .engine(let code): return "签名引擎返回 \(code)，多半是证书/描述文件/密码对不上"
        case .pluginExtract(let name): return "插件 \(name) 解包失败，里面没找到 dylib"
        }
    }
}

enum SignerEngine {
    static func sign(ipa: URL, cert: CertProfile, password: String,
                     plugins: [PluginItem],
                     customName: String, customBundleID: String,
                     removeExtensions: Bool, weakInject: Bool,
                     log: @escaping (String) -> Void) -> Result<URL, Error> {
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory
            .appendingPathComponent("hsign-\(UUID().uuidString)")
        try? fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        // Collect dylibs to inject (extract .deb packages first).
        var dylibs: [URL] = []
        for plugin in plugins {
            if plugin.kind == "dylib" {
                dylibs.append(plugin.url)
            } else if plugin.kind == "deb" {
                let dest = workDir.appendingPathComponent("deb-\(plugin.name)")
                do {
                    let extracted = try DebExtractor.extractDylibs(from: plugin.url, to: dest)
                    if extracted.isEmpty { return .failure(SignError.pluginExtract(plugin.name)) }
                    log("插件 \(plugin.name)：解出 \(extracted.count) 个 dylib")
                    dylibs.append(contentsOf: extracted)
                } catch {
                    return .failure(SignError.pluginExtract(plugin.name))
                }
            }
        }

        let baseName = ipa.deletingPathExtension().lastPathComponent
        let outURL = AppPaths.uniqueURL(in: AppPaths.signed, fileName: "\(baseName)-signed.ipa")

        var args = ["zsign", "-f",
                    "-k", cert.p12URL.path,
                    "-m", cert.provURL.path,
                    "-o", outURL.path,
                    "-t", workDir.path]
        if !password.isEmpty { args += ["-p", password] }
        if !customBundleID.isEmpty { args += ["-b", customBundleID] }
        if !customName.isEmpty { args += ["-n", customName] }
        if removeExtensions { args.append("-E") }
        if weakInject && !dylibs.isEmpty { args.append("-w") }
        for dylib in dylibs { args += ["-l", dylib.path] }
        args.append(ipa.path)

        let previousCWD = fm.currentDirectoryPath
        fm.changeCurrentDirectoryPath(workDir.path)
        let rc = HZSignRun(args) { line in log(line) }
        fm.changeCurrentDirectoryPath(previousCWD)

        if rc == 0 && fm.fileExists(atPath: outURL.path) {
            return .success(outURL)
        }
        try? fm.removeItem(at: outURL)
        return .failure(SignError.engine(rc))
    }
}
