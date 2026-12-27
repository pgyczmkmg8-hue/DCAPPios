import SwiftUI
import Combine
import LocalAuthentication
import Security

/// 앱 잠금(Face ID / Touch ID / 기기 암호) + 앱 전환 화면에서 가리기
/// 시트(설정 창 등)까지 덮어야 해서, SwiftUI 화면 위가 아니라 별도의 최상단 창(UIWindow)에 가림막을 띄움
@MainActor
final class AppLock: ObservableObject {
    static let shared = AppLock()
    static let lockKey = "appLockEnabled"     // 생체인식 잠금
    static let blurKey = "privacyBlur"        // 앱 전환 화면에서 가리기
    static let graceKey = "appLockGraceMinutes"   // 다른 앱에 갔다 와도 이 시간(분) 안이면 다시 묻지 않음 (0 = 바로 잠금)
    static var graceMinutes: Int { Profile.defaults.integer(forKey: graceKey) }
    /// 백그라운드로 간 시각 (유예 시간 계산용)
    private var leftAt: Date?

    @Published private(set) var locked: Bool
    /// 가림막 바탕으로 쓸, 앱 화면을 찍어 흐리게 만든 그림
    @Published private(set) var blurredSnapshot: UIImage?
    private var authenticating = false
    /// 마지막 잠금 해제 시도가 실패(취소 포함)한 시각 — 인증 창이 닫히며 생기는 '활성화' 알림으로 바로 다시 묻지 않게 쉬는 시간
    private var lastFailAt: Date?
    /// 기기 암호 전용 인증(evaluateAccessControl) 동안 살려 두는 컨텍스트
    private var accessContext: LAContext?
    private var window: UIWindow?
    /// 가림막이 떠 있는 동안만 도는 안전장치: 앱이 실제로 활성이고 잠겨 있지 않은데 가림막이 남아 있으면 걷어냄
    private var watchdog: Task<Void, Never>?
    private var phase: ScenePhase = .active

    static var lockEnabled: Bool { Profile.defaults.bool(forKey: lockKey) }
    static var blurEnabled: Bool { Profile.defaults.bool(forKey: blurKey) }

    private var cancellables = Set<AnyCancellable>()

    private init() {
        locked = Self.lockEnabled          // 앱을 처음 켤 때도 잠긴 상태로 시작
        // SwiftUI의 scenePhase는 돌아온 뒤 한참(1초 가까이) 늦게 바뀌어서 가림막이 오래 남음
        // → iOS가 바로 보내는 '앞으로 옴 / 활성화' 알림에서 먼저 걷어냄 (잠금은 그대로 유지)
        NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)
            .merge(with: NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor in self?.returnedToForeground() }
            }
            .store(in: &cancellables)
        // 활성에서 벗어나는 순간(멀티태스킹 화면으로 가기 시작할 때) 바로 가림 — scenePhase 변화보다 빠름
        NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.phase = .inactive
                    self.updateOverlay()
                }
            }
            .store(in: &cancellables)
    }

    /// 알림으로 먼저 걷어낸 시각 — 그 직후 늦게 오는 scenePhase '.inactive'로 다시 가리지 않게
    private var foregroundAt: Date?

    private func returnedToForeground() {
        // 멀티태스킹 화면에서 카드를 끌 때도 '앞으로 옴' 알림이 먼저 올 수 있음 → 앱이 정말 활성 상태일 때만 가림막을 걷음
        guard UIApplication.shared.applicationState == .active else { return }
        guard phase != .active else { return }
        foregroundAt = Date()
        phase = .active
        applyGrace()
        updateOverlay()
        Task { await autoUnlock() }
    }

    /// 실제 앱 상태가 활성인데 phase가 '비활성'에 걸려 가림막이 남는 경우를 풀어 줌
    /// (잠금 해제 인증 창이 떴다 사라질 때 scenePhase는 안 바뀌어서, willResignActive로 둔 phase가 그대로 남던 문제)
    private func syncWithApplicationState() {
        guard UIApplication.shared.applicationState == .active else { return }
        if phase != .active { phase = .active; foregroundAt = Date() }
        updateOverlay()
    }

    private func resyncSoon() {
        syncWithApplicationState()
        Task { @MainActor in
            for ms in [250, 700, 1500] {
                try? await Task.sleep(for: .milliseconds(ms))
                syncWithApplicationState()
            }
        }
    }

    /// 기기에서 쓰는 인증 이름 (설정 화면 표시용)
    static var biometryName: String {
        let ctx = LAContext()
        _ = ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch ctx.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return "기기 암호"
        }
    }

    // MARK: - 앱 상태 변화

    /// 앱을 켰을 때
    func startup() async {
        CoverStore.shared.preload()
        updateOverlay()
        await autoUnlock()
    }

    func scenePhaseChanged(_ p: ScenePhase) {
        if p == .inactive, let t = foregroundAt, Date().timeIntervalSince(t) < 2 { return }   // 돌아오는 중에 늦게 온 값
        if p == .background { foregroundAt = nil }
        phase = p
        if p == .background, Self.lockEnabled {
            if Self.graceMinutes > 0 { if leftAt == nil { leftAt = Date() } } else { locked = true }
        }
        if p == .active { applyGrace() }
        updateOverlay()
        if p == .active { Task { await autoUnlock() } }
    }

    /// 돌아왔을 때: 유예 시간을 넘겼으면 잠그고, 안 넘겼으면 그대로 연 채로 둠
    private func applyGrace() {
        guard let t = leftAt else { return }
        leftAt = nil
        if Self.lockEnabled, Date().timeIntervalSince(t) >= Double(Self.graceMinutes) * 60 { locked = true }
    }

    // MARK: - 잠금 해제

    /// 앱을 켜거나 돌아왔을 때 자동으로 묻는 잠금 해제 (방금 실패했으면 잠깐 쉬어서 인증 창이 바로 다시 뜨지 않게)
    private func autoUnlock() async {
        if let t = lastFailAt, Date().timeIntervalSince(t) < 2 { return }
        await unlock()
    }

    /// 잠금 해제. 생체인식 → (취소·실패·사용 불가면) 기기 암호 입력. passcodeOnly면 생체인식 없이 암호 입력부터
    /// 암호 입력도 취소하면 잠긴 채로 둠 (다시 묻는 것은 가림막의 버튼으로만)
    func unlock(passcodeOnly: Bool = false) async {
        guard locked, !authenticating else { return }
        guard Self.lockEnabled else { locked = false; updateOverlay(); return }
        // 기기에 암호가 없으면 잠글 수 없음 → 그냥 열어 줌
        guard LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else {
            locked = false
            updateOverlay()
            resyncSoon()
            return
        }
        authenticating = true
        defer { authenticating = false }
        if await authenticate(passcodeOnly: passcodeOnly) {
            lastFailAt = nil
            locked = false
            updateOverlay()
            resyncSoon()      // 인증 창이 사라진 뒤 상태가 늦게 바뀌어도 가림막이 남지 않게
        } else {
            lastFailAt = Date()
        }
    }

    /// 실제 인증 단계. 성공하면 true
    /// 생체인식 장치: 1단계 생체인식 → 취소·실패·사용 불가면 기기 암호 전용 인증. passcodeOnly면 1단계 없이 기기 암호 전용
    /// 생체인식이 없는 기기: 기존처럼 .deviceOwnerAuthentication 하나 (곧바로 암호를 묻는 정책)
    private func authenticate(passcodeOnly: Bool) async -> Bool {
        guard Self.hasBiometry else { return await authenticateDeviceOwner() }
        if !passcodeOnly {
            let bio = LAContext()
            bio.localizedFallbackTitle = "암호 입력"
            bio.localizedCancelTitle = "암호로 열기"
            do {
                return try await bio.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: " ")
            } catch {
                // 취소·'암호 입력' 선택·생체인식 잠김·사용 불가·인식 실패 → 생체인식 화면 없이 기기 암호만 묻기
                // 그 밖(시스템 취소·앱 취소 등)은 멈춤 (돌아오면 다시 묻는다)
                guard let code = (error as? LAError)?.code,
                      [LAError.Code.userCancel, .userFallback, .biometryLockout, .biometryNotAvailable,
                       .biometryNotEnrolled, .authenticationFailed].contains(code) else { return false }
            }
        }
        return await authenticatePasscodeOnly()
    }

    /// 기기 암호만 묻는 인증: 접근 제어(.devicePasscode)로 평가하면 생체인식 화면 없이 암호 입력 화면만 뜸 (실기기 확인 필요)
    /// 암호 입력을 취소하거나 실패하면 false (다시 묻지 않음). 접근 제어를 만들 수 없거나 그 밖의 오류면 .deviceOwnerAuthentication으로 한 번 시도
    private func authenticatePasscodeOnly() async -> Bool {
        var cfErr: Unmanaged<CFError>?
        guard let ac = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
                                                       .devicePasscode, &cfErr) else {
            return await authenticateDeviceOwner()
        }
        // 암호 입력 창이 떠 있는 동안 컨텍스트가 해제되지 않도록 속성에 잡아 둠 (응답 뒤 비움)
        let ctx = LAContext()
        accessContext = ctx
        defer { accessContext = nil }
        let outcome: (ok: Bool, code: LAError.Code?) = await withCheckedContinuation { cont in
            ctx.evaluateAccessControl(ac, operation: .useItem, localizedReason: " ") { ok, err in
                cont.resume(returning: (ok, (err as? LAError)?.code))
            }
        }
        if outcome.ok { return true }
        switch outcome.code {
        case .userCancel?, .systemCancel?, .appCancel?, .authenticationFailed?:
            // 취소·인증 실패(암호 오입력)는 멈춤. 여기서 폴백하면 Touch ID가 다시 뜸
            return false
        default:
            return await authenticateDeviceOwner()
        }
    }

    /// .deviceOwnerAuthentication (생체인식이 있으면 생체인식을 먼저 묻는 정책) — 생체인식이 없는 기기나 폴백용
    private func authenticateDeviceOwner() async -> Bool {
        let ctx = LAContext()
        ctx.localizedFallbackTitle = "암호 입력"
        return (try? await ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: " ")) ?? false
    }

    /// 생체인식(Face ID·Touch ID·Optic ID) 장치인지
    static var hasBiometry: Bool {
        let ctx = LAContext()
        _ = ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        return ctx.biometryType != .none
    }

    /// 설정에서 잠금을 켤 때 한 번 인증해서 확인 (실패하면 켜지 않음)
    static func verifyForEnabling() async -> Bool {
        let ctx = LAContext()
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { return false }
        return (try? await ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "앱 잠금을 켜요")) ?? false
    }

    // MARK: - 가림막 창

    /// 잠겨 있거나, '가리기'가 켜진 채 앱이 비활성(전환 화면 등)이면 가림막 표시
    func updateOverlay() {
        let show = locked || (Self.blurEnabled && (phase != .active || UIApplication.shared.applicationState != .active))
        if show { presentOverlay() } else { dismissOverlay() }
    }

    private func presentOverlay() {
        guard window == nil,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        // '흐리게' 바탕이면 가림막을 띄우기 전에 앱 화면을 찍어 흐리게 만들어 둠 (창을 만들기 전이라 가림막이 찍히지 않음)
        let kind: CoverKind = locked ? .lock : .switcher
        let st = CoverStore.shared.style(kind)
        blurredSnapshot = st.background == .blur ? Self.makeBlurredSnapshot(scene: scene, level: st.blurLevel) : nil
        let w = UIWindow(windowScene: scene)
        w.windowLevel = .alert + 1
        let host = LightStatusBarHost(rootView: PrivacyOverlay())
        host.view.backgroundColor = .clear
        w.rootViewController = host
        w.isHidden = false
        window = w
        startWatchdog()
    }

    /// 앱 화면을 작게 찍어(속도) 흐리게 만든 그림 — 흐림 단계가 클수록 더 흐리게
    private static func makeBlurredSnapshot(scene: UIWindowScene, level: Int) -> UIImage? {
        guard let win = scene.windows.first(where: { $0.isKeyWindow && !$0.isHidden }) ?? scene.windows.first else { return nil }
        let size = win.bounds.size
        guard size.width > 0, size.height > 0 else { return nil }
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 0.3
        fmt.opaque = true
        let small = UIGraphicsImageRenderer(size: size, format: fmt).image { _ in
            win.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: false)
        }
        guard let ci = CIImage(image: small) else { return small }
        let sigma = 2.0 + Double(min(max(level, 0), 4)) * 2.5
        let out = ci.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: ci.extent)
        guard let cg = CIContext().createCGImage(out, from: ci.extent) else { return small }
        return UIImage(cgImage: cg)
    }

    private func startWatchdog() {
        watchdog?.cancel()
        watchdog = Task { @MainActor [weak self] in
            // 알림이 하나라도 빠지거나 순서가 꼬여 가림막이 남는 경우(간헐적)를 0.4초마다 실제 앱 상태로 바로잡음
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(400))
                guard let self, self.window != nil else { return }
                self.syncWithApplicationState()
            }
        }
    }

    private func dismissOverlay() {
        watchdog?.cancel()
        watchdog = nil
        blurredSnapshot = nil
        guard let w = window else { return }
        w.isHidden = true
        window = nil
        // 가림막 창이 사라진 뒤 상태바(시계·배터리) 색을 앱 화면 기준(남색 상단바 → 흰색)으로 다시 계산하게
        refreshStatusBar(in: w.windowScene)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            self.refreshStatusBar(in: w.windowScene)
        }
    }

    private func refreshStatusBar(in scene: UIWindowScene?) {
        for win in scene?.windows ?? [] where !win.isHidden {
            var vc = win.rootViewController
            while let p = vc?.presentedViewController { vc = p }
            vc?.setNeedsStatusBarAppearanceUpdate()
            win.rootViewController?.setNeedsStatusBarAppearanceUpdate()
        }
    }
}

/// 가림막 창: 남색 바탕이라 상태바는 흰색 (기본값이면 검은 글씨가 되고, 창이 사라진 뒤에도 남는 경우가 있음)
private final class LightStatusBarHost<Content: View>: UIHostingController<Content> {
    override var preferredStatusBarStyle: UIStatusBarStyle { StatusBarStyler.style(for: traitCollection) }
}

/// 가림막: 설정에서 꾸민 모양(바탕·가운데 표시) + (잠겨 있으면) 잠금 해제 버튼
struct PrivacyOverlay: View {
    @ObservedObject private var lock = AppLock.shared
    @ObservedObject private var cover = CoverStore.shared

    var body: some View {
        let kind: CoverKind = lock.locked ? .lock : .switcher
        let style = cover.style(kind)
        let bg = CoverBackgroundView(style: style, image: cover.image(kind), blurredSnapshot: lock.blurredSnapshot)
        ZStack {
            bg
            VStack(spacing: 16) {
                CoverCenterView(style: style, locked: lock.locked, color: bg.foreground)
                if lock.locked {
                    Button {
                        Task { await lock.unlock() }
                    } label: {
                        Label("\(AppLock.biometryName)로 잠금 해제", systemImage: "faceid")
                            .padding(.horizontal, 18)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(DCTheme.navy)
                    if AppLock.hasBiometry {
                        Button {
                            Task { await lock.unlock(passcodeOnly: true) }
                        } label: {
                            Label("기기 암호로 열기", systemImage: "lock.open")
                                .padding(.horizontal, 18)
                                .padding(.vertical, 10)
                        }
                        .buttonStyle(.bordered)
                        .tint(DCTheme.navy)
                    }
                }
            }
            // 바탕처럼 안전 영역까지 써서 가운데 표시가 화면 정가운데에 오게 (듀오 옆 세로 줄 때문에 왼쪽으로 치우쳤음)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea()
        }
    }
}


/// 앱 화면 안쪽에 까는 불투명 가림막 — 잠금이 켜진 채 앱을 켜면 첫 화면이 그려질 때부터 내용을 가림
/// (최상단 가림막 창은 화면이 한 번 그려진 뒤에야 띄울 수 있어서, 그 사이 잠깐 내용이 보이던 문제 해결)
struct LockCover: View {
    @ObservedObject private var lock = AppLock.shared
    @ObservedObject private var cover = CoverStore.shared

    var body: some View {
        if lock.locked {
            let style = cover.style(.lock)
            // 흐리게 바탕은 뒤에 비칠 앱 화면이 없으므로(불투명 가림막) 기본 남색으로
            let shown: CoverStyle = {
                var s = style
                if s.background == .blur { s.background = .color; s.colorHex = "3B4890" }
                return s
            }()
            let bg = CoverBackgroundView(style: shown, image: cover.image(.lock))
            ZStack {
                bg
                CoverCenterView(style: shown, locked: true, color: bg.foreground)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .ignoresSafeArea()      // 가림막과 같은 자리(화면 정가운데)에
            }
            .transition(.opacity)
        }
    }
}
