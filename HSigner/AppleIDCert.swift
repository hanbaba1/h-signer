import SwiftUI
import SideSign

/// Apple ID 申请开发者证书：登录 Apple ID（带双重验证），向苹果申请
/// 开发证书 + 描述文件，存成和 P12 导入一样的证书条目，签名时直接选。
/// 免费个人团队证书 7 天有效、最多装 3 个 App。
/// 登录与申请走开源 SideSign（GPL-3.0）；anisette 数据经公开服务器获取，
/// Apple ID 密码只发给苹果，不存本地。
@MainActor
final class AppleIDCertModel: ObservableObject {
    @Published var busy = false
    @Published var status = ""
    @Published var needsCode = false
    @Published var code = ""

    private var codeContinuation: CheckedContinuation<String?, Never>?

    func submitCode() {
        let value = code.trimmingCharacters(in: .whitespaces)
        code = ""
        needsCode = false
        codeContinuation?.resume(returning: value.isEmpty ? nil : value)
        codeContinuation = nil
    }

    func cancelCode() {
        code = ""
        needsCode = false
        codeContinuation?.resume(returning: nil)
        codeContinuation = nil
    }

    private func askCode() async -> String? {
        await withCheckedContinuation { continuation in
            codeContinuation = continuation
            needsCode = true
        }
    }

    private var adiFolder: URL {
        AppPaths.documents.appendingPathComponent("AppleID")
    }

    func apply(appleID: String, password: String, udid: String,
               bundleID: String, anisetteServer: String,
               store: AppStore) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            // 1. Anisette 数据（苹果登录要的设备校验数据）
            status = "正在获取登录校验数据…"
            guard let serverURL = URL(string: anisetteServer) else {
                throw SimpleError("anisette 服务器地址不对")
            }
            let defaults = UserDefaults.standard
            let identifier: UUID
            if let saved = defaults.string(forKey: "anisetteIdentifier"),
               let uuid = UUID(uuidString: saved) {
                identifier = uuid
            } else {
                identifier = UUID()
                defaults.set(identifier.uuidString, forKey: "anisetteIdentifier")
            }
            try? FileManager.default.createDirectory(at: adiFolder,
                                                     withIntermediateDirectories: true)
            let blobURL = adiFolder.appendingPathComponent("adi.pb")
            let existingBlob = try? Data(contentsOf: blobURL)
            let manager = AnisetteDataManager(mode: .remote(server: serverURL))
            let (anisette, newBlob) = try await manager.fetchAnisetteData(
                identifier: identifier, existingAdiBlob: existingBlob)
            if let newBlob {
                try? newBlob.write(to: blobURL)
            }

            // 2. 登录 Apple ID（双重验证弹窗输码）
            status = "正在登录 Apple ID…"
            let portal = DeveloperPortal()
            let auth = try await portal.authenticate(
                appleID: appleID, password: password,
                anisetteData: anisette, xcodeVersion: "26.0"
            ) { [weak self] request in
                switch request {
                case .selectDeliveryMethod:
                    return .requestTrustedDevice
                case .trustedDevice, .sms, .voice:
                    guard let self else { return .cancel }
                    let entered = await self.askCode()
                    if let entered, !entered.isEmpty {
                        return .verificationCode(entered)
                    }
                    return .cancel
                }
            }
            let session = auth.session

            // 3. 选团队（优先免费个人团队）
            status = "登录成功，正在读取团队…"
            let teams = try await portal.fetchTeams(for: auth.account, session: session)
            guard let team = teams.first(where: { $0.type == .free }) ?? teams.first else {
                throw SimpleError("这个 Apple ID 没有开发者团队")
            }

            // 4. 注册本机 UDID（描述文件要包含这台设备才能装）
            let cleanUDID = udid.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanUDID.isEmpty {
                status = "正在注册设备…"
                let devices = try await portal.fetchDevices(for: team, session: session)
                if !devices.contains(where: {
                    $0.identifier.caseInsensitiveCompare(cleanUDID) == .orderedSame
                }) {
                    _ = try await portal.registerDevice(
                        name: "iPhone", identifier: cleanUDID,
                        type: .iPhone, team: team, session: session)
                }
            }

            // 5. 申请开发证书（名额满了就撤销旧的再申请）
            status = "正在申请开发证书…"
            let keyStore: KeyStore
            do {
                keyStore = try await portal.addCertificate(
                    machineName: "HSigner", type: .development,
                    to: team, session: session)
            } catch {
                status = "证书名额已满，正在撤销旧证书后重试…"
                let existing = try await portal.fetchCertificates(for: team, session: session)
                for cert in existing {
                    _ = try? await portal.revokeCertificate(cert, for: team, session: session)
                }
                keyStore = try await portal.addCertificate(
                    machineName: "HSigner", type: .development,
                    to: team, session: session)
            }
            let certPassword = UUID().uuidString
            let p12Data = try keyStore.exportP12(password: certPassword)

            // 6. 注册 App ID 并下载描述文件
            status = "正在申请描述文件…"
            let appIDs = try await portal.fetchAppIDs(for: team, session: session)
            let appID: AppID
            if let found = appIDs.first(where: { $0.bundleIdentifier == bundleID }) {
                appID = found
            } else {
                appID = try await portal.addAppID(
                    withName: "HSigner", bundleIdentifier: bundleID,
                    team: team, session: session)
            }
            let profile: ProvisioningProfile
            do {
                profile = try await portal.downloadProvisioningProfile(
                    for: appID, isTeamProfile: true, team: team, session: session)
            } catch {
                let devices = try await portal.fetchDevices(for: team, session: session)
                let certs = try await portal.fetchCertificates(for: team, session: session)
                profile = try await portal.createProvisioningProfile(
                    name: "HSigner \(bundleID)", appID: appID,
                    certificateIDs: certs.compactMap { $0.identifier },
                    deviceIDs: devices.compactMap { $0.deviceID },
                    team: team, session: session)
            }

            // 7. 存成证书条目，签名页直接能选
            store.saveCert(p12Data: p12Data, provData: profile.data,
                           password: certPassword,
                           name: "Apple ID 证书（\(appleID)）")
            status = "申请完成，已保存到证书列表。免费证书 7 天有效，到期后回来重新申请一次。"
        } catch {
            status = "申请失败：\(error.localizedDescription)"
        }
    }
}

struct SimpleError: LocalizedError {
    var message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct AppleIDCertSection: View {
    @EnvironmentObject var store: AppStore
    @StateObject private var model = AppleIDCertModel()
    @AppStorage("appleIDEmail") private var email = ""
    @AppStorage("deviceUDID") private var udid = ""
    @AppStorage("anisetteServer") private var anisetteServer = "https://ani.sidestore.io"
    @State private var password = ""
    @State private var bundleID = "com.hanzhenghang.hsigner"

    var body: some View {
        Section("Apple ID 申请证书") {
            TextField("Apple ID 邮箱", text: $email)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("Apple ID 密码", text: $password)
            TextField("本机 UDID", text: $udid)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("包名（Bundle ID）", text: $bundleID)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button(model.busy ? "申请中…" : "登录并申请证书") {
                Task {
                    await model.apply(appleID: email, password: password,
                                      udid: udid, bundleID: bundleID,
                                      anisetteServer: anisetteServer,
                                      store: store)
                    password = ""
                }
            }
            .disabled(model.busy || email.isEmpty || password.isEmpty || bundleID.isEmpty)
            if !model.status.isEmpty {
                Text(model.status).font(.footnote).foregroundStyle(.secondary)
            }
            Text("免费个人证书 7 天有效、最多装 3 个 App。用这个证书签名时，App 包名会自动改成上面填的包名。UDID 不知道的话，Safari 打开 udid.tech 按提示装描述文件就能看到。证书名额满时会自动撤销这个 Apple ID 旧的开发证书，其他工具签的 App 可能要重签。密码只发给苹果登录，不保存。")
                .font(.footnote).foregroundStyle(.secondary)
            DisclosureGroup("高级") {
                TextField("anisette 服务器", text: $anisetteServer)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
        }
        .alert("输入双重验证代码", isPresented: $model.needsCode) {
            TextField("6 位代码", text: $model.code)
                .keyboardType(.numberPad)
            Button("确定") { model.submitCode() }
            Button("取消", role: .cancel) { model.cancelCode() }
        } message: {
            Text("代码已发到你的受信任设备上")
        }
    }
}
