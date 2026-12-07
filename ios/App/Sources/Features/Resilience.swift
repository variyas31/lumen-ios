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
            Section {
                NavigationLink("Check summary quality") { SummaryCheckView() }
            } footer: { Text("Writes fresh summaries of today's top stories on this iPhone and checks each one against its sources.") }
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


/// Grades on-device summaries against their sources, on this iPhone, with today's real news.
struct SummaryCheckView: View {
    @Environment(AppModel.self) private var model
    @State private var rows: [AppModel.SummaryCheckRow] = []
    @State private var running = false
    @State private var done = 0
    @State private var total = 0
    @State private var limit = 20
    @State private var csv: URL?

    var body: some View {
        List {
            Section {
                Stepper("Stories: \(limit)", value: $limit, in: 5...50, step: 5).disabled(running)
                Button(running ? "Checking \(done) of \(total)…" : "Run check") { run() }.disabled(running || model.ranked.isEmpty)
            } footer: {
                Text("Each summary is graded: written by Apple Intelligence or not, every number, name and quote found in a source, and within the length limit. Nothing leaves your iPhone.")
            }
            if !rows.isEmpty {
                let ai = rows.filter { $0.engine == .onDeviceModel || $0.engine == .privateCloudCompute }.count
                let passed = rows.filter(\.passed).count
                let words = rows.map(\.words).sorted()
                Section("Results") {
                    LabeledContent("Written by Apple Intelligence", value: "\(ai) of \(rows.count)")
                    LabeledContent("Every fact traced to a source", value: "\(passed) of \(rows.count)")
                    LabeledContent("Typical length", value: "\(words[words.count / 2]) words")
                    LabeledContent("Average time", value: String(format: "%.1f s", rows.map(\.seconds).reduce(0, +) / Double(rows.count)))
                    if let csv { ShareLink("Share results (CSV)", item: csv) }
                }
                Section("Stories") {
                    ForEach(rows) { r in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Image(systemName: r.passed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                    .foregroundStyle(r.passed ? Theme.accent : Theme.breaking)
                                Text(r.headline).font(.subheadline.weight(.semibold)).lineLimit(2)
                            }
                            Text(r.body).font(.footnote).foregroundStyle(Theme.inkSecondary)
                            Text("\(r.engine.rawValue) · \(r.words) words · \(r.outlets) outlets · \(String(format: "%.1f", r.seconds)) s")
                                .font(.caption2).foregroundStyle(Theme.inkTertiary)
                            ForEach(r.issues, id: \.self) { Text($0).font(.caption2).foregroundStyle(Theme.breaking) }
                        }
                    }
                }
            }
        }
        .navigationTitle("Summary quality")
    }

    private func run() {
        running = true; rows = []; csv = nil
        Task {
            let result = await model.checkSummaries(limit: limit) { d, t in done = d; total = t }
            rows = result
            csv = Self.writeCSV(result)
            running = false
        }
    }

    static func writeCSV(_ rows: [AppModel.SummaryCheckRow]) -> URL? {
        func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        let lines = ["story,engine,words,passed,issues,seconds,outlets,headline,summary"] + rows.map {
            [$0.storyID, $0.engine.rawValue, "\($0.words)", "\($0.passed)", q($0.issues.joined(separator: "; ")),
             String(format: "%.2f", $0.seconds), "\($0.outlets)", q($0.headline), q($0.body)].joined(separator: ",")
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("summary-check.csv")
        return (try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)) != nil ? url : nil
    }
}
