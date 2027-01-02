import Foundation
import SwiftUI
import UIKit

/// 자동짤 API(`DCAPIAutoImages.swift`) 화면입니다.
struct DCAPIAutoImageView: View {
    @State private var busy = false
    @State private var resultTitle = ""
    @State private var resultText = ""
    @State private var finishedCount = 0
    @State private var pending: PendingAction?

    @State private var gallery = ""
    @State private var imageText = ""
    @State private var enabled = true

    /// 비워 두면 앱의 "전체 기본 자동짤"(`X`)입니다.
    private var galleryID: String { trimmed(gallery).isEmpty ? "X" : trimmed(gallery) }
    private var galleryLabel: String { galleryID == "X" ? "전체 기본" : galleryID }
    private var images: [String] { textLines(imageText) }

    var body: some View {
        screen("자동짤") {
            inputSection
            listSection
            settingSection
            changeSection
        }
    }

    private var inputSection: some View {
        Section {
            field("갤러리 ID (비우면 전체 기본)", $gallery)
            TextField("이미지 주소 (한 줄에 하나)", text: $imageText, axis: .vertical)
                .lineLimit(2...8)
                .font(.system(.footnote, design: .monospaced))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        } header: {
            Text("공통 입력")
        } footer: {
            Text("로그인이 필요합니다. 이미지는 미디어 업로드 화면에서 먼저 올리고 받은 주소를 넣으세요.")
        }
    }

    private var listSection: some View {
        Section("조회") {
            action("자동짤 목록과 설정", api: "autoImageList") {
                try await client.autoImageList(gallery: galleryID)
            }
            action("자동짤을 쓰는 갤러리", api: "autoImageGalleries") {
                try await client.autoImageGalleries()
            }
            action("내가 올린 이미지 전체", api: "autoImageMyImages") {
                try await client.autoImageMyImages()
            }
        }
    }

    private var settingSection: some View {
        Section("설정") {
            Toggle("켜기", isOn: $enabled)
            action("사용 여부 저장", api: "autoImageSetting · mode=use") {
                try await client.autoImageSetting(enabled: enabled, random: false, gallery: galleryID)
            }
            action("랜덤 여부 저장", api: "autoImageSetting · mode=random") {
                try await client.autoImageSetting(enabled: enabled, random: true, gallery: galleryID)
            }
        }
    }

    private var changeSection: some View {
        Section("이미지 변경") {
            action("대표 자동짤 지정 (주소 1개)", api: "autoImageSetMain", enabled: images.count == 1) {
                guard let image = images.first else { throw DCError.message("이미지 주소를 입력하세요.") }
                return try await client.autoImageSetMain(image: image, gallery: galleryID)
            }
            action("자동짤 추가", api: "autoImageAdd", enabled: !images.isEmpty) {
                try await client.autoImageAdd(images: images, gallery: galleryID)
            }
            action("갤러리에서 자동짤 빼기", api: "autoImageRemove", confirm: "\(galleryLabel)에서 자동짤 \(images.count)개를 뺍니다.", enabled: !images.isEmpty) {
                try await client.autoImageRemove(images: images, gallery: galleryID)
            }
            action("내 이미지 완전 삭제", api: "autoImageRemoveMine", confirm: "내 자동짤 이미지 \(images.count)개를 완전히 지웁니다. 되돌릴 수 없어요.", enabled: !images.isEmpty) {
                try await client.autoImageRemoveMine(images: images)
            }
        }
    }
}

// MARK: - 실행·결과 공통

private typealias APIOperation = @MainActor () async throws -> Any

/// 확인을 기다리는 동작입니다.
private struct PendingAction {
    let title: String
    let message: String
    let operation: APIOperation
}

private extension DCAPIAutoImageView {
    var client: DCClient { DCAPIBridge.shared.client }

    /// 입력 Section 뒤에 결과 Section과 확인 창을 붙인 화면입니다.
    func screen<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        let sections = content()
        return ScrollViewReader { proxy in
            Form {
                sections
                resultSection
            }
            .onChange(of: finishedCount) { _ in
                withAnimation { proxy.scrollTo("result", anchor: .top) }
            }
        }
        .navigationTitle(title)
        .overlay { if busy { ProgressView() } }
        .confirmationDialog(
            pending?.title ?? "",
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            titleVisibility: .visible,
            presenting: pending
        ) { item in
            Button("실행", role: .destructive) { run(item.title, item.operation) }
            Button("취소", role: .cancel) {}
        } message: { item in
            Text(item.message)
        }
    }

    var resultSection: some View {
        Section {
            Text(resultText.isEmpty ? "아직 실행한 API가 없어요" : resultText)
                .font(.system(.footnote, design: .monospaced))
                .textSelection(.enabled)
                .id("result")
        } header: {
            Text(resultTitle.isEmpty ? "결과" : "결과 · \(resultTitle)")
                .textCase(nil)
        }
    }

    func field(_ title: String, _ text: Binding<String>, number: Bool = false) -> some View {
        TextField(title, text: text)
            .keyboardType(number ? .numberPad : .default)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
    }

    /// API 하나를 실행하는 버튼입니다. `confirm`이 있으면 확인을 받은 뒤에 실행합니다.
    func action(
        _ title: String,
        api: String,
        confirm: String? = nil,
        enabled: Bool = true,
        operation: @escaping APIOperation
    ) -> some View {
        Button(role: confirm == nil ? nil : .destructive) {
            let name = "\(title) (\(api))"
            if let confirm {
                pending = PendingAction(title: name, message: confirm, operation: operation)
            } else {
                run(name, operation)
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(api).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .disabled(busy || !enabled)
    }

    func run(_ title: String, _ operation: @escaping APIOperation) {
        guard !busy else { return }
        busy = true
        resultTitle = title
        resultText = "실행 중…"
        Task {
            do {
                resultText = DCJson.pretty(try await operation())
            } catch {
                resultText = "오류: " + ((error as? LocalizedError)?.errorDescription ?? "\(error)")
            }
            busy = false
            finishedCount += 1
        }
    }

    func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// 빈 줄을 뺀 줄 목록입니다.
private func textLines(_ text: String) -> [String] {
    text.components(separatedBy: .newlines)
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
}
