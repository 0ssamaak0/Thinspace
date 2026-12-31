//
//  AppearanceSettingsSections.swift
//  Thinspace
//

import SwiftUI

struct AppearanceSettingsSections: View {
    let coordinator: AppCoordinator

    @AppStorage(UserDefaultsKeys.appTheme.rawValue)
    private var appTheme: AppTheme = .system
    @AppStorage(UserDefaultsKeys.pageZoom.rawValue)
    private var pageZoom = PageZoom.defaultZoom
    @AppStorage(NativeTextSize.key)
    private var nativeTextSize = NativeTextSize.defaultSize

    var body: some View {
        Section("Theme") {
            HStack(spacing: 10) {
                ForEach(AppTheme.allCases, id: \.rawValue) { theme in
                    SettingsChoice(title: theme.displayName, selected: appTheme == theme) {
                        appTheme = theme
                    } artwork: {
                        ThemePreview(theme: theme)
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Theme")
            .onChange(of: appTheme) { _, selected in selected.apply() }
        }

        if let mode = coordinator.mode {
            let isChat = mode == .native
            let title = isChat ? "Chat Text Size" : "Website Zoom"
            let size = NativeTextSize.clamped(nativeTextSize)
            let zoom = PageZoom.nearest(to: pageZoom)
            let value = isChat ? "\(size) pt" : PageZoom.label(for: zoom)
            let isDefault = isChat ? size == NativeTextSize.defaultSize : zoom == PageZoom.defaultZoom
            Section {
                VStack(spacing: 14) {
                    SettingsValueHeader(title: title, value: value, isDefault: isDefault) {
                        if isChat { nativeTextSize = NativeTextSize.defaultSize }
                        else if coordinator.mode == .web { coordinator.setPageZoom(PageZoom.defaultZoom) }
                    }
                    Slider(value: isChat ? chatSize : webStop,
                           in: isChat ? Double(NativeTextSize.range.lowerBound)...Double(NativeTextSize.range.upperBound)
                                      : 0...Double(PageZoom.ladder.count - 1),
                           step: 1) {
                        Text(title)
                    } minimumValueLabel: {
                        Text("A").font(.system(size: 12)).accessibilityHidden(true)
                    } maximumValueLabel: {
                        Text("A").font(.system(size: 22)).accessibilityHidden(true)
                    }
                    .labelsHidden()
                    .accessibilityLabel(title)
                    .accessibilityValue(isChat ? "\(size) points" : value)
                    .accessibilityIdentifier("ReadingSizeSlider")
                }
                .padding(.vertical, 4)

                VStack(alignment: .leading, spacing: 8) {
                    Text("Preview").font(.caption).foregroundStyle(.secondary)
                    Text("The quick brown fox jumps over the lazy dog.")
                        .font(.system(size: isChat ? CGFloat(size) : 16 * zoom))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: 62, alignment: .leading)
                }
                .padding(.vertical, 4)
            } header: {
                Text("Reading")
            } footer: {
                Text("Use ⌘+ to enlarge, ⌘− to shrink, and ⌘0 to reset in the main window or Chat Bar.")
                    .accessibilityLabel("In the main window or Chat Bar, press Command Plus to enlarge, Command Minus to shrink, and Command Zero to reset.")
            }
        }
    }

    private var chatSize: Binding<Double> {
        Binding(
            get: { Double(NativeTextSize.clamped(nativeTextSize)) },
            set: { nativeTextSize = NativeTextSize.clamped(Int($0.rounded())) }
        )
    }

    /// The website's zoom stops are uneven. Moving by one tick always has
    /// the same effect as pressing the corresponding zoom shortcut once.
    private var webStop: Binding<Double> {
        Binding(
            get: { Double(PageZoom.ladder.firstIndex(of: PageZoom.nearest(to: pageZoom)) ?? 0) },
            set: { value in
                let index = Int(value.rounded())
                guard coordinator.mode == .web, PageZoom.ladder.indices.contains(index) else { return }
                coordinator.setPageZoom(PageZoom.ladder[index])
            }
        )
    }
}

private struct ThemePreview: View {
    let theme: AppTheme

    var body: some View {
        window(dark: theme == .dark)
            .overlay {
                if theme == .system {
                    window(dark: true)
                        .mask(alignment: .trailing) { Rectangle().frame(width: 29) }
                }
            }
            .frame(width: 58, height: 36)
            .clipShape(.rect(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.secondary.opacity(0.35)) }
    }

    private func window(dark: Bool) -> some View {
        let ink = dark ? Color.white : Color.black
        return HStack(spacing: 6) {
            Rectangle().fill(ink.opacity(0.09)).frame(width: 14)
            VStack(alignment: .leading, spacing: 4) {
                Capsule().fill(ink.opacity(0.65)).frame(width: 18, height: 3)
                Capsule().fill(ink.opacity(0.20)).frame(width: 30, height: 3)
                Capsule().fill(Color.accentColor).frame(width: 25, height: 5)
            }
            Spacer(minLength: 0)
        }
        .background(dark ? Color(white: 0.18) : Color.white)
    }
}
