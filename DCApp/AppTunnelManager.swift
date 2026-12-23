import SwiftUI
import Combine
import Network
import WebKit

// MARK: - 앱 전용 VPN / 프록시 (AppTunnel) 연동
// AppTunnel(Go 엔진 + ObjC++ 브릿지)의 터널을 앱 안에서 켜고 끄고, 웹 화면(WKWebView)이 그 프록시를 쓰게 맞춘다.
// 로컬 프록시는 SOCKS5·HTTP CONNECT를 첫 바이트로 구분해 둘 다 받으므로(엔진 serveProxyClient) 웹뷰에는 SOCKS5로 연결한다.
// 외부 프록시 모드(HTTP/HTTPS/SOCKS5)는 로컬 프록시가 없어서 설정에 적힌 서버를 그대로 쓴다 (인증이 필요한 프록시는 WKWebView가 못 씀).
// 429(요청 제한)가 걸리면 설정에 따라 1분간 자동으로 켰다가 끈다.

@MainActor
final class AppTunnelManager: ObservableObject {
    static let shared = AppTunnelManager()
    static let autoOn429Key = "appTunnelAutoOn429"
    static let autoOn429RandomKey = "appTunnelAutoOn429Random"
    /// 429 자동 켜짐 유지 시간(초)
    static let autoSeconds = 60

    @Published private(set) var isRunning = false
    @Published private(set) var hasProfile = false
    @Published var autoOn429: Bool {
        didSet { Profile.defaults.set(autoOn429, forKey: Self.autoOn429Key) }
    }
    @Published var autoOn429Random: Bool {
        didSet { Profile.defaults.set(autoOn429Random, forKey: Self.autoOn429RandomKey) }
    }
    /// 429로 자동 켜진 터널이 꺼지기까지 남은 초 (0이면 자동 상태 아님)
    @Published private(set) var autoOffRemaining = 0
    @Published var lastError: String?

    private var observing = false
    private var autoOffTask: Task<Void, Never>?

    static var isSupported: Bool {
        if #available(iOS 17.0, *) { return true }
        return false
    }

    private init() {
        autoOn429 = Profile.defaults.object(forKey: Self.autoOn429Key) as? Bool ?? false
        autoOn429Random = Profile.defaults.object(forKey: Self.autoOn429RandomKey) as? Bool ?? false
    }

    /// 앱 시작 때: 상태 알림 관찰 시작 + 지금 상태 읽기 + 웹 프록시 맞추기
    func startObserving() {
        guard !observing else { return }
        observing = true
        NotificationCenter.default.addObserver(forName: .ATNTunnelStateDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.refreshState()
                self?.syncWebKitProxy()
            }
        }
        refreshState()
        syncWebKitProxy()
    }

    struct TunnelProfile: Identifiable, Hashable { let id: String; let name: String }
    /// 저장된 프로필 목록 (읽을 수 있고 연결 설정이 있는 것만)
    @Published private(set) var profiles: [TunnelProfile] = []
    @Published private(set) var selectedProfileID = ""

    func refreshProfiles() {
        let list = ATNListProfiles(nil).compactMap { (d: [AnyHashable: Any]) -> TunnelProfile? in
            guard let id = d["id"] as? String, (d["readable"] as? Bool) == true, (d["configured"] as? Bool) == true else { return nil }
            return TunnelProfile(id: id, name: (d["name"] as? String) ?? id)
        }
        if profiles != list { profiles = list }
        let sel = ATNSelectedProfileID() ?? ""
        if selectedProfileID != sel { selectedProfileID = sel }
    }

    /// 프로필 바꾸기: 앱을 다시 켜지 않고 바로 적용 (연결 중이면 새 프로필로 재연결)
    func selectProfile(_ id: String) {
        guard id != selectedProfileID else { return }
        var err: NSString?
        guard ATNSelectProfile(id.isEmpty ? nil : id, &err) else { lastError = (err as String?) ?? "프로필을 바꾸지 못했어요"; refreshProfiles(); return }
        lastError = nil
        let wasRunning = ATNIsTunnelRunning()
        refreshProfiles()
        if wasRunning {
            cancelAutoOff()
            _ = startTunnel()      // ATNStartRuntimeTunnel이 기존 터널을 멈추고 새 프로필로 다시 시작
        }
        refreshState()
    }

    func refreshState() {
        refreshProfiles()
        let running = ATNIsTunnelRunning()
        if isRunning != running { isRunning = running }
        let profile = ATNHasConfiguredProfile()
        if hasProfile != profile { hasProfile = profile }
        if !running { cancelAutoOff() }      // 밖에서 꺼졌으면 자동 끄기 표시도 정리
    }

    /// 사용자가 직접 켜고 끔 (자동 끄기 타이머는 취소 → 수동으로 켠 것은 계속 유지, 상세 설정 시트 스위치와도 동기화)
    func toggleTunnel(_ on: Bool) {
        cancelAutoOff()
        lastError = nil
        if on {
            if startTunnel() { ATNSetSettingEnabled(true) }
        } else {
            ATNSetSettingEnabled(false)
            stopTunnel()
        }
    }

    /// 요청 제한(429)이 걸렸을 때: 설정이 켜져 있고 프로필이 있으면 1분간 자동으로 켬 (이미 켜져 있으면 연장)
    func triggerOn429() {
        guard Self.isSupported, autoOn429, ATNHasConfiguredProfile() else { return }
        if ATNIsTunnelRunning() && autoOffTask == nil { return }      // 사용자가 직접 켜 둔 상태는 건드리지 않음
        if !ATNIsTunnelRunning() {
            if autoOn429Random {
                refreshProfiles()
                if profiles.count >= 2 {
                    let candidates = profiles.filter { $0.id != selectedProfileID }
                    if let picked = (candidates.isEmpty ? profiles : candidates).randomElement() {
                        var err: NSString?
                        if ATNSelectProfile(picked.id, &err) {
                            refreshProfiles()
                        }
                    }
                }
            }
            guard startTunnel() else { return }
        }
        startAutoOffCountdown()
    }

    // MARK: 내부

    private func startAutoOffCountdown() {
        autoOffTask?.cancel()
        autoOffRemaining = Self.autoSeconds
        autoOffTask = Task { @MainActor [weak self] in
            while let self, self.autoOffRemaining > 0 {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
                self.autoOffRemaining -= 1
            }
            guard let self, !Task.isCancelled else { return }
            self.autoOffTask = nil
            self.stopTunnel()
        }
    }

    private func cancelAutoOff() {
        autoOffTask?.cancel()
        autoOffTask = nil
        if autoOffRemaining != 0 { autoOffRemaining = 0 }
    }

    @discardableResult
    private func startTunnel() -> Bool {
        var err: NSString?
        let ok = ATNStartRuntimeTunnel(&err)
        if !ok { lastError = (err as String?) ?? "AppTunnel을 시작하지 못했어요" }
        refreshState()
        syncWebKitProxy()
        return ok
    }

    private func stopTunnel() {
        // 순서 중요: 웹 프록시를 먼저 비우고(죽은 포트로 연결하려는 요청이 남지 않게) 터널을 끔
        clearWebKitProxyNow()
        ATNStopRuntimeTunnel()
        refreshState()
        syncWebKitProxy()
    }

    /// 웹 화면 프록시가 바뀌었음 (WebKit이 옛 연결에 매달려 멈춘 로딩을 다시 시작하라는 신호)
    static let webKitProxyChanged = Notification.Name("DCAppWebKitProxyChanged")
    private var appliedSignature = ""
    private var syncTask: Task<Void, Never>?

    /// 터널이 꺼지는 즉시 웹 프록시 비우기 (동기)
    private func clearWebKitProxyNow() {
        syncTask?.cancel()
        guard #available(iOS 17.0, *) else { return }
        let store = Profile.websiteDataStore
        if !store.proxyConfigurations.isEmpty { store.proxyConfigurations = [] }
        ExternalProxyBridge.shared.stop()
        if !appliedSignature.isEmpty {
            appliedSignature = ""
            NotificationCenter.default.post(name: Self.webKitProxyChanged, object: nil)
        }
    }

    /// 웹 화면 저장소의 프록시를 지금 터널 상태에 맞춤 (iOS 17+). 꺼져 있으면 비움. 같은 설정이면 다시 걸지 않음 (연결이 불필요하게 끊기지 않게)
    /// 코어(ATNCore)는 앱 시작 때 켜져 있던 경우에만 저장소에 프록시를 걸고, 앱 안에서 켜고 끈 뒤로는 훅이 이 값을 그대로 통과시키므로 여기서 맞춤
    func syncWebKitProxy() {
        guard #available(iOS 17.0, *) else { return }
        syncTask?.cancel()
        syncTask = Task { @MainActor in
            let store = Profile.websiteDataStore
            guard ATNIsTunnelRunning() else { clearWebKitProxyNow(); return }
            guard let (config, signature) = await Self.webKitProxyConfiguration() else {
                // 쓸 수 있는 프록시가 없음 → 죽은 주소로 연결하다 멈추지 않게 비움
                lastError = lastError ?? "웹 화면에 쓸 프록시를 만들지 못했어요"
                clearWebKitProxyNow()
                return
            }
            if Task.isCancelled { return }
            guard signature != appliedSignature else { return }
            store.proxyConfigurations = [config]
            appliedSignature = signature
            NotificationCenter.default.post(name: Self.webKitProxyChanged, object: nil)
        }
    }

    @available(iOS 17.0, *)
    private static func webKitProxyConfiguration() async -> (ProxyConfiguration, String)? {
        let mode = ATNSettingMode()
        if mode == ATNModeWireGuard {
            let port = ATNCurrentProxyPort()
            guard port > 0, let p = NWEndpoint.Port(rawValue: port) else { return nil }
            // WireGuard 모드: 터널이 연 인증 없는 로컬 프록시 (SOCKS5·HTTP CONNECT 모두 받음)
            ExternalProxyBridge.shared.stop()
            return (ProxyConfiguration(socksv5Proxy: .hostPort(host: "127.0.0.1", port: p)), "wg:\(port)")
        }
        // 외부 프록시 모드
        let srv = ATNSettingProxyServer()
        let host = (srv["host"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, let portNum = UInt16(srv["port"] ?? ""), NWEndpoint.Port(rawValue: portNum) != nil else { return nil }
        let user = (srv["username"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if user.isEmpty {
            // 인증 없는 서버: WebKit이 직접 연결
            ExternalProxyBridge.shared.stop()
            let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: portNum)!)
            let cfg = mode == ATNModeSOCKS5
                ? ProxyConfiguration(socksv5Proxy: endpoint)
                : ProxyConfiguration(httpCONNECTProxy: endpoint, tlsOptions: mode == ATNModeHTTPS ? NWProtocolTLS.Options() : nil)
            return (cfg, "ext:\(mode):\(host):\(portNum)")
        }
        // 인증이 필요한 서버: WKWebView(WebKit 네트워크 프로세스)는 프록시 아이디·비밀번호를 보내지 못해 연결이 멈춤
        // → 앱 안에 인증 없는 로컬 SOCKS5 중계를 띄우고, 그 중계가 아이디·비밀번호로 외부 서버에 연결
        let pass = ATNCurrentProxyPassword()
        guard let localPort = await ExternalProxyBridge.shared.start(mode: mode, host: host, port: portNum, user: user, pass: pass),
              let p = NWEndpoint.Port(rawValue: localPort) else { return nil }
        return (ProxyConfiguration(socksv5Proxy: .hostPort(host: "127.0.0.1", port: p)), "bridge:\(mode):\(host):\(portNum):\(user):\(localPort)")
    }
}

// MARK: - 설정 화면 섹션

struct AppTunnelSettingsSection: View {
    @ObservedObject private var tunnel = AppTunnelManager.shared

    var body: some View {
        Section {
            if !AppTunnelManager.isSupported {
                Text("iOS 17 이상에서 사용할 수 있어요").foregroundStyle(.secondary)
            } else {
                Toggle(isOn: Binding(get: { tunnel.isRunning }, set: { tunnel.toggleTunnel($0) })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("AppTunnel 연결")
                        if let e = tunnel.lastError {
                            Text(e).font(.caption).foregroundStyle(.red)
                        } else if tunnel.autoOffRemaining > 0 {
                            Text("요청 제한으로 자동 연결 중 · \(tunnel.autoOffRemaining)초 뒤 꺼져요").font(.caption).foregroundStyle(.secondary)
                        } else if !tunnel.hasProfile {
                            Text("먼저 아래 상세 설정에서 프로필을 만들어 주세요").font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text(tunnel.isRunning ? "연결됨" : "꺼짐").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .disabled(!tunnel.hasProfile && !tunnel.isRunning)
                if !tunnel.profiles.isEmpty {
                    Picker("프로필", selection: Binding(get: { tunnel.selectedProfileID }, set: { tunnel.selectProfile($0) })) {
                        if !tunnel.profiles.contains(where: { $0.id == tunnel.selectedProfileID }) { Text("선택 안 함").tag(tunnel.selectedProfileID) }
                        ForEach(tunnel.profiles) { Text($0.name).tag($0.id) }
                    }
                }
                Button("AppTunnel 상세 설정 (프로필·진단)") {
                    ATNPresentSettingsFromVC(nil)
                }
                Toggle("요청 제한 시 1분간 자동 켜기", isOn: $tunnel.autoOn429)
                    .disabled(!tunnel.hasProfile)
                if tunnel.autoOn429 {
                    Toggle("자동 켜짐 시 프로필 랜덤 선택", isOn: $tunnel.autoOn429Random)
                        .disabled(tunnel.profiles.count < 2)
                }
            }
        } header: {
            Text("앱 전용 VPN / 프록시 (AppTunnel)")
        } footer: {
            Text(AppTunnelManager.isSupported
                 ? "평소에는 꺼져 있다가 글·목록 페이지가 '너무 많은 요청으로 이용하실 수 없습니다'로 열리지 않을 때만 자동으로 AppTunnel을 켜고 1분 뒤 자동으로 끕니다. (댓글·글쓰기·추천 요청 제한에는 켜지지 않아요) 프로필 랜덤 선택을 켜면 저장된 여러 프로필 중 무작위로 연결됩니다."
                 : "iOS 17 이상에서 사용할 수 있어요")
        }
        .onAppear { tunnel.refreshState() }
    }
}
