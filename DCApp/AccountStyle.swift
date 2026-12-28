import SwiftUI
import PhotosUI
import Combine

/// 계정마다 컨트롤바 '계정' 버튼 등에 보일 색 또는 사진. 정하지 않으면 테마 색 + 사람 아이콘
@MainActor
final class AccountStyleStore: ObservableObject {
    static let shared = AccountStyleStore()
    nonisolated static let key = "accountStyles"
    static let presets = ["E5484D", "F76B15", "F5B300", "30A46C", "12A594", "0090FF", "6E56CF", "D6409F", "8D6E63", "60646C"]
    nonisolated static let iconPixels = 192

    struct Style: Equatable {
        var color: String?
        var image: String?      // AccountIcons 안 파일 이름
    }

    @Published private(set) var styles: [String: Style] = [:]
    /// 바뀔 때마다 늘어남 (버튼·메뉴를 다시 그리게)
    @Published private(set) var revision = 0
    private var images: [String: UIImage] = [:]

    let folder: URL = {
        let d = Profile.supportDir.appendingPathComponent("AccountIcons", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    private init() { load() }

    func load() {
        let raw = Profile.defaults.dictionary(forKey: Self.key) as? [String: [String: String]] ?? [:]
        styles = raw.compactMapValues { v in
            let s = Style(color: v["color"], image: v["image"].flatMap(BackupManager.safeFileName))
            return s == Style() ? nil : s
        }
        images = [:]
        revision += 1
    }

    private func save() {
        let raw = styles.mapValues { s -> [String: String] in
            var d: [String: String] = [:]
            d["color"] = s.color
            d["image"] = s.image
            return d
        }
        Profile.defaults.set(raw, forKey: Self.key)
        images = [:]
        revision += 1
        removeUnused()
    }

    private func removeUnused() {
        let used = Set(styles.values.compactMap(\.image))
        for f in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where !used.contains(f) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(f))
        }
    }

    func style(for id: String?) -> Style? { id.flatMap { styles[$0] } }

    func color(for id: String?) -> Color? {
        style(for: id)?.color.flatMap(DCTheme.color(fromHex:)).map { Color(uiColor: $0) }
    }

    func image(for id: String?) -> UIImage? {
        guard let id, let name = styles[id]?.image else { return nil }
        if let cached = images[id] { return cached }
        let img = UIImage(contentsOfFile: folder.appendingPathComponent(name).path)
        images[id] = img
        return img
    }

    func setColor(_ hex: String?, for id: String) {
        styles[id] = hex.flatMap(DCTheme.normalizedHex).map { Style(color: $0) }
        save()
    }

    /// 가운데를 정사각형으로 잘라 작게 저장. 읽을 수 없는 사진이면 false
    @discardableResult
    func setImage(_ data: Data, for id: String) -> Bool {
        guard let jpg = Self.squareJPEG(data) else { return false }
        let name = UUID().uuidString + ".jpg"
        guard (try? jpg.write(to: folder.appendingPathComponent(name), options: .atomic)) != nil else { return false }
        styles[id] = Style(image: name)
        save()
        return true
    }

    nonisolated static func squareJPEG(_ data: Data) -> Data? {
        guard let src = UIImage(data: data), src.size.width > 0, src.size.height > 0 else { return nil }
        let side = CGFloat(iconPixels)
        let scale = max(side / src.size.width, side / src.size.height)
        let size = CGSize(width: src.size.width * scale, height: src.size.height * scale)
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        fmt.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: fmt).image { c in
            UIColor.white.setFill()
            c.fill(CGRect(x: 0, y: 0, width: side, height: side))
            src.draw(in: CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2, width: size.width, height: size.height))
        }.jpegData(compressionQuality: 0.85)
    }

    func remove(_ id: String) {
        guard styles[id] != nil else { return }
        styles[id] = nil
        save()
    }

    /// 백업 복원: 사진 파일을 먼저 쓰고 설정을 바꿈
    func restore(_ raw: [String: [String: String]], files: [String: Data]) {
        for (name, data) in files {
            guard let safe = BackupManager.safeFileName(name) else { continue }
            try? data.write(to: folder.appendingPathComponent(safe), options: .atomic)
        }
        Profile.defaults.set(raw, forKey: Self.key)
        load()
        removeUnused()
    }

    /// 메뉴 항목의 아이콘 (메뉴는 색을 입히지 않으므로 미리 색·모양을 넣은 그림으로)
    func menuImage(for id: String, fallback: String = "person.crop.circle") -> Image {
        let side: CGFloat = 22
        if let img = image(for: id) {
            let r = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
                UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: side, height: side)).addClip()
                img.draw(in: CGRect(x: 0, y: 0, width: side, height: side))
            }
            return Image(uiImage: r.withRenderingMode(.alwaysOriginal)).renderingMode(.original)
        }
        if let hex = styles[id]?.color, let c = DCTheme.color(fromHex: hex),
           let sym = UIImage(systemName: "person.crop.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: side * 0.85))?
            .withTintColor(c, renderingMode: .alwaysOriginal) {
            // 심볼 그대로 넘기면 메뉴가 글자색을 다시 입힘 → 색이 든 그림으로 구움
            let r = UIGraphicsImageRenderer(size: sym.size).image { _ in sym.draw(at: .zero) }
            return Image(uiImage: r.withRenderingMode(.alwaysOriginal)).renderingMode(.original)
        }
        return Image(systemName: fallback)
    }
}

/// 계정 아이콘: 사진이 있으면 원형 사진, 없으면 사람 아이콘 (색은 바깥에서 정한 것 또는 계정 색)
struct AccountIcon: View {
    let id: String?
    var symbol: String
    var size: CGFloat
    var fallbackColor: Color?
    @ObservedObject private var store = AccountStyleStore.shared

    var body: some View {
        if let img = store.image(for: id) {
            Image(uiImage: img).resizable().scaledToFill()
                .frame(width: size + 2, height: size + 2)
                .clipShape(Circle())
        } else if let c = store.color(for: id) ?? fallbackColor {
            Image(systemName: symbol).font(.system(size: size, weight: .medium)).foregroundStyle(c)
        } else {
            Image(systemName: symbol).font(.system(size: size, weight: .medium))
        }
    }
}

/// 설정 → 계정 → 계정 옆 붓 버튼
struct AccountStyleEditor: View {
    let accountID: String
    @ObservedObject private var store = AccountStyleStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var photo: PhotosPickerItem?
    @State private var custom: Color = .blue
    @State private var failed = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Spacer()
                        VStack(spacing: 6) {
                            AccountIcon(id: accountID, symbol: "person.crop.circle.fill", size: 56, fallbackColor: DCTheme.accent)
                            Text(accountID).font(.headline)
                        }
                        Spacer()
                    }
                }
                Section("색") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 5), spacing: 12) {
                        ForEach(AccountStyleStore.presets, id: \.self) { hex in
                            Button { store.setColor(hex, for: accountID) } label: {
                                Circle().fill(Color(uiColor: DCTheme.color(fromHex: hex) ?? .gray))
                                    .frame(width: 32, height: 32)
                                    .overlay { if store.styles[accountID]?.color == hex { Image(systemName: "checkmark").font(.subheadline.bold()).foregroundStyle(.white) } }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("색 \(hex)")
                        }
                    }
                    .padding(.vertical, 4)
                    ColorPicker("직접 고르기", selection: $custom, supportsOpacity: false)
                        .onChangeCompat(of: custom) { _, c in
                            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                            guard UIColor(c).getRed(&r, green: &g, blue: &b, alpha: &a) else { return }
                            func v(_ x: CGFloat) -> Int { Int((min(max(x, 0), 1) * 255).rounded()) }
                            store.setColor(String(format: "%02X%02X%02X", v(r), v(g), v(b)), for: accountID)
                        }
                }
                Section {
                    PhotosPicker(selection: $photo, matching: .images) {
                        Label("사진 고르기", systemImage: "photo")
                    }
                    Button("기본으로 되돌리기", role: .destructive) { store.remove(accountID) }
                        .disabled(store.styles[accountID] == nil)
                } footer: {
                    Text("사진은 가운데를 동그랗게 잘라 이 기기에 작게 저장해요. 이 색·사진은 지금 로그인한 계정의 '계정' 버튼과 계정 목록에 보여요.")
                }
            }
            .navigationTitle("계정 꾸미기")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("완료") { dismiss() } } }
            .alert("사진을 불러오지 못했어요", isPresented: $failed) { Button("확인", role: .cancel) {} }
            .onChangeCompat(of: photo) { _, item in
                guard let item else { return }
                Task {
                    let data = try? await item.loadTransferable(type: Data.self)
                    if data == nil || !store.setImage(data!, for: accountID) { failed = true }
                    photo = nil
                }
            }
        }
    }
}
