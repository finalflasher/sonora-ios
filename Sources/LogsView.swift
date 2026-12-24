import SwiftUI
import UIKit

struct LogsView: View {
    @ObservedObject var logger = AppLogger.shared
    @Environment(\.dismiss) var dismiss
    @State private var copiedToast: Bool = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(logger.entries) { entry in
                                Text(entry.formatted)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(entry.level.color)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .id(entry.id)
                            }
                        }
                        .padding(12)
                    }
                    .background(Color(red: 0.05, green: 0.05, blue: 0.07))
                    .onAppear {
                        if let last = logger.entries.last {
                            proxy.scrollTo(last.id, anchor: .bottom)
                        }
                    }
                    .onChange(of: logger.entries.count) { _, _ in
                        if let last = logger.entries.last {
                            proxy.scrollTo(last.id, anchor: .bottom)
                        }
                    }
                }

                HStack(spacing: 12) {
                    Button {
                        UIPasteboard.general.string = logger.fullText
                        copiedToast = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            copiedToast = false
                        }
                    } label: {
                        Label(copiedToast ? "Copied!" : "Copy Logs", systemImage: copiedToast ? "checkmark" : "doc.on.doc")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color(red: 0.98, green: 0.18, blue: 0.28), in: RoundedRectangle(cornerRadius: 12))
                            .foregroundStyle(.white)
                    }

                    ShareLink(item: logger.fullText) {
                        Label("Share", systemImage: "square.and.arrow.up")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color(white: 0.18), in: RoundedRectangle(cornerRadius: 12))
                            .foregroundStyle(.white)
                    }
                }
                .padding(12)
                .background(Color(white: 0.09))
            }
            .navigationTitle("Live Logs (\(logger.entries.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Clear", role: .destructive) {
                        logger.clear()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
