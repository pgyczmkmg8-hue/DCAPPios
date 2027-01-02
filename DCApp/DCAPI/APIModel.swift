import Foundation
import Combine

@MainActor
final class APIModel: ObservableObject {
    let client = DCAPIBridge.shared.client

    @Published var credentials: DCCredentials = DCCredentials()
    @Published var session: DCAPISession?
    @Published var webAccount: String?
    @Published var logs: [String] = []
    @Published var running = 0

    private var logLines: [String] = []
    private var bag = Set<AnyCancellable>()

    init() {
        credentials = client.auth.credentials
        session = client.session
        webAccount = CredentialStore.currentAccountID
        logLines = DCAPIBridge.shared.logs
        logs = logLines
        DCAPIBridge.shared.logSubject
            .sink { [weak self] line in self?.append(line) }
            .store(in: &bag)
        client.onStateChanged = { [weak self] in
            guard let self else { return }
            self.credentials = self.client.auth.credentials
            self.session = self.client.session
        }
    }

    private func append(_ line: String) {
        logLines.append(line)
        if logLines.count > 300 { logLines.removeFirst(logLines.count - 300) }
        logs = logLines
    }

    func refresh() {
        credentials = client.auth.credentials
        session = client.session
        webAccount = CredentialStore.currentAccountID
    }

    /// 작업을 실행하고 성공/실패를 로그에 남깁니다. 실패하면 오류 문구를 돌려줍니다.
    @discardableResult
    func run(_ label: String, _ work: () async throws -> String) async -> String? {
        running += 1
        append("▶ \(label)")
        defer { running -= 1 }
        do {
            let message = try await work()
            if !message.isEmpty { append("✓ \(label): \(message)") }
            refresh()
            return nil
        } catch {
            let text = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            append("✗ \(label): \(text)")
            refresh()
            return text
        }
    }

    func clearLogs() {
        logLines.removeAll()
        logs = []
        DCAPIBridge.shared.clearLogs()
    }
}
