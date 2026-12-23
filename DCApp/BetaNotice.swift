import SwiftUI

/// 0.13.0 처음 실행 때 한 번만 보여 주는 베타 안내 (튜토리얼·업데이트 알림이 끝난 뒤)
struct BetaNoticeCard: View {
    static let seenKey = "betaNoticeSeen-0.13.0"
    /// 0.13.0에서 아직 안 봤을 때만
    static var shouldShow: Bool {
        UpdateChecker.currentVersion == "0.13.0" && !Profile.defaults.bool(forKey: seenKey)
    }
    static func markSeen() { Profile.defaults.set(true, forKey: seenKey) }

    @ObservedObject var fonts = FontStore.shared
    let onBackup: () -> Void
    let onInstall: () -> Void
    let onClose: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea()
            VStack(spacing: 12) {
                Text("베타 버전 안내")
                    .font(fonts.styleFont(.headline))
                ScrollView {
                    Text("""
                    '너무 많은 요청'(429) 제한을 피하는 방법으로 디시 PC 웹을 쓰는 베타를 시험하고 있어요.

                    알려진 제약
                    • PC 페이지를 바꿔 보여 주는 방식이라 화면이 다르거나 깨질 수 있어요
                    • 429가 항상 안 생기는 것은 아니에요

                    베타는 지금 앱에 덮어 설치돼요. 설치 전에 백업해 두는 것을 권장해요. 설정 맨 위 '베타 설치하기'에서 언제든 받을 수 있어요.
                    """)
                    .font(fonts.styleFont(.footnote))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 220)
                VStack(spacing: 8) {
                    button("백업하기", action: onBackup)
                    button("베타 설치", action: onInstall)
                    button("닫기", action: onClose)
                }
            }
            .padding(16)
            .frame(width: 280)
            .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .shadow(radius: 12)
        }
    }

    private func button(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(fonts.styleFont(.subheadline, weight: .semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

/// 베타 안내 팝업과 그 버튼이 여는 화면. 화면 맨 위 뷰에 붙임
struct BetaNoticeModifier: ViewModifier {
    /// 첫 실행 흐름(튜토리얼·업데이트 알림·아이콘 고르기 등)이 아직 진행 중인지
    let busy: Bool
    @EnvironmentObject private var favorites: FavoritesStore
    @State private var showCard = false
    @State private var showBackup = false
    @State private var showInstall = false

    /// Task 안에서 그때그때의 `busy`를 읽으려고 담아 둠 (Task가 잡은 값은 시작할 때의 복사본)
    @State private var latestBusy = BusyBox()
    private final class BusyBox { var value = true }

    func body(content: Content) -> some View {
        latestBusy.value = busy
        return content
            .overlay {
                if showCard {
                    BetaNoticeCard(
                        onBackup: { showBackup = true },
                        onInstall: { close(); showInstall = true },
                        onClose: close)
                }
            }
            .sheet(isPresented: $showBackup) {
                NavigationStack {
                    BackupView()
                        .environmentObject(favorites)
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) { Button("닫기") { showBackup = false } }
                        }
                }
            }
            .sheet(isPresented: $showInstall) {
                ChannelInstallSheet(target: .beta, favorites: favorites)
            }
            .task {
                guard BetaNoticeCard.shouldShow else { return }
                // 앞의 창들이 닫히고 1.5초 동안 조용하면 보여 줌
                var quiet = 0
                while quiet < 3 {
                    try? await Task.sleep(for: .milliseconds(500))
                    if Task.isCancelled { return }
                    quiet = latestBusy.value ? 0 : quiet + 1
                }
                showCard = true
            }
    }

    private func close() {
        BetaNoticeCard.markSeen()
        showCard = false
    }
}
