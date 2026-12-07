import SwiftUI
import UIKit
import Combine
import MetricKit
import BackgroundTasks
import AppIntents
import WidgetKit
import UserNotifications
import LumenCore

@main
struct LumenApp: App {
    @State private var model = AppModel()
    @State private var posture = PostureModel()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Collects crash, hang and disk-write diagnostics from iOS into a local folder. Nothing is
        // uploaded; the user can share them from Settings > Diagnostics.
        DiagnosticsCollector.shared.start()
    }

    nonisolated static let refreshTaskID = "app.lumen.refresh"   // also listed in Info.plist BGTaskSchedulerPermittedIdentifiers

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(posture)
                .task { await model.launch() }
                .onOpenURL { url in DeepLink.handle(url, model: model) }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                    model.trimMemory()
                }
        }
        .backgroundTask(.appRefresh(Self.refreshTaskID)) { [model] in
            // iOS decides when this runs (typically every 15-60+ minutes, based on usage). Honest limit:
            // without a push server there is no instant breaking-news alert.
            // Fail-safe budget: iOS allows ~30 s and kills apps that overrun, which also lowers how
            // often it grants future refreshes. Stop starting fetches after 22 s; the work checks
            // for cancellation and saves what it has.
            Self.scheduleRefresh()
            await model.refresh(background: true, budget: 22)
            await WidgetBridge.publish(model: model)
            await LocalAlerts.notifyFollowedUpdates(model: model)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                // Keep this handler instant: iOS kills apps that block the main thread while moving
                // to the background (0x8BADF00D). The work runs in a task, covered by background time.
                Self.scheduleRefresh()
                let bg = UIApplication.shared.beginBackgroundTask(withName: "save")
                Task {
                    await model.persistNow()           // saves settings changed via bindings, trims growth
                    await WidgetBridge.publish(model: model)
                    UIApplication.shared.endBackgroundTask(bg)
                }
            }
        }
    }

    nonisolated static func scheduleRefresh() {   // BGTaskScheduler is thread-safe; called from the background task too
        let req = BGAppRefreshTaskRequest(identifier: Self.refreshTaskID)
        req.earliestBeginDate = Date(timeIntervalSinceNow: 20 * 60)
        try? BGTaskScheduler.shared.submit(req)
    }
}

enum DeepLink {
    /// lumen://story/<id>, lumen://rush
    @MainActor static func handle(_ url: URL, model: AppModel) {
        // Only our own scheme and known routes; anything else is ignored rather than guessed at.
        guard url.scheme == "lumen", ["story", "rush"].contains(url.host ?? ""), url.absoluteString.count < 512 else { return }
        // Routing state lives in HomeView; Phase 2 adds a Router object. For now, refresh ensures freshness.
        Task { await model.refresh() }
    }
}

/// Writes a compact, non-sensitive payload to the App Group container for widgets.
enum WidgetBridge {
    static var appGroup: String { Bundle.main.object(forInfoDictionaryKey: "LumenAppGroup") as? String ?? "" }
    struct Item: Codable { let id: String; let headline: String; let publisher: String; let topic: String?; let updated: Date }

    @MainActor static func publish(model: AppModel) async {
        #if FREE_PROVISIONING
        // Free Apple ID: no App Group, so the widget can't read our data. It fetches verified feeds itself.
        WidgetCenter.shared.reloadAllTimelines()
        return
        #else
        let items = model.ranked.prefix(8).map {
            Item(id: $0.story.id, headline: $0.story.representativeTitle,
                 publisher: model.articles(of: $0.story).first.map { model.publisherName($0.publisherID) } ?? "",
                 topic: $0.story.topics.first?.rawValue, updated: $0.story.lastUpdatedAt)
        }
        guard let dir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup),
              let data = try? JSONEncoder().encode(Array(items)) else { return }
        try? data.write(to: dir.appendingPathComponent("widget_headlines.json"), options: .atomic)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }
}

/// Local notifications for stories the user follows, generated on-device after a background refresh.
enum LocalAlerts {
    @MainActor static func notifyFollowedUpdates(model: AppModel) async {
        let followed = model.library.prefs.followedStoryIDs
        guard !followed.isEmpty, model.recovery == .normal, model.library.settings.alertsForFollowed,
              !AlertScheduler.isQuietTime(model.library.settings) else { return }
        let center = UNUserNotificationCenter.current()
        // Fail-safe: at most 3 alerts per refresh, so a bug or a feed flood can never spam the user.
        let updated = model.stories
            .filter { followed.contains($0.id) && $0.lastUpdatedAt > (model.lastRefresh ?? .distantPast).addingTimeInterval(-3600) }
            .sorted { $0.lastUpdatedAt > $1.lastUpdatedAt }
            .prefix(3)
        for s in updated {
            let content = UNMutableNotificationContent()
            content.title = "Update"
            content.body = s.representativeTitle
            content.threadIdentifier = s.id
            content.interruptionLevel = .passive
            try? await center.add(UNNotificationRequest(identifier: "upd-\(s.id)-\(Int(s.lastUpdatedAt.timeIntervalSince1970))", content: content, trigger: nil))
        }
    }
}

// MARK: - Siri / Shortcuts / Spotlight

struct OpenRushIntent: AppIntent {
    static let title: LocalizedStringResource = "Catch me up"
    static let description = IntentDescription("Opens a timed catch-up of the last 24 hours of news.")
    static let openAppWhenRun = true
    @MainActor func perform() async throws -> some IntentResult & OpensIntent {
        .result(opensIntent: OpenURLIntent(URL(string: "lumen://rush")!))
    }
}

struct LumenShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: OpenRushIntent(), phrases: ["Catch me up with \(.applicationName)", "What did I miss in \(.applicationName)"],
                    shortTitle: "Catch me up", systemImageName: "bolt.fill")
    }
}
