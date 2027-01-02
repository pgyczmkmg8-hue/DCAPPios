import SwiftUI
import Combine

nonisolated struct DrawOptions {
    enum Audience: String, CaseIterable {
        case all = "전부", members = "고닉+반고닉", fixed = "고닉만", semi = "반고닉만"

        func includes(_ c: DrawComment) -> Bool {
            switch self {
            case .all: true
            case .members: !c.uid.isEmpty
            case .fixed: !c.uid.isEmpty && c.fixed
            case .semi: !c.uid.isEmpty && !c.fixed
            }
        }
    }
    var count = 1
    var audience = Audience.all
    var unique = true
    var excludeAuthor = true
    var useDate = false
    var deadline = Date()
    var useKeyword = false
    var keyword = ""
    var posts = 0
    var comments = 0
    var local = false
    var direct = false
    var checkActivity: Bool { posts > 0 || comments > 0 }
    var query: String { keyword.trimmingCharacters(in: .whitespacesAndNewlines) }
}

nonisolated struct DrawPool {
    let total: Int
    var initial = 0
    var eligible = [DrawComment]()
    var rejected = [String: Int]()
    var activity = [String: DrawActivity]()

    init(rows: [DrawComment], options: DrawOptions, now: Date = Date()) {
        total = rows.count
        var seen = Set<String>()
        func reason(_ c: DrawComment) -> String? {
            if c.deleted || c.nick.isEmpty { return "삭제·작성자 확인 불가" }
            if !options.audience.includes(c) { return "선정 대상 외" }
            if options.excludeAuthor && c.author { return "글쓴이" }
            if options.useDate {
                guard let date = c.date(now: now) else { return "시간 확인 불가" }
                if Calendar.current.compare(date, to: options.deadline, toGranularity: .minute) == .orderedDescending {
                    return "마감 이후"
                }
            }
            if options.useKeyword && !c.text.localizedCaseInsensitiveContains(options.query) { return "키워드 불일치" }
            if options.unique && !seen.insert(c.identity).inserted { return "중복 참여" }
            return nil
        }
        for row in rows {
            if let skip = reason(row) { rejected[skip, default: 0] += 1 }
            else { eligible.append(row) }
        }
        initial = eligible.count
    }

    mutating func apply(_ checks: [String: Result<DrawActivity, DrawError>]) {
        var passed = [DrawComment]()
        for c in eligible {
            switch checks[c.identity] ?? .failure(.failed) {
            case .success(let count):
                activity[c.identity] = count
                passed.append(c)
            case .failure(let error):
                rejected[error.message, default: 0] += 1
            }
        }
        eligible = passed
    }

    func draw(_ count: Int) -> [DrawComment] {
        Array(eligible.shuffled().prefix(max(1, count)))
    }
}

@MainActor
private final class CommentDrawModel: ObservableObject {
    @Published var options = DrawOptions()
    @Published var running = false
    @Published var phase = ""
    @Published var progress = ""
    @Published var fraction: Double?
    @Published var error: String?
    @Published var result: DrawPool?
    @Published var winners = [DrawComment]()
    @Published var statsProgress: String?
    @Published private var stats = [String: String]()
    private var task: Task<Void, Never>?
    private var statsTask: Task<Void, Never>?

    func counts(_ c: DrawComment, pool: DrawPool) -> String {
        if c.uid.isEmpty { return "유동 · 활동 수 확인 불가" }
        return pool.activity[c.identity]?.display ?? stats[c.identity] ?? (statsProgress == nil ? "활동 수 미조회" : "활동 수 확인 중")
    }

    func stopStats() {
        statsTask?.cancel()
        statsTask = nil
        statsProgress = nil
    }

    func select(_ pool: DrawPool, target: CommentDrawTarget) {
        stopStats()
        winners = pool.draw(options.count)
        // 커트라인이 없으면 자격과 무관한 갤로그 조회는 결과 표시용으로만, 당첨자에 한해 실행.
        guard !options.checkActivity else { return }
        var seen = Set(stats.keys)
        let pending = winners.filter { !$0.uid.isEmpty && seen.insert($0.identity).inserted }
        guard !pending.isEmpty else { return }
        statsTask = Task {
            let reader = DrawActivityReader(gallery: target.gallery, name: "", options: options) { _ in }
            defer {
                reader.close()
                if !Task.isCancelled { statsProgress = nil; statsTask = nil }
            }
            for (index, c) in pending.enumerated() {
                guard !Task.isCancelled else { return }
                statsProgress = "당첨자 활동 수 \(index + 1)/\(pending.count)"
                do {
                    let label = try await reader.publicCounts(c)
                    guard !Task.isCancelled else { return }
                    stats[c.identity] = label
                } catch {
                    guard !Task.isCancelled else { return }
                    stats[c.identity] = "활동 수 조회 실패"
                    if error as? DrawError == .limit { return }
                }
            }
        }
    }

    func cancel() {
        stopStats()
        task?.cancel()
        task = nil
        running = false
    }

    func start(_ target: CommentDrawTarget) {
        guard !running else { return }
        stats.removeAll()
        error = nil
        running = true
        progress = ""
        phase = "댓글을 불러오는 중"
        fraction = nil
        let criteria = options
        task = Task {
            defer { if !Task.isCancelled { running = false; task = nil } }
            do {
                let (rows, name) = try await target.comments { self.phase = $0 }
                try Task.checkCancellation()
                var pool = DrawPool(rows: rows, options: criteria)
                if criteria.checkActivity {
                    let reader = DrawActivityReader(gallery: target.gallery, name: name, options: criteria) { self.progress = $0 }
                    defer { reader.close() }
                    var checks = [String: Result<DrawActivity, DrawError>]()
                    let count = Set(pool.eligible.map(\.identity)).count
                    for c in pool.eligible where checks[c.identity] == nil {
                        try Task.checkCancellation()
                        phase = "자격 확인 \(checks.count + 1) / \(count)명"
                        fraction = Double(checks.count) / Double(count)
                        progress = "1차 통과 \(pool.initial)개 · 공개 갤로그 확인 중"
                        do { checks[c.identity] = .success(try await reader.activity(c)) }
                        catch DrawError.limit { throw DrawError.limit }
                        catch {
                            try Task.checkCancellation()
                            checks[c.identity] = .failure(error as? DrawError ?? .failed)
                        }
                    }
                    pool.apply(checks)
                }
                try Task.checkCancellation()
                select(pool, target: target)
                result = pool
            } catch {
                guard !Task.isCancelled else { return }
                if error as? DrawError == .limit { DCRateLimit.cooldown(seconds: 30) }
                self.error = error.localizedDescription
            }
        }
    }
}

struct CommentDrawSheet: View {
    let target: CommentDrawTarget
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = CommentDrawModel()
    @State private var copied = ""
    @FocusState private var editing: Bool

    var body: some View {
        NavigationStack {
            Group {
                if model.running {
                    VStack(spacing: 16) {
                        ProgressView(value: model.fraction)
                        Text(model.phase).font(.headline)
                        Text(model.progress).font(.subheadline).foregroundStyle(.secondary)
                        Button("추첨 취소", role: .cancel) { model.cancel() }.buttonStyle(.bordered)
                    }.padding(28)
                } else if let pool = model.result {
                    results(pool)
                } else {
                    settings
                }
            }
            .navigationTitle(model.result == nil ? "댓글 추첨" : "추첨 결과")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("닫기") { model.cancel(); dismiss() }
                }
                if model.result != nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("조건 변경") { model.stopStats(); model.result = nil; copied = "" }
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("완료") { editing = false }
                }
            }
        }
        .onDisappear { model.cancel() }
    }

    private func number(_ title: String, _ value: Binding<Int>, minimum: Int = 0) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField(String(minimum), text: Binding(
                get: { value.wrappedValue == minimum && minimum == 0 ? "" : String(value.wrappedValue) },
                set: { value.wrappedValue = max(0, Int($0.filter(\.isNumber).prefix(9)) ?? 0) }
            ))
            .focused($editing).keyboardType(.numberPad).multilineTextAlignment(.trailing)
            .frame(width: 102).accessibilityLabel(title)
            if minimum == 1 {
                Stepper(title, value: value, in: 1...999_999_999).labelsHidden()
            }
        }
    }

    private var settings: some View {
        Form {
            Section {
                number("선정 인원", $model.options.count, minimum: 1)
                Picker("선정 대상", selection: $model.options.audience) {
                    ForEach(DrawOptions.Audience.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Toggle("1인 1표", isOn: $model.options.unique)
                Toggle("글쓴이 제외", isOn: $model.options.excludeAuthor)
            } header: {
                Text("\(target.gallery.name) · \(target.number)번 글")
            } footer: {
                Text("댓글과 대댓글을 모두 포함합니다. 중복은 식별코드로 구분하고, 유동은 공개 IP 앞자리로 구분해 같은 망의 참여자가 겹칠 수 있어요. IP가 없으면 표시 닉네임을 씁니다.")
            }
            Section {
                Toggle("작성 시간 마감", isOn: $model.options.useDate)
                if model.options.useDate {
                    DatePicker("마감 시각", selection: $model.options.deadline, displayedComponents: [.date, .hourAndMinute])
                }
                Toggle("키워드 포함", isOn: $model.options.useKeyword)
                if model.options.useKeyword {
                    TextField("댓글에 포함할 단어", text: $model.options.keyword).focused($editing)
                }
            } footer: {
                if model.options.useDate { Text("선택한 분에 작성한 댓글까지 포함합니다.") }
            }
            Section {
                number("최소 글 수", $model.options.posts)
                number("최소 댓글 수", $model.options.comments)
                if model.options.checkActivity {
                    Picker("집계 범위", selection: $model.options.local) {
                        Text("모든 갤러리").tag(false)
                        Text("이 글의 갤러리").tag(true)
                    }
                    Toggle("글·댓글 직접 세기", isOn: $model.options.direct)
                }
            } header: {
                Text("활동 커트라인")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("0은 검사하지 않아요. 조건을 지정하면 공개 갤로그로 확인하며 유동, 해당 항목 비공개, 조회 실패는 제외합니다.")
                    if model.options.checkActivity {
                        Text("목록을 직접 세면 조건을 채울 때까지 최대 100쪽을 확인합니다. +는 확인된 최소 수입니다.")
                        if model.options.local {
                            Text("이 갤러리 합계를 확인할 수 없으면 갤로그 목록을 셉니다. 직접 세기를 켜면 반고닉 작성글은 최근 갤러리 목록에서 식별코드로 찾습니다.")
                        }
                    }
                }
            }
            Section {
                if let error = model.error { Text(error).foregroundStyle(.red) }
                Button { editing = false; model.start(target) } label: {
                    Label("댓글 추첨하기", systemImage: "shuffle").frame(maxWidth: .infinity)
                }
                .disabled(model.options.count < 1 || (model.options.useKeyword && model.options.query.isEmpty))
            } footer: {
                Text("후보 전원의 조건을 확인한 후 무작위로 선정합니다. 인원이 부족하면 통과한 후보만 선정합니다.")
            }
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func line(_ c: DrawComment, pool: DrawPool) -> String {
        "\(c.nick) (\(c.kind) \(c.code)) · \(c.time) · \(model.counts(c, pool: pool))\n\(c.text)"
    }

    private func copy(_ text: String, label: String) {
        UIPasteboard.general.string = text
        copied = label
    }

    private func results(_ pool: DrawPool) -> some View {
        List {
            Section("참여 현황") {
                LabeledContent("전체 댓글", value: "\(pool.total)")
                LabeledContent("1차 조건 통과", value: "\(pool.initial)")
                LabeledContent("최종 후보", value: "\(pool.eligible.count)")
                ForEach(pool.rejected.keys.sorted(), id: \.self) { reason in
                    LabeledContent(reason, value: "\(pool.rejected[reason] ?? 0)").foregroundStyle(.secondary)
                }
            }
            if !model.winners.isEmpty {
                Section {
                    if let progress = model.statsProgress {
                        HStack {
                            Text(progress).font(.footnote)
                            Spacer()
                            Button("조회 취소") { model.stopStats() }.buttonStyle(.borderless)
                        }
                    }
                    Button { model.select(pool, target: target); copied = "" } label: {
                        Label("같은 후보로 재추첨", systemImage: "shuffle")
                    }
                    Button {
                        let lines = model.winners.enumerated().map { "\($0.offset + 1). " + line($0.element, pool: pool) }
                        copy((["\(target.gallery.name) · \(target.number)번 글 추첨 결과"] + lines).joined(separator: "\n\n"), label: "결과")
                    } label: { Label("결과 복사", systemImage: "doc.on.doc") }
                    if !copied.isEmpty { Text("\(copied) 복사 완료").font(.footnote).foregroundStyle(.secondary) }
                }
            }
            Section(model.winners.isEmpty ? "조건을 통과한 후보가 없어요" : "당첨자 \(model.winners.count)명") {
                ForEach(model.winners) { c in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(c.nick).font(.headline)
                            Text(c.kind).font(.caption.bold()).foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 7).padding(.vertical, 3)
                                .background(Color.accentColor.opacity(0.12), in: Capsule())
                            Text(c.code).font(.caption).foregroundStyle(.secondary)
                        }
                        Text(c.text).textSelection(.enabled)
                        Text(c.time).font(.caption).foregroundStyle(.secondary)
                        Text(model.counts(c, pool: pool)).font(.footnote)
                        HStack(spacing: 20) {
                            Button("원문 보기") {
                                dismiss()
                                target.browser.focusOrReloadAlarmComment(c.id, in: target.id)
                            }
                            Button(copied == "\(c.id)번 댓글" ? "복사 완료" : "복사") {
                                copy(line(c, pool: pool), label: "\(c.id)번 댓글")
                            }
                        }.buttonStyle(.borderless).font(.subheadline)
                    }.padding(.vertical, 4)
                }
            }
        }
    }
}
