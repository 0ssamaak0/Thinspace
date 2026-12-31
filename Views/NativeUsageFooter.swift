import SwiftUI

/// The full window owns this view. The floating composer never starts a
/// quota query, and idle windows don't poll provider processes.
struct NativeUsageFooter: View {
    let composer: NativeComposer

    // The provider comes from chat, which also changes on every streamed chunk.
    var body: some View {
        UsageMeter(composer: composer, provider: composer.provider, model: composer.model)
    }
}

private struct UsageMeter: View {
    let composer: NativeComposer
    let provider: LLMProvider
    let model: AgentModel?
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var scheme
    @State private var cache: [LLMProvider: Report] = [:]
    @State private var showingDetails = false
    @State private var windowVisible = false
    @State private var refreshIDs: [LLMProvider: Int] = [:]
    @State private var inFlight: (id: UUID, request: Request)?
    private var fetching: LLMProvider? { inFlight?.request == request ? provider : nil }

    private struct Report {
        let usage: NativeUsage?
        let fetched = Date()
        let executable: URL
        let failed: Bool
        let refresh: Int
        let timeline: [Date]

        init(usage: NativeUsage?, executable: URL, refresh: Int) {
            self.usage = usage
            self.executable = executable
            self.refresh = refresh
            failed = usage == nil
            let resets = usage?.groups.flatMap { $0.windows.compactMap(\.reset) } ?? []
            timeline = [.distantPast] + Set(resets).sorted()
        }

        func isFresh(at now: Date) -> Bool {
            let age = now.timeIntervalSince(fetched)
            return age >= 0 && age < (failed ? 30 : 180) && (timeline.dropFirst().first ?? .distantFuture) > now
        }
    }

    private struct Request: Equatable {
        let provider: LLMProvider
        let executable: URL?
        let active: Bool
        let refresh: Int
    }

    private var request: Request {
        let info = composer.catalog[provider]
        return Request(provider: provider,
                executable: info.availability == .ready ? info.executable : nil,
                active: windowVisible && !composer.presented && !composer.generating && phase != .background,
                refresh: refreshIDs[provider, default: 0])
    }

    private var report: Report? {
        guard let saved = cache[provider], saved.executable == request.executable else { return nil }
        return saved
    }

    private var color: Color { composer.isTemporary ? PrivateChatStyle.accent : provider.labelColor(in: scheme) }

    var body: some View {
        let query = request
        Group {
            if query.executable != nil {
                // Redraw at reported reset times without polling the CLI.
                TimelineView(.explicit(report?.timeline ?? [.distantPast])) { _ in
                    summary(now: .now)
                }
            }
        }
        .frame(height: 28)
        .onAppear { updateWindowVisibility() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { event in
            if (event.object as? NSWindow) === AppCoordinator.mainWindow() { updateWindowVisibility() }
        }
        .onChange(of: provider) { showingDetails = false }
        .onChange(of: composer.generating ? provider : nil) { previous, _ in
            if let previous { refreshIDs[previous, default: 0] &+= 1 }
        }
        .task(id: query) { await update(query) }
    }

    private var checking: Bool { fetching == provider || (report == nil && request.active) }

    private var status: String {
        if checking { return "Checking usage…" }
        if report == nil { return "Usage pending" }
        return "Usage unavailable"
    }

    private func summary(now: Date) -> some View {
        let group = report?.usage?.group(for: model)
        let windows = group?.windows.filter { ($0.reset ?? .distantFuture) > now } ?? []
        let fallback = group != nil && fetching == nil ? "Usage out of date" : status
        let value = windows.map { "\(duration($0)) \(percent($0)) left" }.joined(separator: ", ")
        return Button { showingDetails.toggle() } label: {
            HStack(spacing: 7) {
                ViewThatFits(in: .horizontal) {
                    if windows.isEmpty {
                        Text(fallback)
                    } else {
                        HStack(spacing: 10) {
                            ForEach(windows.prefix(3)) { window in
                                HStack(spacing: 4) {
                                    indicator(window)
                                    Text(window.label)
                                    Text(percent(window)).fontWeight(.medium)
                                }
                            }
                            Text("left")
                        }
                    }
                    Text("Usage")
                }
                Image(systemName: showingDetails ? "chevron.down" : "chevron.up")
                    .font(.system(size: 9, weight: .semibold))
            }
            .font(.caption.monospacedDigit())
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(height: 27)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .accessibilityLabel("Usage limits for \(provider.nativeName)")
        .accessibilityValue(value.isEmpty ? fallback : value)
        .help("View usage limits and reset times")
        .popover(isPresented: $showingDetails, arrowEdge: .bottom) { details(now: now) }
    }

    private func duration(_ window: NativeUsage.Window) -> String {
        let minutes = window.minutes
        if minutes == 10_080 { return "Weekly" }
        if minutes == 1_440 { return "Daily" }
        if minutes.isMultiple(of: 1_440) { return "\(minutes / 1_440)-day" }
        if minutes.isMultiple(of: 60) { return "\(minutes / 60)-hour" }
        return "\(minutes)-minute"
    }

    private func percent(_ window: NativeUsage.Window) -> String {
        if window.remaining > 0 && window.remaining < 0.01 { return "<1%" }
        return window.remaining.formatted(.percent.precision(.fractionLength(0)))
    }

    private func indicator(_ window: NativeUsage.Window) -> some View {
        Circle()
            .stroke(.secondary.opacity(0.23), lineWidth: 2)
            .overlay {
                Circle().trim(from: 0, to: window.remaining)
                    .stroke(window.remaining <= 0.1 ? Color.orange : color, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 10, height: 10)
            .accessibilityHidden(true)
    }

    private func details(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 7) {
                ProviderMark(provider: provider, size: 17).accessibilityHidden(true)
                Text("\(provider.nativeName) usage").font(.headline)
                Spacer()
                Button { refreshIDs[provider, default: 0] &+= 1 } label: {
                    Group {
                        if fetching == provider {
                            ProgressView().controlSize(.mini)
                        } else { Image(systemName: "arrow.clockwise") }
                    }
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel(fetching == provider ? "Refreshing usage" : "Refresh usage")
                .help("Refresh usage")
                .disabled(fetching == provider || !request.active)
                .buttonStyle(.borderless)
            }
            if let groups = report?.usage?.groups, !groups.isEmpty {
                ViewThatFits(in: .vertical) {
                    limits(groups, now: now)
                    ScrollView { limits(groups, now: now) }
                }
                .frame(maxHeight: 320)
            } else if checking {
                Text(status)
            } else if report == nil {
                Text("Usage will refresh when the chat is idle.")
            } else if report?.failed == true {
                Text("Couldn’t refresh usage. Check your connection and \(provider.cliName) sign-in, then try again.")
            } else {
                Text("\(provider.cliName) didn’t report limits for this account.")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(16).frame(width: 300)
    }

    private func limits(_ groups: [NativeUsage.Group], now: Date) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(groups.indices, id: \.self) { index in
                let section = groups[index]
                if groups.count > 1 {
                    Text(verbatim: section.name).fontWeight(.semibold)
                        .accessibilityAddTraits(.isHeader)
                }
                ForEach(section.windows) { window in
                    VStack(alignment: .leading, spacing: 4) {
                        let expired = (window.reset ?? .distantFuture) <= now
                        HStack {
                            Text("\(duration(window)) limit")
                            Spacer()
                            if !expired {
                                Text("\(percent(window)) left").monospacedDigit()
                            }
                        }
                        if !expired {
                            ProgressView(value: window.remaining).tint(color)
                                .accessibilityHidden(true)
                        }
                        Group {
                            if expired {
                                Text(checking ? "Refreshing usage…" : "Reset time passed. Refresh for current usage.")
                            } else if let reset = window.reset {
                                Text("Resets \(reset.formatted(date: .abbreviated, time: .shortened))")
                            } else {
                                Text("Reset time unavailable")
                            }
                        }
                        .font(.caption).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func updateWindowVisibility() {
        let w = AppCoordinator.mainWindow()
        let visible = w?.isMiniaturized == false && w?.isVisible == true && w?.occlusionState.contains(.visible) == true
        if windowVisible != visible { windowVisible = visible }
    }

    private func update(_ query: Request) async {
        guard query.active, let executable = query.executable, !Task.isCancelled,
              composer.provider == provider, query == request else { return }
        if let saved = report, query.refresh == saved.refresh, saved.isFresh(at: .now) {
            return
        }
        // A cancelled read can finish after a replacement with an identical request.
        let id = UUID()
        inFlight = (id, query)
        defer { if inFlight?.id == id { inFlight = nil } }
        let value: NativeUsage?
        do {
            // Let setup, switching and an immediately opened Chat Bar settle.
            try await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, inFlight?.id == id, composer.provider == provider, query == request else { return }
            value = try await NativeUsageReader.read(query.provider, executable: executable,
                                                    cwd: composer.catalog.workspace.root)
        } catch {
            value = nil
        }
        guard !Task.isCancelled, inFlight?.id == id, composer.provider == provider, query == request else { return }
        cache[provider] = Report(usage: value, executable: executable, refresh: query.refresh)
    }
}
