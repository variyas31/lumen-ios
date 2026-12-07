import SwiftUI
import LumenCore
import LumenDesign

/// One quiet line under the tabs when something isn't normal: offline, Wi-Fi login page, stale
/// news, many sources failing, or safe mode. Hidden when everything is fine.
struct StatusBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let lines = [model.recovery.userMessage, model.freshness.banner(now: Date())].compactMap { $0 }
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                ForEach(lines, id: \.self) { line in
                    Label {
                        Text(line)
                    } icon: {
                        Image(systemName: symbol).foregroundStyle(Theme.claim(.developing).color)
                            .symbolEffect(.pulse, options: .repeat(2))
                    }
                    .textStyle(Tokens.Typography.meta)
                    .foregroundStyle(Theme.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, Tokens.Space.lg)
            .padding(.vertical, Tokens.Space.sm + 2)
            .background(Theme.surface, in: .rect(cornerRadius: Tokens.Radius.sm, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.sm, style: .continuous).strokeBorder(Theme.hairline))
            .padding(.horizontal, Tokens.Space.md)
            .padding(.bottom, Tokens.Space.xs)
            .accessibilityElement(children: .combine)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    private var symbol: String {
        if model.recovery > .normal { return "lifepreserver" }
        switch model.freshness {
        case .offline: return "wifi.slash"
        case .captivePortal: return "wifi.exclamationmark"
        case .stale: return "clock"
        case .partial, .fresh: return "exclamationmark.triangle"
        }
    }
}

/// Settings > Diagnostics. Everything here is on this iPhone; sharing is the user's choice.
struct DiagnosticsView: View {
    @Environment(AppModel.self) private var model
    @State private var events: [EventLog.Event] = []
    @State private var exportURL: URL?

    var body: some View {
        List {
            Section("Status") {
                LabeledContent("Status", value: recoveryText)
                if model.recovery > .normal {
                    Button("Leave safe mode") { model.leaveSafeMode() }
                }
                LabeledContent("Smart summaries", value: model.modelBreaker.allows() ? "Working" : "Resting after errors, back in 10 minutes")
                if let r = model.lastRefresh {
                    LabeledContent("Last successful update") { Text(r, format: .relative(presentation: .named)) }
                }
                if let free = model.store.freeSpace() {
                    LabeledContent("Free storage", value: ByteCountFormatter.string(fromByteCount: free, countStyle: .file))
                }
                LabeledContent("Crash reports", value: "\(DiagnosticsCollector.shared.reportCount())")
            }

            let problems = model.activeFeeds.compactMap { f -> FeedProblem? in
                guard let h = model.feedHealth[f.id], h.paused != nil || h.consecutiveFailures > 0 else { return nil }
                return FeedProblem(feed: f, health: h)
            }
            Section {
                if problems.isEmpty {
                    Label("All sources are updating normally", systemImage: "checkmark.circle")
                }
                ForEach(problems) { pair in
                    VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                        Text(model.publisherName(pair.feed.publisherID)).textStyle(Tokens.Typography.body)
                        Text(pair.health.paused?.explanation ?? "\(pair.health.consecutiveFailures) failed attempts: \(pair.health.lastError ?? "unknown")")
                            .textStyle(Tokens.Typography.label).foregroundStyle(Theme.inkTertiary)
                        if pair.health.paused != nil {
                            Button("Try again") { Task { await model.resumeFeed(pair.feed.id) } }
                        }
                    }
                }
            } header: { Text("Sources") } footer: {
                Text("Lumen checks struggling outlets less often (at most every 6 hours). Outlets that removed or blocked their feed are paused until you try again.")
            }

            Section("Recent events") {
                if events.isEmpty { Text("Nothing to report.").foregroundStyle(Theme.inkTertiary) }
                ForEach(Array(events.reversed().prefix(50))) { e in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(e.area) · \(e.at.formatted(date: .abbreviated, time: .shortened))")
                            .textStyle(Tokens.Typography.tag).foregroundStyle(e.level == .error ? Theme.breaking : Theme.inkTertiary)
                        Text(e.message).textStyle(Tokens.Typography.label)
                    }
                }
            }

            Section {
                if let exportURL {
                    ShareLink("Share report", item: exportURL)
                } else {
                    Button("Prepare a report to share") { Task { exportURL = await prepareExport() } }
                }
                Button("Clear this log", role: .destructive) {
                    Task {
                        await model.store.clearLog()
                        DiagnosticsCollector.shared.clear()
                        events = []
                        exportURL = nil
                    }
                }
            } footer: {
                Text("This report has error messages, outlet names and phone status. It never includes what you read, saved or asked.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.canvas)
        .navigationTitle("Troubleshooting")
        .task { events = await model.store.log.events }
    }

    private var recoveryText: String {
        switch model.recovery {
        case .normal: "All good"
        case .reducedAI: "Summaries paused until you reopen Lumen"
        case .safeMode: "Safe mode"
        case .resetCaches: "Recovered (downloaded news cleared)"
        }
    }

    private func prepareExport() async -> URL? {
        let log = await model.store.log
        let caps = model.capabilities
        let header = """
        Lumen diagnostics
        Generated: \(Date().formatted(.iso8601))
        iOS: \(ProcessInfo.processInfo.operatingSystemVersionString)
        Recovery: \(model.recovery)
        AI mode: \(model.library.aiMode.rawValue) (effective: \(model.effectiveAIMode.rawValue))
        Thermal: \(caps.thermal), Low Power: \(caps.lowPowerMode)
        Feeds: \(model.activeFeeds.count), failing: \(model.feedHealth.values.filter { $0.consecutiveFailures > 0 }.count)
        Crash/hang reports: \(DiagnosticsCollector.shared.reportCount())
        ---
        """
        let text = log.export(header: header) + "\n---\n" + DiagnosticsCollector.shared.combinedReports(maxBytes: 400_000)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Lumen-diagnostics.txt")
        do { try text.write(to: url, atomically: true, encoding: .utf8); return url } catch { return nil }
    }
}

struct FeedProblem: Identifiable {
    let feed: FeedSource
    let health: SourceHealth
    var id: String { feed.id }
}
