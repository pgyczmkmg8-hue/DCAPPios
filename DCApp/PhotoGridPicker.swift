import SwiftUI
import Photos
import PhotosUI
import AVFoundation
import Combine

// MARK: - 앱 글쓰기 사진·동영상 고르기 (앱 전용)
// iOS 선택기는 사진 앱을 잠가 두면 열 때마다 Face ID를 요구하므로 PhotoKit으로 직접 보여 줌
// iOS 기본 사진 선택기는 쓸고 지나가면 여러 장이 한꺼번에 선택돼서 불편 → 한 장씩 눌러서만 고르는 격자 화면
// 고른 순서대로 번호가 붙고, 그 순서대로 글에 들어감

/// 앨범 하나 (최근 항목 / 즐겨찾는 항목 / 스크린샷 / 내가 만든 앨범)
struct PhotoAlbum: Identifiable, Hashable {
    let id: String
    let title: String
    let collection: PHAssetCollection?
}

@MainActor
final class PhotoGridModel: NSObject, ObservableObject, PHPhotoLibraryChangeObserver {
    @Published var status: PHAuthorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @Published var assets: PHFetchResult<PHAsset> = PHFetchResult()
    @Published var albums: [PhotoAlbum] = []
    @Published var album: PhotoAlbum?
    let cache = PHCachingImageManager()
    var videos = false

    var canRead: Bool { status == .authorized || status == .limited }

    func start() async {
        if status == .notDetermined {
            status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        guard canRead else { return }
        PHPhotoLibrary.shared().register(self)
        reload()            // 사진부터 바로 보여 주고
        loadAlbums()        // 앨범 목록은 뒤에서 (사진이 많으면 오래 걸려 시트가 늦게 뜨던 부분)
    }

    func stop() {
        PHPhotoLibrary.shared().unregisterChangeObserver(self)
        cache.stopCachingImagesForAllAssets()
    }

    /// 가림(Hidden) 항목은 넣지 않음 (includeHiddenAssets 기본값 false, 가림 앨범도 목록에 없음)
    nonisolated private static func options(videos: Bool) -> PHFetchOptions {
        let o = PHFetchOptions()
        o.predicate = NSPredicate(format: "mediaType == %d", (videos ? PHAssetMediaType.video : .image).rawValue)
        o.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        return o
    }

    /// 앨범 목록 만들기 (앨범마다 사진 수를 세서 오래 걸릴 수 있어 화면을 막지 않게 뒤에서)
    private func loadAlbums() {
        let videos = videos
        Task.detached(priority: .userInitiated) {
            let list = Self.buildAlbums(videos: videos)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.albums = list
                if self.album == nil || !list.contains(where: { $0.id == self.album?.id }) { self.album = list.first }
            }
        }
    }

    nonisolated private static func buildAlbums(videos: Bool) -> [PhotoAlbum] {
        let options = options(videos: videos)
        var list = [PhotoAlbum(id: "all", title: "최근 항목", collection: nil)]
        for sub in [PHAssetCollectionSubtype.smartAlbumFavorites, .smartAlbumScreenshots, .smartAlbumSelfPortraits] {
            if let c = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: sub, options: nil).firstObject,
               PHAsset.fetchAssets(in: c, options: options).count > 0 {
                list.append(PhotoAlbum(id: c.localIdentifier, title: c.localizedTitle ?? "앨범", collection: c))
            }
        }
        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil).enumerateObjects { c, _, _ in
            if PHAsset.fetchAssets(in: c, options: options).count > 0 {
                list.append(PhotoAlbum(id: c.localIdentifier, title: c.localizedTitle ?? "앨범", collection: c))
            }
        }
        return list
    }

    func reload() {
        if let c = album?.collection {
            assets = PHAsset.fetchAssets(in: c, options: Self.options(videos: videos))
        } else {
            assets = PHAsset.fetchAssets(with: Self.options(videos: videos))
        }
    }

    nonisolated func photoLibraryDidChange(_ changeInstance: PHChange) {
        Task { @MainActor in
            self.status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            self.loadAlbums()
            self.reload()
        }
    }
}

struct PhotoGridPicker: View {
    @ObservedObject var fonts = FontStore.shared
    let maxCount: Int
    /// 동영상 고르기 (한 개만, 다른 것을 누르면 바뀜)
    var videos = false
    /// 고른 사진 (고른 순서대로)
    let onPick: ([PHAsset]) -> Void
    /// 카메라로 찍은 사진 (찍는 즉시 글에 넣음 — 이 창은 그대로 열려 있음). nil이면 촬영 칸 없음
    var onCapture: ((UIImage) -> Void)? = nil
    /// 사진 접근이 막혀 있을 때 iOS 기본 선택기로
    let onUseSystemPicker: () -> Void

    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = PhotoGridModel()
    @State private var selected: [String] = []        // localIdentifier, 고른 순서
    @State private var picked: [String: PHAsset] = [:]
    @State private var limitNotice = false
    @State private var showCamera = false
    @State private var cameraNotice = false
    private let cameraAvailable = UIImagePickerController.isSourceTypeAvailable(.camera)

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 2), count: 4)

    var body: some View {
        // 시스템 내비게이션 바는 스크롤하면 사라져서(듀오에서 추가 버튼을 못 누름) 위쪽에 고정된 머리글을 직접 둠
        VStack(spacing: 0) {
            header
            Divider()
            content
        }
        .sheetUnderBlueBar()
        .task { model.videos = videos; await model.start() }
        .onDisappear { model.stop() }
        .onChangeCompat(of: model.album) { _, _ in model.reload() }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { img in
                onCapture?(img)
                withAnimation { cameraNotice = true }
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    withAnimation { cameraNotice = false }
                }
            }
            .ignoresSafeArea()
        }
    }

    /// 격자 맨 앞에 고정된 카메라 버튼
    private var cameraCell: some View {
        Color(uiColor: .secondarySystemBackground)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                VStack(spacing: 6) {
                    Image(systemName: "camera.fill").font(.system(size: 28))
                    Text("촬영").font(fonts.styleFont(.caption, weight: .semibold))
                }
                .foregroundStyle(.primary)
            }
            .contentShape(Rectangle())
            .onTapGesture { showCamera = true }
            .accessibilityLabel("카메라로 사진 찍기")
            .accessibilityAddTraits(.isButton)
    }

    private var header: some View {
        HStack {
            Button("취소") { dismiss() }
                .font(fonts.styleFont(.title3))
                .frame(minWidth: 70, minHeight: 44, alignment: .leading)
            Spacer(minLength: 8)
            albumMenu
            Spacer(minLength: 8)
            Button(selected.isEmpty ? "추가" : "추가 (\(selected.count))") {
                let list = selected.compactMap { picked[$0] }
                dismiss()
                onPick(list)
            }
            .font(fonts.styleFont(.title3, weight: .semibold))
            .disabled(selected.isEmpty)
            .frame(minWidth: 70, minHeight: 44, alignment: .trailing)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .padding(.top, BrowserView.isDuoLikeScreen ? 36 : 0)   // 듀오: 시트 위쪽에 시계·배터리가 가로로 올라오므로 취소·추가를 그 아래로
        .background(Color(uiColor: .dcPage))
    }

    @ViewBuilder private var content: some View {
        switch model.status {
        case .authorized, .limited:
            VStack(spacing: 0) {
                if model.status == .limited { limitedBar }
                grid
                if cameraNotice {
                    Text("찍은 사진을 글에 넣었어요")
                        .font(fonts.styleFont(.footnote))
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity)
                        .background(.thinMaterial)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if limitNotice {
                    Text("사진은 \(maxCount)장까지 고를 수 있어요")
                        .font(fonts.styleFont(.footnote))
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity)
                        .background(.thinMaterial)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        case .notDetermined:
            ProgressView()
        default:
            EmptyStateView {
                Label(videos ? "동영상에 접근할 수 없어요" : "사진에 접근할 수 없어요", systemImage: "photo.on.rectangle")
            } description: {
                Text("설정에서 사진 접근을 허용하거나, iOS 기본 선택기로 골라 주세요.")
            } actions: {
                Button("설정 열기") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
                Button("기본 선택기로 고르기") {
                    dismiss()
                    onUseSystemPicker()
                }
            }
        }
    }

    private var albumMenu: some View {
        Menu {
            Picker("앨범", selection: $model.album) {
                ForEach(model.albums) { Text($0.title).tag(Optional($0)) }
            }
        } label: {
            HStack(spacing: 4) {
                Text(model.album?.title ?? "사진").font(fonts.styleFont(.title3, weight: .semibold))
                Image(systemName: "chevron.down").font(.subheadline.weight(.semibold))
            }
            .foregroundStyle(.primary)
        }
        .disabled(model.albums.count < 2)
    }

    private var limitedBar: some View {
        HStack {
            Text(videos ? "허용한 동영상만 보여요" : "허용한 사진만 보여요")
                .font(fonts.styleFont(.footnote))
                .foregroundStyle(.secondary)
            Spacer()
            Button("더 많은 사진 선택…") {
                if let vc = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow?.rootViewController }).first {
                    var top = vc
                    while let p = top.presentedViewController { top = p }
                    PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: top)
                }
            }
            .font(fonts.styleFont(.footnote, weight: .semibold))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color(uiColor: .secondarySystemBackground))
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 2) {
                if cameraAvailable && onCapture != nil { cameraCell }
                ForEach(0..<model.assets.count, id: \.self) { i in
                    let asset = model.assets.object(at: i)
                    PhotoGridCell(asset: asset, manager: model.cache,
                                  order: selected.firstIndex(of: asset.localIdentifier).map { $0 + 1 })
                        .id(asset.localIdentifier)       // 앨범을 바꾸면 칸을 새로 만들어 새 사진을 불러오게
                        .onTapGesture { toggle(asset) }
                }
            }
        }
        .overlay {
            if model.assets.count == 0 {
                EmptyStateView(videos ? "동영상이 없어요" : "사진이 없어요", systemImage: videos ? "video" : "photo")
            }
        }
    }

    private func toggle(_ asset: PHAsset) {
        let id = asset.localIdentifier
        if let i = selected.firstIndex(of: id) {
            selected.remove(at: i)
            picked[id] = nil
        } else if maxCount == 1 {
            selected = [id]
            picked = [id: asset]
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        } else {
            guard selected.count < maxCount else {
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
                withAnimation { limitNotice = true }
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    withAnimation { limitNotice = false }
                }
                return
            }
            selected.append(id)
            picked[id] = asset
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }

    /// 고른 사진의 원본 파일 (iCloud에만 있으면 받아 옴)
    nonisolated static func loadData(_ asset: PHAsset) async -> Data? {
        await withCheckedContinuation { c in
            let o = PHImageRequestOptions()
            o.isNetworkAccessAllowed = true
            o.version = .current
            o.deliveryMode = .highQualityFormat
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: o) { data, _, _, _ in
                c.resume(returning: data)
            }
        }
    }

    /// 고른 동영상을 올릴 수 있는 임시 파일로 (iCloud에만 있으면 받아 옴).
    /// H.264 원본은 그대로 복사, 그 밖(HEVC·편집·슬로 모션)은 iOS 선택기의 '호환' 모드처럼 H.264 MP4로 바꿈
    nonisolated static func loadMovie(_ asset: PHAsset) async -> URL? {
        let o = PHVideoRequestOptions()
        o.isNetworkAccessAllowed = true
        o.version = .current
        o.deliveryMode = .highQualityFormat
        let video: AVAsset? = await withCheckedContinuation { c in
            PHImageManager.default().requestAVAsset(forVideo: asset, options: o) { video, _, _ in
                c.resume(returning: video)
            }
        }
        guard let video else { return nil }
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("movie-\(UUID().uuidString)")
        if let file = (video as? AVURLAsset)?.url, ["mov", "mp4"].contains(file.pathExtension.lowercased()),
           let track = try? await video.loadTracks(withMediaType: .video).first,
           let formats = try? await track.load(.formatDescriptions),
           !formats.isEmpty, formats.allSatisfy({ CMFormatDescriptionGetMediaSubType($0) == kCMVideoCodecType_H264 }) {
            let to = base.appendingPathExtension(file.pathExtension.lowercased())
            if (try? FileManager.default.copyItem(at: file, to: to)) != nil { return to }
        }
        guard let export = AVAssetExportSession(asset: video, presetName: AVAssetExportPresetHighestQuality) else { return nil }
        let to = base.appendingPathExtension("mp4")
        export.outputURL = to
        export.outputFileType = .mp4
        export.shouldOptimizeForNetworkUse = true
        await export.export()
        guard export.status == .completed else {
            try? FileManager.default.removeItem(at: to)
            return nil
        }
        return to
    }
}

/// 사진만 고르는 곳(투표 보기·자짤)에서 쓰는 앱 전용 선택창. 접근이 막혀 있으면 iOS 선택기로
private struct AppPhotoPicker: ViewModifier {
    @Binding var isPresented: Bool
    @Binding var fallback: [PhotosPickerItem]
    let maxCount: Int
    let onPick: ([PHAsset]) -> Void
    @State private var showSystem = false

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $isPresented) {
                PhotoGridPicker(maxCount: maxCount, onPick: onPick) {
                    Task {
                        try? await Task.sleep(for: .milliseconds(500))
                        showSystem = true
                    }
                }
            }
            .photosPicker(isPresented: $showSystem, selection: $fallback, maxSelectionCount: maxCount, matching: .images)
    }
}

extension View {
    func appPhotoPicker(isPresented: Binding<Bool>, fallback: Binding<[PhotosPickerItem]>, maxCount: Int,
                        onPick: @escaping ([PHAsset]) -> Void) -> some View {
        modifier(AppPhotoPicker(isPresented: isPresented, fallback: fallback, maxCount: maxCount, onPick: onPick))
    }
}

private struct PhotoGridCell: View {
    @ObservedObject var fonts = FontStore.shared
    let asset: PHAsset
    let manager: PHCachingImageManager
    let order: Int?
    @State private var image: UIImage?
    @State private var requestID: PHImageRequestID?

    var body: some View {
        Color(uiColor: .secondarySystemBackground)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                }
            }
            .clipped()
            .overlay {
                if order != nil { Color.black.opacity(0.25) }
            }
            .overlay(alignment: .topTrailing) { badge.padding(5) }
            .overlay(alignment: .bottomLeading) {
                if asset.playbackStyle == .imageAnimated {
                    Text("GIF")
                        .font(fonts.styleFont(.caption2, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 3))
                        .padding(4)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if asset.mediaType == .video {
                    let s = Int(asset.duration.rounded())
                    Text(String(format: "%d:%02d", s / 60, s % 60))
                        .font(fonts.styleFont(.caption2, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 3))
                        .padding(4)
                }
            }
            .contentShape(Rectangle())
            .onAppear(perform: request)
            .onDisappear {
                if let requestID { manager.cancelImageRequest(requestID) }
                requestID = nil
            }
    }

    @ViewBuilder private var badge: some View {
        if let order {
            Text("\(order)")
                .font(fonts.uiFont(size: 13, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(DCTheme.accent, in: Circle())
                .overlay(Circle().stroke(.white, lineWidth: 1.5))
        } else {
            Circle()
                .stroke(.white, lineWidth: 1.5)
                .background(Circle().fill(.black.opacity(0.15)))
                .frame(width: 24, height: 24)
                .shadow(radius: 1)
        }
    }

    private func request() {
        guard image == nil, requestID == nil else { return }
        let o = PHImageRequestOptions()
        o.deliveryMode = .opportunistic
        o.isNetworkAccessAllowed = true
        o.resizeMode = .fast
        let side = UIScreen.main.scale * 120
        requestID = manager.requestImage(for: asset, targetSize: CGSize(width: side, height: side),
                                         contentMode: .aspectFill, options: o) { img, _ in
            if let img { image = img }
        }
    }
}

/// 카메라 촬영 화면 (찍고 '사진 사용'을 누르면 돌려줌)
private struct CameraPicker: UIViewControllerRepresentable {
    let onShot: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let vc = UIImagePickerController()
        vc.sourceType = .camera
        vc.mediaTypes = ["public.image"]
        vc.delegate = context.coordinator
        return vc
    }
    func updateUIViewController(_ vc: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ p: CameraPicker) { parent = p }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let img = info[.originalImage] as? UIImage { parent.onShot(img) }
            parent.dismiss()
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}
