import SwiftUI
import UniformTypeIdentifiers
import WebKit

extension UTType {
    static var ipaFile: UTType { UTType(filenameExtension: "ipa") ?? .data }
    static var p12File: UTType { UTType(filenameExtension: "p12") ?? .data }
    static var provFile: UTType { UTType(filenameExtension: "mobileprovision") ?? .data }
    static var dylibFile: UTType { UTType(filenameExtension: "dylib") ?? .data }
    static var debFile: UTType { UTType(filenameExtension: "deb") ?? .data }
}

struct ContentView: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        TabView(selection: $store.selectedTab) {
            SignView()
                .tabItem { Label("签名", systemImage: "signature") }
                .tag(0)
            CertView()
                .tabItem { Label("证书", systemImage: "lock.shield") }
                .tag(1)
            PluginView()
                .tabItem { Label("插件", systemImage: "puzzlepiece.extension") }
                .tag(2)
            SignedView()
                .tabItem { Label("已签名", systemImage: "checkmark.seal") }
                .tag(3)
            AboutView()
                .tabItem { Label("说明", systemImage: "info.circle") }
                .tag(4)
        }
        .alert("提示", isPresented: Binding(
            get: { store.message != nil },
            set: { if !$0 { store.message = nil } }
        )) {
            Button("好", role: .cancel) { store.message = nil }
        } message: {
            Text(store.message ?? "")
        }
    }
}

// MARK: - 签名页

struct SignView: View {
    @EnvironmentObject var store: AppStore
    @State private var importingIPA = false
    @State private var customName = ""
    @State private var customBundleID = ""
    @State private var removeExtensions = false
    @State private var weakInject = false

    var body: some View {
        NavigationStack {
            Form {
                Section("证书") {
                    if store.certs.isEmpty {
                        Button("还没有证书，去导入") { store.selectedTab = 1 }
                    } else {
                        Picker("用哪个证书", selection: $store.selectedCertID) {
                            ForEach(store.certs) { cert in
                                Text(cert.name).tag(Optional(cert.id))
                            }
                        }
                        if let cert = store.selectedCert {
                            Text(cert.appID.isEmpty ? cert.teamName : cert.appID)
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }

                Section("IPA") {
                    Button {
                        importingIPA = true
                    } label: {
                        Label("导入 IPA 文件", systemImage: "square.and.arrow.down")
                    }
                    ForEach(store.ipas) { ipa in
                        Button {
                            store.selectedIPAPath = ipa.url.path
                            customName = ""
                            customBundleID = ""
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(ipa.displayName).foregroundStyle(.primary)
                                    Text("\(ipa.info?.bundleID ?? "") · \(ipa.sizeText)")
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if store.selectedIPAPath == ipa.url.path {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.blue)
                                }
                            }
                        }
                    }
                    .onDelete { offsets in
                        for i in offsets { store.deleteFile(store.ipas[i].url) }
                    }
                }

                Section("插件注入（可选）") {
                    if store.plugins.isEmpty {
                        Button("去「插件」页导入 dylib / deb") { store.selectedTab = 2 }
                    } else {
                        ForEach(store.plugins) { plugin in
                            Toggle(isOn: Binding(
                                get: { store.selectedPluginIDs.contains(plugin.id) },
                                set: { on in
                                    if on { store.selectedPluginIDs.insert(plugin.id) }
                                    else { store.selectedPluginIDs.remove(plugin.id) }
                                }
                            )) {
                                Text("\(plugin.name).\(plugin.kind)")
                            }
                        }
                        Toggle("弱注入（注入失败也不闪退）", isOn: $weakInject)
                    }
                }

                Section("改名（可选）") {
                    TextField("新名字，留空不改", text: $customName)
                    TextField("新包名 Bundle ID，留空不改", text: $customBundleID)
                        .autocapitalization(.none)
                        .autocorrectionDisabled()
                    Toggle("移除 App 扩展（签不过时打开）", isOn: $removeExtensions)
                    if let cert = store.selectedCert, !cert.isWildcard, !customBundleID.isEmpty {
                        Text("注意：你的描述文件是指定包名的，改包名可能装不上。")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                }

                Section {
                    Button {
                        store.sign(customName: customName,
                                   customBundleID: customBundleID,
                                   removeExtensions: removeExtensions,
                                   weakInject: weakInject)
                    } label: {
                        HStack {
                            Spacer()
                            if store.isSigning {
                                ProgressView()
                                Text("签名中…")
                            } else {
                                Text("开始签名").bold()
                            }
                            Spacer()
                        }
                    }
                    .disabled(store.isSigning)
                }

                if !store.log.isEmpty {
                    Section("日志") {
                        Text(store.log)
                            .font(.system(.footnote, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
            }
            .navigationTitle("H签名")
            .fileImporter(isPresented: $importingIPA,
                          allowedContentTypes: [.ipaFile, .data]) { result in
                if case .success(let url) = result { store.importIPA(url) }
            }
        }
    }
}

// MARK: - 证书页

struct CertView: View {
    @EnvironmentObject var store: AppStore
    @State private var importingP12 = false
    @State private var importingProv = false
    @State private var p12URL: URL?
    @State private var provURL: URL?
    @State private var password = ""
    @State private var certName = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("导入 P12 证书") {
                    Button {
                        importingP12 = true
                    } label: {
                        Label(p12URL?.lastPathComponent ?? "选择 .p12 文件",
                              systemImage: "lock.doc")
                    }
                    Button {
                        importingProv = true
                    } label: {
                        Label(provURL?.lastPathComponent ?? "选择 .mobileprovision 描述文件",
                              systemImage: "doc.badge.gearshape")
                    }
                    SecureField("证书密码", text: $password)
                    TextField("证书备注名（可留空）", text: $certName)
                    Button("保存证书") {
                        guard let p12URL, let provURL else {
                            store.message = "p12 和描述文件都要选"
                            return
                        }
                        store.importCert(p12: p12URL, prov: provURL,
                                         password: password, name: certName)
                        self.p12URL = nil
                        self.provURL = nil
                        password = ""
                        certName = ""
                    }
                    .disabled(p12URL == nil || provURL == nil)
                }

                AppleIDCertSection()

                Section("已保存的证书") {
                    if store.certs.isEmpty {
                        Text("还没有证书").foregroundStyle(.secondary)
                    }
                    ForEach(store.certs) { cert in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(cert.name).bold()
                            if !cert.teamName.isEmpty {
                                Text(cert.teamName).font(.footnote).foregroundStyle(.secondary)
                            }
                            if !cert.appID.isEmpty {
                                Text(cert.appID).font(.footnote).foregroundStyle(.secondary)
                            }
                            if let expiry = cert.expiry {
                                Text("到期：\(expiry.formatted(date: .abbreviated, time: .omitted))")
                                    .font(.footnote)
                                    .foregroundStyle(expiry < Date() ? .red : .secondary)
                            }
                        }
                    }
                    .onDelete { offsets in
                        for i in offsets { store.deleteCert(store.certs[i]) }
                    }
                }
            }
            .navigationTitle("证书")
            .fileImporter(isPresented: $importingP12,
                          allowedContentTypes: [.p12File, .data]) { result in
                if case .success(let url) = result { p12URL = url }
            }
            .fileImporter(isPresented: $importingProv,
                          allowedContentTypes: [.provFile, .data]) { result in
                if case .success(let url) = result { provURL = url }
            }
        }
    }
}

// MARK: - 插件页

struct PluginView: View {
    @EnvironmentObject var store: AppStore
    @State private var importing = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button {
                        importing = true
                    } label: {
                        Label("导入插件（.dylib / .deb）", systemImage: "puzzlepiece.extension")
                    }
                    Text("导入后在「签名」页勾选要注入的插件。deb 会自动解出里面的 dylib。插件如果依赖 ElleKit / Substrate，把依赖的 dylib 也一起导入勾选。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("已导入的插件") {
                    if store.plugins.isEmpty {
                        Text("还没有插件").foregroundStyle(.secondary)
                    }
                    ForEach(store.plugins) { plugin in
                        HStack {
                            Text("\(plugin.name).\(plugin.kind)")
                            Spacer()
                            Text(plugin.sizeText).foregroundStyle(.secondary)
                        }
                    }
                    .onDelete { offsets in
                        for i in offsets { store.deleteFile(store.plugins[i].url) }
                    }
                }
            }
            .navigationTitle("插件")
            .fileImporter(isPresented: $importing,
                          allowedContentTypes: [.dylibFile, .debFile, .data]) { result in
                if case .success(let url) = result { store.importPlugin(url) }
            }
        }
    }
}

// MARK: - 已签名页

struct SignedView: View {
    @EnvironmentObject var store: AppStore
    @State private var installURL: String?
    @State private var shareURL: URL?
    @State private var useLocalhost = false
    private static let server = LocalInstallServer()
    private var server: LocalInstallServer { Self.server }

    var body: some View {
        NavigationStack {
            List {
                if store.signedIPAs.isEmpty {
                    Text("还没有签好的 IPA，先去「签名」页签一个。")
                        .foregroundStyle(.secondary)
                }
                ForEach(store.signedIPAs) { ipa in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(ipa.displayName).bold()
                        Text("\(ipa.info?.bundleID ?? "") · 版本 \(ipa.info?.version ?? "") · \(ipa.sizeText)")
                            .font(.footnote).foregroundStyle(.secondary)
                        HStack(spacing: 16) {
                            Button("安装到桌面") { install(ipa) }
                                .buttonStyle(.borderedProminent)
                            Button("导出文件") { shareURL = ipa.url }
                                .buttonStyle(.bordered)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .onDelete { offsets in
                    for i in offsets { store.deleteFile(store.signedIPAs[i].url) }
                }
                Section {
                    Toggle("用 127.0.0.1 安装（装不上时切换试试）", isOn: $useLocalhost)
                }
            }
            .navigationTitle("已签名")
            .sheet(isPresented: Binding(
                get: { installURL != nil },
                set: { if !$0 { installURL = nil; server.stop() } }
            )) {
                if let installURL, let url = URL(string: installURL) {
                    VStack(spacing: 12) {
                        Text("点下面页面里的安装，弹出提示后选「安装」。装完再关这个页面。")
                            .font(.footnote).foregroundStyle(.secondary)
                            .padding(.top)
                        WebView(url: url)
                    }
                }
            }
            .sheet(item: Binding(
                get: { shareURL.map { ShareItem(url: $0) } },
                set: { shareURL = $0?.url }
            )) { item in
                ShareSheet(url: item.url)
            }
        }
    }

    private func install(_ ipa: IPAItem) {
        guard let info = ipa.info, !info.bundleID.isEmpty else {
            store.message = "读不到这个 IPA 的包名，没法安装"
            return
        }
        let host = useLocalhost ? "127.0.0.1" : LocalInstallServer.localIP()
        if let url = server.start(ipa: ipa.url, info: info, host: host) {
            installURL = url
        } else {
            store.message = "本地安装服务启动失败，换个网络再试"
        }
    }
}

struct ShareItem: Identifiable {
    var id: String { url.path }
    var url: URL
}

struct ShareSheet: UIViewControllerRepresentable {
    var url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

struct WebView: UIViewRepresentable {
    var url: URL
    func makeUIView(context: Context) -> WKWebView {
        let web = WKWebView()
        web.load(URLRequest(url: url))
        return web
    }
    func updateUIView(_ web: WKWebView, context: Context) {}
}

// MARK: - 说明页

struct AboutView: View {
    var body: some View {
        NavigationStack {
            List {
                Section("怎么用") {
                    Text("1. 「证书」页导入你的 p12 + 描述文件，填证书密码保存。")
                    Text("2. 「签名」页导入 IPA，选证书，需要插件就勾选，点开始签名。")
                    Text("3. 「已签名」页点安装到桌面，弹出提示选安装。")
                }
                Section("说明") {
                    Text("签名全程在手机本地完成，证书不会上传到任何服务器。证书密码存在系统钥匙串里。")
                    Text("安装时手机会起一个本地小服务把签好的 IPA 交给系统，安装清单经 api.palera.in 中转（只含包名/版本，不含证书和 IPA 本体）。")
                    Text("证书页也能用 Apple ID 登录直接申请开发者证书（免费 7 天），和 P12 证书二选一或都存着用。")
                    Text("签名引擎：开源 zsign（MIT）；Apple ID 登录申请证书：开源 SideSign（GPL-3.0）。H签名 by hanzhenghang。")
                }
            }
            .navigationTitle("说明")
        }
    }
}
