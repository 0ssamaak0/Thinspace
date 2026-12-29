//
//  BrowserSurface.swift
//  Thinspace
//

import SwiftUI

/// The web host stays mounted while an error is showing, so Retry can use
/// the same session and navigation delegate in either window.
struct BrowserSurface: View {
    let model: WebViewModel
    var compact = false
    @FocusState private var retryFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            PrivateChatBanner(model: model, compact: compact)
            BrowserWebView(webViewModel: model)
                .allowsHitTesting(model.loadFailure == nil)
                .accessibilityHidden(model.loadFailure != nil)
                .overlay {
                    if let failure = model.loadFailure {
                        failureView(failure)
                    }
                }
                .overlay(alignment: .top) {
                    BrowserProgress(model: model)
                }
        }
    }

    private func failureView(_ failure: BrowserFailure) -> some View {
        VStack(spacing: compact ? 8 : 14) {
            if !compact {
                Image(systemName: failure.symbol)
                    .font(.system(size: 36))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            Text(failure.title)
                .font(compact ? .headline : .title2.bold())
            Text(failure.message)
                .foregroundStyle(.secondary)
                .lineLimit(compact ? 2 : 5)
                .frame(maxWidth: 380)
            Button("Retry", action: model.reload)
                .buttonStyle(.borderedProminent)
                .focused($retryFocused)
                .onAppear { retryFocused = model.wkWebView.window?.isKeyWindow == true }
                .help("Reload the page (⌘R)")
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, compact ? 48 : 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

/// Keep progress observation out of the web host's update path.
private struct BrowserProgress: View {
    let model: WebViewModel
    var body: some View {
        if model.isLoading {
            ProgressView(value: max(0.04, model.loadProgress))
                .progressViewStyle(.linear)
                .controlSize(.small)
                .frame(height: 3)
                .clipped()
                .accessibilityLabel("Loading \(model.provider.displayName)")
                .allowsHitTesting(false)
        }
    }
}

private struct PrivateChatBanner: View {
    let model: WebViewModel
    let compact: Bool

    var body: some View {
        if model.privateChatStatus != .inactive {
            HStack(spacing: 6) {
                switch model.privateChatStatus {
                case .inactive:
                    EmptyView()
                case .requesting:
                    ProgressView().controlSize(.mini)
                    Text("Starting Private Chat…")
                case .active:
                    Label("Private Chat", systemImage: "eye.slash.fill")
                case .unconfirmed:
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text("Private mode unconfirmed")
                        .help("Check the provider’s private mode indicator before sending.")
                    Button(action: model.dismissPrivateChatWarning) {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss warning")
                    .help("Dismiss warning")
                }
            }
            .font(.callout.weight(.medium))
            .padding(.horizontal, compact ? 32 : 12)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity)
            .background(.bar)
            .accessibilityElement(children: .contain)
        }
    }
}
