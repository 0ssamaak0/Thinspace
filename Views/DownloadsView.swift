import AppKit
import SwiftUI

struct DownloadsView: View {
    let center: DownloadCenter

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Downloads")
                .font(.headline)

            if center.downloads.isEmpty {
                Text("No downloads yet.")
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                ViewThatFits(in: .vertical) {
                    downloadList
                    ScrollView { downloadList }
                }
                .frame(maxHeight: 320)
            }
        }
        .padding(14)
        .frame(width: 320, alignment: .leading)
    }

    private var downloadList: some View {
        VStack(spacing: 0) {
            ForEach(center.downloads) { entry in
                if entry.id != center.downloads.first?.id {
                    Divider()
                }
                row(for: entry)
            }
        }
    }

    private func row(for entry: DownloadCenter.Entry) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "doc")
                .font(.title3)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(entry.filename)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(entry.filename)

                switch entry.status {
                case .downloading(let fraction):
                    ProgressView(value: fraction)
                        .accessibilityLabel("Downloading")
                case .cancelling:
                    subtitle("Cancelling…")
                case .finished:
                    subtitle("Completed")
                case .failed(let reason):
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(3)
                        .help(reason)
                case .cancelled:
                    subtitle("Cancelled")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            switch entry.status {
            case .downloading:
                Button {
                    center.cancel(entry.id)
                } label: {
                    Label("Cancel Download", systemImage: "xmark.circle")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .help("Cancel Download")
            case .finished(let url):
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } label: {
                    Label("Show in Finder", systemImage: "magnifyingglass")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .help("Show in Finder")
            case .cancelling, .failed, .cancelled:
                EmptyView()
            }
        }
        .padding(.vertical, 7)
    }

    private func subtitle(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}
