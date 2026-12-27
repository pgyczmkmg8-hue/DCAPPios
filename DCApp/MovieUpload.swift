import SwiftUI
import PhotosUI
import Combine
import UniformTypeIdentifiers

// 동영상 올리기: 고르면 바로 본문에 카드가 생기고 앱이 디시 업로드 서버로 보냄 (제목·본문은 그동안 계속 쓸 수 있음).
// 전송이 끝나면 영상 정보 등록과 본문 삽입은 디시 글쓰기 페이지의 요청·코드를 그대로 씀 (content.js movieRegister).
// 업로드·등록은 저절로 다시 시도하지 않음 (같은 영상·글이 두 번 올라가지 않게)

/// 글쓰기 페이지에서 읽은 업로드에 필요한 값
struct MovieContext {
    var isPC: Bool
    var id: String
    var rkey: String
    var userAgent: String

    var origin: String { isPC ? "https://gall.dcinside.com" : "https://m.dcinside.com" }
}

/// 올리는 중인 영상 하나
final class MovieJob: ObservableObject, Identifiable {
    enum Phase: Equatable { case preparing, uploading(Int), processing, registering, failed(String) }

    let id = UUID()
    let fileURL: URL
    @Published var phase: Phase = .preparing
    // 등록 전까지 카드의 '수정'에서 고를 수 있는 값 (기본: 디시 창의 기본값)
    @Published var desc = ""
    @Published var tags = ""
    @Published var allowDownload = true
    @Published var fullRegister = true
    /// '수정' 창이 열려 있는 동안은 등록을 미룸
    var editing = false
    /// 글쓰기 화면을 닫고 뒤에서 올리는 중 → 화면이 닫혀도 멈추지 않음
    var detached = false
    /// 업로드 서버의 답 (끝나면 채워짐)
    var upload: [String: Any]?
    /// 본문에 넣을 영상 칸 (등록까지 끝나면 채워짐)
    var html: String?
    var task: Task<Void, Never>?

    init(fileURL: URL) { self.fileURL = fileURL }

    var marker: String { "<!--dcapp-job:\(id.uuidString)-->" }

    var statusText: String {
        switch phase {
        case .preparing: return "영상 준비 중"
        case .uploading(let p): return "영상 업로드 중 \(p)%"
        case .processing: return "영상 인코딩·검수 중"
        case .registering: return "본문에 넣는 중"
        case .failed(let m): return m
        }
    }

    var failed: String? { if case .failed(let m) = phase { return m }; return nil }

    func cancel() {
        task?.cancel()
        try? FileManager.default.removeItem(at: fileURL)
    }

    var tagList: [String] { tags.split(whereSeparator: { $0 == " " || $0 == "," || $0 == "#" }).prefix(5).map { String($0.prefix(10)) } }
}

/// 영상 파일을 디시 업로드 서버로 보냄 (디시 글쓰기 창과 같은 칸: avatar, id, r_key)
nonisolated enum MovieUploader {
    static let extensions = ["avi", "asf", "mov", "wmv", "mp4", "mpeg", "webm"]
    static let maxBytes = 200 * 1024 * 1024
    static let endpoint = URL(string: "https://m4up1.dcinside.com/movie_upload_v1.php")!

    private final class Progress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        let report: @Sendable (Double) -> Void
        init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }
        func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
            if totalBytesExpectedToSend > 0 { report(Double(totalBytesSent) / Double(totalBytesExpectedToSend)) }
        }
    }

    /// multipart 본문을 파일로 만듦 (영상을 통째로 메모리에 올리지 않음)
    static func bodyFile(for file: URL, id: String, rkey: String, boundary: String) throws -> URL {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("movie-body-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: out.path, contents: nil)
        let h = try FileHandle(forWritingTo: out)
        defer { try? h.close() }
        func put(_ s: String) throws { try h.write(contentsOf: Data(s.utf8)) }
        for (name, value) in [("id", id), ("r_key", rkey)] {
            try put("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n")
        }
        let filename = "video." + file.pathExtension.lowercased()
        try put("--\(boundary)\r\nContent-Disposition: form-data; name=\"avatar\"; filename=\"\(filename)\"\r\nContent-Type: \(UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "video/mp4")\r\n\r\n")
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty { try h.write(contentsOf: chunk) }
        try put("\r\n--\(boundary)--\r\n")
        return out
    }

    struct Failure: Error { var message: String }

    static func send(file: URL, id: String, rkey: String, origin: String, userAgent: String,
                     configuration: URLSessionConfiguration, endpoint: URL = endpoint,
                     progress: @escaping @Sendable (Double) -> Void) async throws -> Data {
        let boundary = "dcapp-\(UUID().uuidString)"
        let body = try bodyFile(for: file, id: id, rkey: rkey, boundary: boundary)
        defer { try? FileManager.default.removeItem(at: body) }
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.httpShouldHandleCookies = false      // 디시 창도 다른 서버로 보낼 때 쿠키를 붙이지 않음
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.setValue(origin, forHTTPHeaderField: "Origin")
        req.setValue(origin + "/", forHTTPHeaderField: "Referer")
        if !userAgent.isEmpty { req.setValue(userAgent, forHTTPHeaderField: "User-Agent") }
        configuration.timeoutIntervalForRequest = 300      // 다 보낸 뒤 서버가 인코딩·검수하는 동안 답이 없을 수 있음
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.upload(for: req, fromFile: body, delegate: Progress(progress))
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw Failure(message: "업로드에 실패했어요 (\(code))") }
        return data
    }
}

/// 사진 보관함에서 고른 영상 → 임시 파일
nonisolated struct PickedMovie: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { SentTransferredFile($0.url) } importing: { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let to = FileManager.default.temporaryDirectory.appendingPathComponent("movie-\(UUID().uuidString).\(ext)")
            try FileManager.default.copyItem(at: received.file, to: to)
            return PickedMovie(url: to)
        }
    }
}

/// 본문 속 올리는 중인 영상 카드
struct MovieCard: View {
    @ObservedObject var job: MovieJob
    let order: String
    let remove: () -> Void
    @State private var editing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if job.failed == nil { ProgressView().controlSize(.small) }
                Text(job.statusText + " " + order)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(job.failed == nil ? Color.secondary : Color.red)
            }
            if case .uploading(let p) = job.phase { ProgressView(value: Double(p), total: 100) }
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(Color(white: 0.45))
                VStack(spacing: 8) {
                    Image(systemName: "play.circle").font(.system(size: 34, weight: .light))
                    Text("게시물 등록 후 재생 가능합니다.").font(.footnote)
                }
                .foregroundStyle(.white)
            }
            .frame(height: 140)
            .overlay(alignment: .topLeading) {
                Button("수정") { job.editing = true; editing = true }
                    .font(.caption.weight(.bold)).foregroundStyle(.white)
                    .padding(.horizontal, 10).padding(.vertical, 6).background(.black.opacity(0.45))
                    .disabled(job.phase == .registering || job.failed != nil)
            }
            .overlay(alignment: .topTrailing) {
                Button(action: remove) { Image(systemName: "xmark").font(.body.weight(.bold)).foregroundStyle(.white).padding(9).background(.black.opacity(0.45)) }
                    .accessibilityLabel("영상 빼기")
            }
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $editing, onDismiss: { job.editing = false }) { MovieOptions(job: job) }
    }
}

private struct MovieOptions: View {
    @ObservedObject var job: MovieJob
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("설명") { TextField("설명", text: $job.desc, axis: .vertical).lineLimit(2...4) }
                Section("태그 (띄어쓰기로 나눔, 5개)") { TextField("태그", text: $job.tags).autocorrectionDisabled() }
                Section {
                    Toggle("다운로드 허용", isOn: $job.allowDownload)
                    Picker("등록 방식", selection: $job.fullRegister) {
                        Text("완성 등록 (인코딩 후 게시)").tag(true)
                        Text("빠른 등록 (글에서 인코딩)").tag(false)
                    }
                }
            }
            .navigationTitle("영상 설정")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("완료") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}
