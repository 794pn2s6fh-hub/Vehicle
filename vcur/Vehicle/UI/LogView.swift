import SwiftUI
import UIKit
import PartyUI

struct LogView: View {
    private static var welcomeLog: String {
        "[*] Welcome to Vehicle!\n[*] Current version: v1.0\n(wq) Using app group: \(wq.appGroupLogValue())\n"
    }

    @State private var log: String = LogView.welcomeLog

    var body: some View {
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                ZStack(alignment: .topTrailing) {
                    ScrollView(showsIndicators: false) {
                        Text(log)
                            .font(.system(size: 10, weight: .regular, design: .monospaced))
                            .multilineTextAlignment(.leading)
                            .environment(\.layoutDirection, .leftToRight)
                            .padding(.top, 14)

                        Spacer()
                            .id(0)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                    logActions
                        .padding(.top, 12)
                        // TerminalPlatter insets the GeometryReader horizontally;
                        // compensate so the capsule's right gap matches its top gap.
                        .padding(.trailing, -3)
                        .zIndex(1)
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
                .onAppear {
                    pipe.fileHandleForReading.readabilityHandler = { fileHandle in
                        let data = fileHandle.availableData
                        if data.isEmpty {
                            fileHandle.readabilityHandler = nil
                            sema.signal()
                        } else if let chunk = String(data: data, encoding: .utf8) {
                            DispatchQueue.main.async {
                                log.append(chunk)
                                proxy.scrollTo(0)
                            }
                        }
                    }
                }
            }
        }
    }

    private var logActions: some View {
        HStack(spacing: 0) {
            Button {
                UIPasteboard.general.string = log
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(.primary)
                    .frame(width: 38, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Copy Logs")

            Button {
                log = Self.welcomeLog
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(.red)
                    .frame(width: 38, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Clear Logs")
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 3)
        .glassEffect(.regular.interactive(), in: Capsule())
    }
}
