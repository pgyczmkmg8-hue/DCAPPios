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
    static let autoOnIPBlockKey = "appTunnelAutoOnIPBlock"
    /// 컨트롤바 둘째 칸의 새로고침을 VPN 켜기·끄기 버튼으로 (기본 꺼짐)
    static let barButtonKey = "appTunnelBarButton"
    /// 직접 켜고 끈 뒤 웹 연결을 바꾸는 중
    @Published private(set) var isApplying = false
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
    /// 글·댓글이 통신사 IP 등으로 막히면 자동으로 켤지 (기본 꺼짐)
    @Published var autoOnIPBlock: Bool {
        didSet { Profile.defaults.set(autoOnIPBlock, forKey: Self.autoOnIPBlockKey) }
    }
    /// 자동으로 켜려다 실패함 → 다시 성공할 때까지는 저절로 켜지 않고 버튼으로만
    private var autoIPBlockFailed = false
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
        autoOnIPBlock = Profile.defaults.bool(forKey: Self.autoOnIPBlockKey)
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
        ipBlockGallery = nil      // 직접 고른 연결은 저절로 끄지 않음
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
        // 꺼졌거나 상세 설정에서 프로필을 바꿈 → IP 차단 때문에 켰다는 기록을 지움
        if ipBlockGallery != nil, !running || selectedProfileID != ipBlockProfile { ipBlockGallery = nil }
    }

    /// 사용자가 직접 켜고 끔 (자동 끄기 타이머는 취소 → 수동으로 켠 것은 계속 유지, 상세 설정 시트 스위치와도 동기화)
    func toggleTunnel(_ on: Bool) {
        cancelAutoOff()
        ipBlockGallery = nil      // 직접 켜고 끈 것은 저절로 끄지 않음
        lastError = nil
        if on {
            if startTunnel() { ATNSetSettingEnabled(true) }
        } else {
            ATNSetSettingEnabled(false)
            stopTunnel()
        }
        isApplying = true
        Task { @MainActor in
            await syncTask?.value
            await resetTask?.value
            isApplying = false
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

    // MARK: 글·댓글이 IP로 막혔을 때

    enum IPBlockPlan { case auto, offer, alreadyOn, noProfile, unsupported }

    func ipBlockPlan() -> IPBlockPlan {
        guard Self.isSupported else { return .unsupported }
        refreshState()
        if isRunning { return .alreadyOn }
        guard hasProfile else { return .noProfile }
        return autoOnIPBlock && !autoIPBlockFailed ? .auto : .offer
    }

    /// 켜고 웹 화면이 터널을 쓰기 시작할 때까지 기다림. 실패하면 이유를 돌려줌 (성공은 nil).
    /// 이번 실행 동안만 켬 (앱을 다시 켜면 꺼져 있음). 설정의 '연결' 스위치로 끌 수 있음
    func startForIPBlock(gallery: String?) async -> String? {
        cancelAutoOff()
        lastError = nil
        let wasRunning = ATNIsTunnelRunning()
        guard startTunnel() else { autoIPBlockFailed = true; return lastError ?? "AppTunnel을 시작하지 못했어요" }
        for _ in 0..<40 {
            guard !Task.isCancelled else { return "VPN 연결이 취소됐어요" }
            if ATNIsTunnelRunning(), !appliedSignature.isEmpty {
                let current = syncGeneration
                await syncTask?.value      // 옛 연결을 끊는 것까지 끝난 뒤에 양식을 다시 받게
                await resetTask?.value
                guard !Task.isCancelled, ATNIsTunnelRunning() else { return "VPN 연결이 중단됐어요" }
                guard current == syncGeneration, !appliedSignature.isEmpty else { continue }
                autoIPBlockFailed = false
                if !wasRunning {
                    ipBlockProfile = selectedProfileID
                    ipBlockGallery = gallery
                }
                return nil
            }
            if !ATNIsTunnelRunning() { break }
            try? await Task.sleep(for: .milliseconds(200))
        }
        autoIPBlockFailed = true
        let reason = lastError ?? "연결이 시간 안에 끝나지 않았어요"
        stopTunnel()      // 반쯤 켜진 채로 두면 웹 화면이 멈춤
        return reason
    }

    // MARK: IP 차단 때문에 켠 VPN → 다른 갤러리에 쓰기 직전에 끔

    /// IP 차단에 대응해 켠 경우 그 갤러리 (미니 mi$, 인물 pr$). 직접 켰거나 꺼지면 nil. 앱을 다시 켜면 이 VPN은 꺼져 있으므로 저장하지 않음
    private(set) var ipBlockGallery: String?
    private var ipBlockProfile = ""
    /// 지금 보내는 중인 등록 (끝나기 전에는 VPN을 끄지 않음)
    private var sends: Set<UUID> = []
    enum ReleaseResult: String { case unnecessary, released, failed }
    private var releaseTask: Task<ReleaseResult, Never>?
    private var resetFailed = false
    // WebKit이 직접 연결했던 외부 프록시는 로컬 터널을 내려도 기존 소켓이 남을 수 있다.
    private var directResetPending = false
    var isReleasing: Bool { releaseTask != nil }

    /// limit: 끝났다는 알림이 안 올 수 있는 웹 화면의 요청만 (초)
    func beginSend(limit: Int? = nil) -> UUID {
        let id = UUID()
        sends.insert(id)
        if let limit { Task { @MainActor in try? await Task.sleep(for: .seconds(limit)); sends.remove(id) } }
        return id
    }
    func endSend(_ id: UUID) { sends.remove(id) }

    func needsRelease(for gallery: String?) -> Bool {
        if releaseTask != nil || refreshTask != nil || resetFailed { return true }
        guard let from = ipBlockGallery, let gallery else { return false }
        return from != gallery && ATNIsTunnelRunning()
    }

    /// 전송 대기 중 수동 연결로 바뀌면 그 연결을 끄거나 전송하지 않는다.
    func releaseIPBlockVPN(for gallery: String?) async -> ReleaseResult {
        if let running = releaseTask { return await running.value }
        if let refreshTask {      // 네트워크 전환으로 연결을 새로 맺는 중 → 끝난 뒤 새 연결로
            await refreshTask.value
            if releaseTask == nil, !needsRelease(for: gallery) { return Task.isCancelled ? .failed : .released }
            if let running = releaseTask { return await running.value }
        }
        guard !Task.isCancelled else { return .failed }
        guard needsRelease(for: gallery) else { return .unnecessary }
        return await shutOff { self.ipBlockGallery.map { $0 != gallery } ?? false }
    }

    /// IP 차단 때문에 켠 VPN을 끄고 옛 연결이 남지 않았는지 확인. wanted: 보내던 것이 끝난 뒤에도 끌 이유가 그대로인지
    private func shutOff(_ wanted: @escaping @MainActor () -> Bool) async -> ReleaseResult {
        let profile = ipBlockProfile
        let task = Task { @MainActor () -> ReleaseResult in
            for _ in 0..<50 {
                if sends.isEmpty || !ATNIsTunnelRunning() { break }
                try? await Task.sleep(for: .milliseconds(200))
            }
            if ATNIsTunnelRunning() {
                guard sends.isEmpty, wanted(), selectedProfileID == profile else { return .failed }
                cancelAutoOff()
                stopTunnel()
            }
            // 대기 중 사용자가 직접 껐을 때도 같은 OFF 검증을 거친다.
            await syncTask?.value
            await resetTask?.value
            guard !ATNIsTunnelRunning() else { return .failed }
            _ = await dropOldConnections("")
            try? await Task.sleep(for: .milliseconds(300))
            guard !ATNIsTunnelRunning(), appliedSignature.isEmpty, connectionKey == "off" else { return .failed }
            if #available(iOS 17.0, *), !Profile.websiteDataStore.proxyConfigurations.isEmpty { return .failed }
            if resetFailed {
                guard !directResetPending else { return .failed }
                // 로컬 중계는 터널과 리스너 양쪽이 닫히면 옛 경로로 전송할 수 없다.
                ExternalProxyBridge.shared.stop()
                resetFailed = false
            }
            return .released
        }
        releaseTask = task
        let result = await task.value
        releaseTask = nil
        return result
    }

    // MARK: IP 차단 때문에 켠 VPN → 글·댓글 등록이 끝나면 끔

    private var afterPostTask: Task<Void, Never>?

    /// 등록이 끝난 뒤 부름. 직접 켠 VPN(ipBlockGallery == nil)은 건드리지 않음.
    /// 끄면 웹 연결이 끊기므로 다른 전송·쓰고 있는 글(busy)이 모두 끝나고 화면 로딩(loading)이 멎은 다음에 끔
    func releaseAfterPost(busy: @escaping @MainActor () -> Bool, loading: @escaping @MainActor () -> Bool,
                          done: @escaping @MainActor () -> Void) {
        guard afterPostTask == nil, ipBlockGallery != nil, ATNIsTunnelRunning() else { return }
        let profile = ipBlockProfile
        afterPostTask = Task { @MainActor in
            defer { afterPostTask = nil }
            var calm = 0, waited = 0
            while calm < 5 {      // 1.5초 동안 조용하면 (등록 뒤 댓글을 다시 받는 요청이 끝날 시간)
                try? await Task.sleep(for: .milliseconds(300))
                waited += 1
                // 그사이 직접 켜고 끔·프로필을 바꿈·다른 갤러리 때문에 이미 끄는 중 → 할 일 없음
                guard ipBlockGallery != nil, ATNIsTunnelRunning(), selectedProfileID == profile, releaseTask == nil else { return }
                calm = sends.isEmpty && !busy() && (!loading() || waited > 50) ? calm + 1 : 0
            }
            if await shutOff({ self.ipBlockGallery != nil }) == .released { done() }
        }
    }

    // MARK: 네트워크 전환 (셀룰러 ↔ Wi-Fi)

    /// WebKit은 이미 맺은 HTTP/2·QUIC 연결을 전환 뒤에도 계속 쓸 수 있음 → 통신사 IP로 막힌 뒤 Wi-Fi로 바꿔도 옛 IP로 나감.
    /// 셀룰러에서 벗어났거나, IP로 막힌 적이 있고 네트워크가 바뀐 경우 다음에 글·댓글을 쓰기 직전에 한 번 새로 맺음
    private var networkKind: String?
    private var networkChanged = false
    private var ipBlockSeen = false
    private var refreshTask: Task<Void, Never>?
    /// 셀룰러 → 다른 네트워크. 차단 안내를 알아보지 못했더라도 통신사 IP 연결은 남기지 않음
    private var leftCellular = false
    private var blockRefreshAt = Date.distantPast
    var needsFreshConnection: Bool { (leftCellular || (networkChanged && ipBlockSeen)) && !ATNIsTunnelRunning() }

    func noteIPBlock() { ipBlockSeen = true }

    func noteNetwork(_ kind: String) {
        guard kind != "offline", kind != networkKind else { return }
        if networkKind != nil { networkChanged = true }
        leftCellular = kind != "cell" && (leftCellular || networkKind == "cell")
        networkKind = kind
    }

    /// Wi-Fi인데 통신사 IP로 막힘 → 옛 셀룰러 연결일 수 있으니 새로 맺게 표시.
    /// 휴대폰 핫스팟처럼 정말 통신사 IP인 Wi-Fi도 있어 2분에 한 번만 (또 막히면 false → VPN 안내로)
    func retryOnFreshConnection() -> Bool {
        guard networkKind == "wifi", !ATNIsTunnelRunning(), Date().timeIntervalSince(blockRefreshAt) > 120 else { return false }
        blockRefreshAt = Date()
        networkChanged = true
        ipBlockSeen = true
        return true
    }

    /// 옛 연결을 끊고 새로 맺음. 다른 화면이 보내거나 불러오는 중이면(idle이 false) 끊지 않고 다음 기회로 미룸. 실제로 새로 맺었으면 true
    func refreshConnections(idle: @escaping @MainActor () -> Bool) async -> Bool {
        if let refreshTask { await refreshTask.value; return true }
        guard needsFreshConnection else { return false }
        await resetTask?.value
        for _ in 0..<30 {
            if sends.isEmpty, releaseTask == nil, idle() { break }
            try? await Task.sleep(for: .milliseconds(150))
        }
        if let refreshTask { await refreshTask.value; return true }
        guard needsFreshConnection, sends.isEmpty, releaseTask == nil, idle() else { return false }
        let was = (networkChanged, ipBlockSeen, leftCellular)
        networkChanged = false
        ipBlockSeen = false
        leftCellular = false
        var ok = false
        let task = webUpdate { ok = await self.restartNetworkProcess() }
        refreshTask = task
        resetTask = task      // VPN을 켜고 끄는 쪽도 이것이 끝난 다음에
        await task.value
        refreshTask = nil
        if !ok {      // 새로 맺지 못함 → 다음에 다시
            networkChanged = networkChanged || was.0
            ipBlockSeen = ipBlockSeen || was.1
            leftCellular = leftCellular || (was.2 && networkKind != "cell")
        }
        return ok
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
    private var syncGeneration = UUID()
    private var syncTask: Task<Void, Never>?
    private var pendingWebUpdates = 0

    /// 대기열에 들어간 작업도 포함한다. 이전 세대가 취소돼도 쿠키 복원은 별도 작업으로 끝까지 진행된다.
    private func webUpdate(_ operation: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        pendingWebUpdates += 1
        return Task { @MainActor in
            defer { pendingWebUpdates -= 1 }
            await operation()
        }
    }

    /// 오류 당시의 상태만 표시한다. 프록시 주소·계정·포트는 노출하지 않는다.
    var pageProxyStatus: String {
        guard #available(iOS 17.0, *) else { return "프록시 꺼짐" }
        if pendingWebUpdates > 0 { return "연결 재설정 중" }
        if appliedSignature.hasPrefix("bridge:"), !ExternalProxyBridge.shared.isReady { return "외부 중계 끊김" }
        if !pageProxyMatchesTunnel { return "프록시 불일치" }
        if appliedSignature.hasPrefix("bridge:") { return "외부 중계" }
        if appliedSignature.hasPrefix("ext:") { return "외부 프록시" }
        return appliedSignature.isEmpty ? "프록시 꺼짐" : "AppTunnel 켜짐"
    }

    @available(iOS 17.0, *)
    private var pageProxyMatchesTunnel: Bool {
        let empty = Profile.websiteDataStore.proxyConfigurations.isEmpty
        guard ATNIsTunnelRunning() else { return empty && appliedSignature.isEmpty }
        guard !empty, !appliedSignature.isEmpty else { return false }
        if ATNSettingMode() == ATNModeWireGuard {
            let port = ATNCurrentProxyPort()
            return port > 0 && appliedSignature == "wg:\(port)"
        }
        if appliedSignature.hasPrefix("bridge:") { return ExternalProxyBridge.shared.isReady }
        return appliedSignature.hasPrefix("ext:")
    }

    /// 일반 조회 실패만으로 공유 NetworkProcess를 종료하지 않는다.
    /// 이미 시작된 쿠키 복원까지 기다리고, 실제 경로가 어긋난 경우에만 한 번 다시 맞춘다.
    func preparePageRetry(requireVPN: Bool, manual: Bool = false) async -> Bool {
        guard #available(iOS 17.0, *) else { return !requireVPN }
        var repaired = false
        for _ in 0..<80 {
            if pendingWebUpdates > 0 || releaseTask != nil {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return false }
                continue
            }
            guard !Task.isCancelled, !requireVPN || ATNIsTunnelRunning() else { return false }
            if pageProxyMatchesTunnel {
                // OFF로 보이지만 새 NetworkProcess가 이전 포트를 기억하는 경우에도 해제를 다시 전달한다.
                if manual, appliedSignature.isEmpty, sends.isEmpty {
                    Profile.websiteDataStore.proxyConfigurations = []
                    return pageProxyMatchesTunnel
                }
                return true
            }
            guard !repaired, sends.isEmpty else { return false }
            repaired = true
            syncWebKitProxy(repairing: true)
        }
        return false
    }

    /// 터널이 꺼지는 즉시 웹 프록시 비우기 (동기)
    private func clearWebKitProxyNow() {
        syncGeneration = UUID()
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
    func syncWebKitProxy(repairing: Bool = false) {
        guard #available(iOS 17.0, *) else { return }
        syncTask?.cancel()
        let current = UUID()
        syncGeneration = current
        syncTask = webUpdate { [self] in
            guard !Task.isCancelled, current == syncGeneration else { return }
            let store = Profile.websiteDataStore
            guard ATNIsTunnelRunning() else {
                clearWebKitProxyNow()
                _ = await dropOldConnections("")
                return
            }
            let result = await Self.webKitProxyConfiguration()
            guard !Task.isCancelled, current == syncGeneration else { return }
            guard let (config, signature) = result else {
                lastError = lastError ?? "웹 화면에 쓸 프록시를 만들지 못했어요"
                // 재시도 중 중계 복구가 실패해도 켜 둔 VPN을 직접 연결로 바꾸지 않는다.
                if repairing && ATNIsTunnelRunning() { return }
                clearWebKitProxyNow()
                return
            }
            let changed = signature != appliedSignature || store.proxyConfigurations.isEmpty
            if changed {
                store.proxyConfigurations = [config]
                appliedSignature = signature
            }
            let dropped = await dropOldConnections(signature)
            // 연결을 이미 끊었으면, 그사이 새 동기화로 바뀌었어도 알려야 멈춘 로딩이 다시 시작됨
            if changed || dropped { NotificationCenter.default.post(name: Self.webKitProxyChanged, object: nil) }
        }
    }

    /// 마지막으로 반영한 연결 상태 (프로필 + 프록시). nil = 앱을 켠 직후
    private var connectionKey: String?
    private var resetTask: Task<Void, Never>?

    /// 터널이 앱을 쓰는 도중에 켜지거나 꺼지거나 바뀌면 WebKit의 옛 연결을 끊음.
    /// 프록시 설정만 바꾸면 WebKit은 이미 맺은 연결을 계속 써서(WebKit bug 316948), VPN을 켠 뒤에도 디시에는 옛 IP로 나감.
    /// 네트워크 프로세스를 다시 띄우면 연결이 새로 맺히는데, 로그인 같은 세션 쿠키는 함께 사라지므로 담아 뒀다가 다시 넣음
    private func dropOldConnections(_ signature: String) async -> Bool {
        let key = signature.isEmpty ? "off" : "\(ATNSelectedProfileID() ?? "")|\(signature)"
        let last = connectionKey
        connectionKey = key
        guard let last, last != key || resetFailed else { await resetTask?.value; return false }
        let previous = resetTask
        // 도중에 취소되면 쿠키를 잃으므로 syncTask와 따로 돌림
        let task = webUpdate { [self] in
            await previous?.value
            guard await restartNetworkProcess() else {
                self.resetFailed = true
                if last.contains("|ext:") { self.directResetPending = true }
                self.lastError = "이미 열린 연결은 앱을 다시 켜야 바뀌어요"
                return
            }
            self.resetFailed = false
            self.directResetPending = false
        }
        resetTask = task
        await task.value
        return true
    }

    /// 웹 네트워크 프로세스를 다시 띄워 모든 연결을 새로 맺게 함. 세션 쿠키는 담아 뒀다가 다시 넣음. 할 수 없는 iOS면 false
    private func restartNetworkProcess() async -> Bool {
        let store = Profile.websiteDataStore
        let terminate = NSSelectorFromString("_terminateNetworkProcess")      // 공개 API에는 연결만 끊는 방법이 없음
        guard store.responds(to: terminate) else { return false }
        SessionKeeper.shared.paused = true      // 쿠키가 비어 있는 틈에 저장하면 로그인이 지워짐
        defer { SessionKeeper.shared.paused = false }
        let cookies = await store.httpCookieStore.allCookies()
        store.perform(terminate)
        try? await Task.sleep(for: .milliseconds(300))
        for cookie in cookies { await store.httpCookieStore.setCookie(cookie) }
        // 새 프로세스는 지우기 전의 프록시를 다시 물고 뜸 → 지금 설정(꺼졌으면 빈 값)을 한 번 더 보냄
        if #available(iOS 17.0, *) {
            let current = store.proxyConfigurations
            store.proxyConfigurations = current
        }
        return true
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
    @AppStorage(AppTunnelManager.barButtonKey, store: Profile.defaults) private var barButton = false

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
                Toggle(isOn: $barButton) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("새로고침 대신 VPN 버튼")
                        Text("컨트롤바 두 번째 페이지의 새로고침을 VPN 켜기·끄기 버튼으로 바꿉니다").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Button("AppTunnel 상세 설정 (프로필·진단)") {
                    ATNPresentSettingsFromVC(nil)
                }
                Toggle("요청 제한 시 1분간 자동 켜기", isOn: $tunnel.autoOn429)
                    .disabled(!tunnel.hasProfile)
                Toggle("IP 차단 시 VPN 자동 켜기", isOn: $tunnel.autoOnIPBlock)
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
                 ? "평소에는 꺼져 있다가 글·목록 페이지가 '너무 많은 요청으로 이용하실 수 없습니다'로 열리지 않을 때만 자동으로 AppTunnel을 켜고 1분 뒤 자동으로 끕니다. (댓글·글쓰기·추천 요청 제한에는 켜지지 않아요) 프로필 랜덤 선택을 켜면 저장된 여러 프로필 중 무작위로 연결됩니다.\nIP 차단 시 자동 켜기: 글·댓글이 통신사 IP 같은 공용 IP 때문에 막히면 AppTunnel을 켭니다. 등록은 다시 직접 눌러야 하고, 켜진 연결은 직접 끄거나 앱을 다시 켤 때까지 유지돼요. 꺼 두면 막혔을 때 'VPN 켜기' 버튼이 나와요."
                 : "iOS 17 이상에서 사용할 수 있어요")
        }
        .onAppear { tunnel.refreshState() }
    }
}
