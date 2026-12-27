import SwiftUI

// 정식·베타 업데이트 채널. DCApp(정식)과 DCAppPC(베타)에 같은 파일을 둠.
// - 정식: GitLab·GitHub의 정식 릴리즈 (UpdateChecker.fetchOfficial)
// - 베타: 저장소 beta 브랜치의 source-beta.json (AltStore 소스 형식). 릴리즈는 GitHub Pre-release(태그 beta-0.13.0-beta.1)에 올림
// 둘은 번들 ID·앱 이름이 같아서 서로 덮어 설치됨

/// "0.13.0-beta.2" + 빌드 번호 비교. 같은 숫자 버전이면 베타 < 정식, 베타끼리는 번호 → 빌드 순
nonisolated struct ChannelVersion: Comparable, Sendable {
    let core: [Int]          // 0.13.0.0 (네 자리로 맞춤. 베타 0.1.4.1처럼 넷째 자리도 버전)
    let beta: Int?           // nil = 정식
    let build: Int

    /// "0.13.0", "v0.13.0", "beta-0.13.0-beta.1", "0.13.0.2"(빌드를 따로 안 주면 네 번째 = 빌드, 주면 네 번째도 버전)
    init(_ raw: String, build: String? = nil) {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s.hasPrefix("beta-") { s.removeFirst(5) }
        if s.hasPrefix("v") { s.removeFirst() }
        let pieces = s.components(separatedBy: "-beta")
        var nums = pieces[0].split(separator: ".").map { Int($0) ?? 0 }
        let tagBuild = build == nil && nums.count > 3 ? nums[3] : 0
        if build == nil, nums.count > 3 { nums = Array(nums.prefix(3)) }
        while nums.count < 4 { nums.append(0) }
        core = Array(nums.prefix(4))
        beta = pieces.count > 1 ? (Int(pieces[1].filter(\.isNumber)) ?? 0) : nil
        self.build = build.flatMap { Int($0) } ?? tagBuild
    }

    static func < (a: ChannelVersion, b: ChannelVersion) -> Bool {
        for i in 0..<4 where a.core[i] != b.core[i] { return a.core[i] < b.core[i] }
        switch (a.beta, b.beta) {
        case let (x?, y?) where x != y: return x < y
        case (_?, nil): return true
        case (nil, _?): return false
        default: return a.build < b.build
        }
    }
}

extension UpdateChecker {
    nonisolated static let betaSourceURLs = [
        "https://gitlab.com/\(repo)/-/raw/beta/source-beta.json",
        "https://raw.githubusercontent.com/\(githubRepo)/beta/source-beta.json",
    ]

    /// 두 저장소의 source-beta.json 중 더 새 버전 (한쪽이 막혀 있으면 되는 쪽만)
    nonisolated static func fetchBeta() async -> AppRelease? {
        async let a = fetchBetaSource(betaSourceURLs[0])
        async let b = fetchBetaSource(betaSourceURLs[1])
        let found = [await a, await b].compactMap { $0 }
        return found.max { ChannelVersion($0.version, build: $0.build) < ChannelVersion($1.version, build: $1.build) }
    }

    private nonisolated static func fetchBetaSource(_ address: String) async -> AppRelease? {
        guard let url = URL(string: address) else { return nil }
        let req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        guard let res = try? await URLSession.shared.data(for: req),
              (res.1 as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return parseBetaSource(res.0)
    }

    /// apps[0].versions 중 가장 새 것. 내려받기 주소가 아직 안 채워진(https의 .ipa가 아닌) 항목은 무시
    nonisolated static func parseBetaSource(_ data: Data) -> AppRelease? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let app = (obj["apps"] as? [[String: Any]])?.first,
              let versions = app["versions"] as? [[String: Any]] else { return nil }
        let releases = versions.compactMap { v -> AppRelease? in
            guard let version = v["version"] as? String,
                  let address = v["downloadURL"] as? String,
                  let ipa = URL(string: address), ipa.scheme == "https", ipa.pathExtension.lowercased() == "ipa",
                  let page = URL(string: "https://github.com/\(githubRepo)/releases/tag/beta-\(version)") else { return nil }
            return AppRelease(version: version, name: "DCAPP \(version)",
                              notes: v["localizedDescription"] as? String ?? "",
                              pageURL: page, ipaURL: ipa, build: v["buildVersion"] as? String)
        }
        return releases.max { ChannelVersion($0.version, build: $0.build) < ChannelVersion($1.version, build: $1.build) }
    }
}

/// 다른 채널의 앱을 설치하는 시트 (정식 앱 → 베타, 베타 앱 → 정식). 설치 도구 선택은 업데이트 화면과 같은 값
struct ChannelInstallSheet: View {
    enum Target {
        case beta, official
        var title: String { self == .beta ? "베타 설치하기" : "정식 버전 설치하기" }
    }
    let target: Target

    @ObservedObject var fonts = FontStore.shared
    @ObservedObject var favorites: FavoritesStore
    @Environment(\.dismiss) private var dismiss
    @AppStorage(UpdateView.Installer.storageKey, store: Profile.defaults) private var installer: UpdateView.Installer = .feather
    @State private var release: AppRelease?
    @State private var loading = true
    @State private var message: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink {
                        BackupView().environmentObject(favorites)
                    } label: {
                        Label("먼저 백업하기", systemImage: "externaldrive")
                    }
                } footer: {
                    Text("설치하기 전에 백업 파일을 만들어 '파일'에 저장해 두는 것을 권장해요. 같은 앱으로 덮어 설치되지만, 설치 도구나 서명에 따라 데이터가 지워질 수 있어요.")
                }
                Section {
                    if loading {
                        HStack { Text("확인하는 중…"); Spacer(); ProgressView() }
                    } else if let release {
                        LabeledContent("버전", value: release.build.map { "\(release.version) (\($0))" } ?? release.version)
                        Picker("바로 설치에 쓸 앱", selection: $installer) {
                            ForEach(UpdateView.Installer.allCases, id: \.self) { Text($0.name).tag($0) }
                        }
                        if let ipa = release.ipaURL, let url = installer.installURL(for: ipa) {
                            Button("\(installer.name)로 바로 설치") { open(url) }
                        }
                        Button("다운로드") { open(release.ipaURL ?? release.pageURL) }
                        Button("릴리스 노트 보기") { open(release.pageURL) }
                    } else {
                        Text(target == .beta ? "아직 받을 수 있는 베타 버전이 없거나 확인하지 못했어요." : "정식 버전을 확인하지 못했어요.")
                            .foregroundStyle(.secondary)
                        Button("다시 확인") { Task { await load() } }
                    }
                }
                if let message {
                    Section { Text(message).font(fonts.styleFont(.callout)).foregroundStyle(.secondary) }
                }
            }
            .navigationTitle(target.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("닫기") { dismiss() } }
            }
            .task { await load() }
        }
    }

    private func load() async {
        loading = true
        release = target == .beta ? await UpdateChecker.fetchBeta() : await UpdateChecker.fetchOfficial()
        loading = false
    }

    private func open(_ url: URL) {
        Task {
            if !(await UIApplication.shared.open(url)) {
                message = "열지 못했어요. 설치 도구가 설치돼 있는지 확인해 주세요."
            }
        }
    }
}
