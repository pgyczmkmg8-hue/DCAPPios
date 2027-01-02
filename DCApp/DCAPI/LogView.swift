import SwiftUI
import UIKit

struct LogView: View {
    @ObservedObject var model: APIModel

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                ForEach(Array(model.logs.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.system(.caption2, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(12)
        }
        .navigationTitle("로그")
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button("복사") {
                    UIPasteboard.general.string = model.logs.joined(separator: "\n")
                }
                Button("지우기") { model.clearLogs() }
            }
        }
    }
}
