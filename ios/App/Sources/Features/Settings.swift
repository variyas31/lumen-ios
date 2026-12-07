import SwiftUI
import UIKit
import WidgetKit
import UserNotifications
import LumenCore
import LumenDesign

// MARK: - Settings tab: every control here changes real behaviour, in plain words.

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section {
                NavigationLink { YouSettings() } label: {
                    HStack(spacing: Tokens.Space.md) {
                        Image(systemName: "person.crop.circle.fill").font(.system(size: 44)).foregroundStyle(Theme.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.library.settings.displayName.isEmpty ? "You" : model.library.settings.displayName)
                                .textStyle(Tokens.Typography.headlineSm)
                            Text(youSummary).textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkSecondary).lineLimit(2)
                        }
                    }
                    .padding(.vertical, Tokens.Space.xs)
                }
            } footer: { Text("No account needed. Everything stays on this iPhone.") }

            Section {
                row("Your feed", "slider.horizontal.3", .indigo) { FeedSettings() }
                row("Reading", "textformat.size", .blue) { ReadingSettings() }
                row("Gestures & feel", "hand.tap", .teal) { FeelSettings() }
                row("Smart summaries", "sparkles", .purple) { SmartSettings() }
                row("Alerts", "bell.badge", .red) { AlertSettings() }
                row("News sources", "dot.radiowaves.up.forward", .orange) { SourcesSettings() }
                row("Widgets", "square.grid.2x2", .green) { WidgetSettings() }
            }
            Section {
                row("Privacy & data", "hand.raised", .gray) { PrivacySettings() }
                row("Help", "questionmark.circle", .cyan) { HelpSettings() }
                row("Troubleshooting", "wrench.and.screwdriver", .brown) { DiagnosticsView() }
            }
            Section {
                LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")
                if let r = model.lastRefresh { LabeledContent("News last updated") { Text(r, format: .relative(presentation: .named)) } }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.canvas)
        .navigationTitle("Settings")
    }

    private var youSummary: String {
        let countries = model.library.prefs.homeCountries.prefix(2).compactMap { Locale.current.localizedString(forRegionCode: $0) }
        let topics = model.library.prefs.followedTopics.count
        return ([countries.joined(separator: ", ")] + ["\(topics) interest\(topics == 1 ? "" : "s")"]).filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func row<D: View>(_ title: String, _ symbol: String, _ color: Color, @ViewBuilder _ destination: @escaping () -> D) -> some View {
        NavigationLink(destination: destination) {
            Label {
                Text(title)
            } icon: {
                Image(systemName: symbol).font(.footnote.weight(.semibold)).foregroundStyle(.white)
                    .frame(width: 28, height: 28).background(color, in: .rect(cornerRadius: 7))
            }
        }
        .accessibilityIdentifier("settings-\(title)")
    }
}

// MARK: You: name, where you are, what you care about

struct YouSettings: View {
    @Environment(AppModel.self) private var model
    let markets = ["US", "GB", "AU", "IN", "CA", "NZ", "SG", "DE", "FR", "IE", "ZA", "AE", "JP", "BR", "MX", "NG", "KE", "PK", "PH", "IT", "ES", "NL"]

    var body: some View {
        @Bindable var m = model
        Form {
            Section("Name") {
                TextField("First name (optional)", text: $m.library.settings.displayName).textContentType(.givenName)
            }
            Section {
                ForEach(m.library.prefs.homeCountries, id: \.self) { c in
                    Text(Locale.current.localizedString(forRegionCode: c) ?? c)
                }
                .onMove { m.library.prefs.homeCountries.move(fromOffsets: $0, toOffset: $1); m.rerank() }
                .onDelete { m.library.prefs.homeCountries.remove(atOffsets: $0); m.rerank() }
                Menu("Add a country") {
                    ForEach(markets.filter { !m.library.prefs.homeCountries.contains($0) }, id: \.self) { c in
                        Button(Locale.current.localizedString(forRegionCode: c) ?? c) { m.library.prefs.homeCountries.append(c); m.rerank() }
                    }
                }
                TextField("City, for Local news", text: $m.library.settings.city).textContentType(.addressCity)
                    .onSubmit { m.rerank() }
            } header: { Text("Where you are") } footer: {
                Text("The first country is your National feed. Drag to reorder, swipe to remove.")
            }
            Section {
                ForEach(Topic.allCases.filter { $0 != .local }, id: \.self) { t in
                    Toggle(t.displayName, isOn: Binding(
                        get: { m.library.prefs.followedTopics.contains(t.rawValue) },
                        set: { on in
                            Haptics.selection()
                            if on { m.library.prefs.followedTopics.insert(t.rawValue) } else { m.library.prefs.followedTopics.remove(t.rawValue) }
                            m.rerank()
                        }))
                }
            } header: { Text("Interests") } footer: {
                Text("Each interest gets its own feed along the top of Feed.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.canvas)
        .navigationTitle("You")
        .toolbar { EditButton() }
        .onDisappear { m.saveLibrary() }
    }
}

// MARK: Your feed: how stories are picked

struct FeedSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var m = model
        Form {
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(NewsDNA.presets, id: \.name) { p in
                            Button(p.name) { Haptics.selection(); m.library.dna = p; m.rerank() }
                                .buttonStyle(.glass)
                                .tint(m.library.dna.name == p.name ? Theme.accent : nil)
                        }
                    }
                }
            } header: { Text("Quick styles") } footer: { Text("A starting point. Fine-tune below.") }

            Section {
                Toggle("Learn from what I read", isOn: Binding(get: { !m.library.profile.isPaused },
                                                             set: { m.library.profile.isPaused = !$0; m.rerank() }))
                slider("More local", "More world", value: $m.library.prefs.localVsWorld, range: 0...1, flipped: true)
                slider("Familiar", "Surprise me", value: $m.library.prefs.discovery, range: 0...0.5)
                Toggle("Hide upsetting stories unless they're major", isOn: $m.library.prefs.hideSensitive)
                    .onChange(of: m.library.prefs.hideSensitive) { m.rerank() }
            } header: { Text("Balance") } footer: {
                Text("Lumen learns from what you read, save and skip, only on this iPhone.")
            }

            Section("Fine-tune") {
                NavigationLink("Topics, depth and variety") { FineTuneView() }
            }

            if !m.library.prefs.mutedPublishers.isEmpty {
                Section("Outlets you've hidden") {
                    ForEach(Array(m.library.prefs.mutedPublishers).sorted(), id: \.self) { p in
                        HStack {
                            Text(m.publisherName(p))
                            Spacer()
                            Button("Show again") { m.library.prefs.mutedPublishers.remove(p); m.rerank() }
                        }
                    }
                }
            }
            Section {
                Button("Forget what Lumen has learned", role: .destructive) {
                    Haptics.warning()
                    m.library.profile.reset(); m.library.dna = NewsDNA(name: "My News"); m.rerank()
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.canvas)
        .navigationTitle("Your feed")
        .onDisappear { m.saveLibrary() }
    }

    private func slider(_ low: String, _ high: String, value: Binding<Double>, range: ClosedRange<Double>, flipped: Bool = false) -> some View {
        VStack(alignment: .leading) {
            Slider(value: flipped ? Binding(get: { range.upperBound - value.wrappedValue }, set: { value.wrappedValue = range.upperBound - $0 }) : value,
                   in: range) { Text("\(low) or \(high)") } minimumValueLabel: { Text(low).font(.caption) } maximumValueLabel: { Text(high).font(.caption) }
                .onChange(of: value.wrappedValue) { model.rerank() }
        }
    }
}

struct FineTuneView: View {
    @Environment(AppModel.self) private var model
    let dialTopics: [Topic] = [.technology, .business, .economy, .politics, .science, .health, .entertainment, .sport, .world, .local, .climate, .culture]
    var body: some View {
        Form {
            Section {
                ForEach(dialTopics, id: \.self) { t in
                    VStack(alignment: .leading) {
                        Text(t.displayName).textStyle(Tokens.Typography.label)
                        Slider(value: Binding(get: { model.library.dna.topicDial[t.rawValue] ?? 0 },
                                              set: { model.library.dna.topicDial[t.rawValue] = $0; model.rerank() }), in: -1...1) {
                            Text(t.displayName)
                        } minimumValueLabel: { Text("Less").font(.caption2) } maximumValueLabel: { Text("More").font(.caption2) }
                    }
                }
            } header: { Text("Topics") }
            Section("Style") {
                dial(\.importanceVsPersonal, low: "My interests", high: "What matters most")
                dial(\.depth, low: "Short", high: "In depth")
                dial(\.breakingVsAnalysis, low: "Breaking news", high: "Explainers")
                dial(\.publisherDiversity, low: "Few outlets", high: "Many outlets")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.canvas)
        .navigationTitle("Fine-tune")
        .onDisappear { model.saveLibrary() }
    }

    func dial(_ kp: WritableKeyPath<NewsDNA, Double>, low: String, high: String) -> some View {
        Slider(value: Binding(get: { model.library.dna[keyPath: kp] }, set: { model.library.dna[keyPath: kp] = $0; model.rerank() })) {
            Text("\(low) or \(high)")
        } minimumValueLabel: { Text(low).font(.caption2) } maximumValueLabel: { Text(high).font(.caption2) }
    }
}

// MARK: Reading

struct ReadingSettings: View {
    @Environment(AppModel.self) private var model
    let languages = ["", "en", "hi", "es", "fr", "de", "it", "pt", "ja", "zh", "ko"]

    var body: some View {
        @Bindable var m = model
        Form {
            Section {
                Picker("Text size", selection: $m.library.settings.textSize) {
                    Text("Same as iPhone").tag(ReaderSettings.TextSize.system)
                    Text("Smaller").tag(ReaderSettings.TextSize.smaller)
                    Text("Larger").tag(ReaderSettings.TextSize.larger)
                    Text("Largest").tag(ReaderSettings.TextSize.largest)
                }
                Picker("Appearance", selection: $m.library.settings.appearance) {
                    Text("Same as iPhone").tag(ReaderSettings.Appearance.system)
                    Text("Light").tag(ReaderSettings.Appearance.light)
                    Text("Dark").tag(ReaderSettings.Appearance.dark)
                }
            } header: { Text("Look") }
            Section {
                Picker("Photos", selection: $m.library.settings.photos) {
                    Text("Always").tag(ReaderSettings.Photos.always)
                    Text("On Wi-Fi only").tag(ReaderSettings.Photos.wifiOnly)
                    Text("Never").tag(ReaderSettings.Photos.never)
                }
                Toggle("Show the next headline at the bottom", isOn: $m.library.settings.showUpNext)
                    .accessibilityIdentifier("upNextToggle")
            } header: { Text("Stories") } footer: {
                Text("Photos only appear from outlets that allow it, credited to them. Outlets you add yourself in News sources show photos too.")
            }
            Section {
                Picker("Summary style", selection: $m.library.settings.length) {
                    Text("60-second read").tag(ReaderSettings.Length.standard)
                    Text("Quick (one sentence)").tag(ReaderSettings.Length.short)
                    Text("Detailed").tag(ReaderSettings.Length.detailed)
                    Text("Bullet points").tag(ReaderSettings.Length.bullets)
                    Text("Simple words").tag(ReaderSettings.Length.simple)
                    Text("Learn from me").tag(ReaderSettings.Length.automatic)
                }
                .accessibilityIdentifier("summaryStylePicker")
                Picker("Summary language", selection: $m.library.settings.summaryLanguage) {
                    ForEach(languages, id: \.self) { code in
                        Text(code.isEmpty ? "Same as iPhone" : (Locale.current.localizedString(forLanguageCode: code) ?? code)).tag(code)
                    }
                }
            } header: { Text("Summaries") } footer: {
                Text("\"Learn from me\" gives shorter summaries when you skim and longer ones when you read closely. Pinch any story to change it there and then.")
            }
            Section {
                Toggle("Open articles inside Lumen", isOn: $m.library.settings.openLinksInApp)
            } footer: { Text("Off opens them in Safari.") }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.canvas)
        .navigationTitle("Reading")
        .onDisappear { m.saveLibrary() }
    }
}

// MARK: Gestures & feel

struct FeelSettings: View {
    @Environment(AppModel.self) private var model
    @State private var showTips = false
    var body: some View {
        @Bindable var m = model
        Form {
            Section {
                Toggle("Haptics", isOn: $m.library.settings.haptics)
                Toggle("Reduce motion", isOn: $m.library.settings.reduceMotion)
            } footer: { Text("Haptics are the small taps you feel when you swipe, save or like.") }
            Section("Gestures") {
                ForEach(GestureTip.all) { tip in
                    Label { VStack(alignment: .leading) { Text(tip.title); Text(tip.detail).font(.footnote).foregroundStyle(Theme.inkSecondary) } }
                        icon: { Image(systemName: tip.symbol) }
                }
                Button("Show the gesture tips again") { showTips = true }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.canvas)
        .navigationTitle("Gestures & feel")
        .sheet(isPresented: $showTips) { GestureTipsView { showTips = false } }
        .onDisappear { m.saveLibrary() }
    }
}

// MARK: Smart summaries (AI) in plain words

struct SmartSettings: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var m = model
        let caps = model.capabilities
        Form {
            Section {
                Picker("How summaries are made", selection: $m.library.aiMode) {
                    ForEach(AIMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                .onChange(of: m.library.aiMode) { _, new in m.allowPrivateCloudCompute = (new == .enhanced); m.saveLibrary() }
            } footer: { Text(m.library.aiMode.explanation) }

            Section("This iPhone") {
                LabeledContent("Apple Intelligence", value: modelText(caps.onDeviceModel))
                LabeledContent("Summary languages", value: caps.onDeviceModelLanguages.isEmpty ? "None" : caps.onDeviceModelLanguages.sorted().compactMap { Locale.current.localizedString(forLanguageCode: $0) }.joined(separator: ", "))
                if caps.thermal >= .serious { Label("Your iPhone is warm, so summaries pause in the background.", systemImage: "thermometer.sun") }
                if caps.lowPowerMode { Label("Low Power Mode is on, so Lumen does less in the background.", systemImage: "battery.25") }
                if model.recovery > .normal { Label("Paused for now after a problem. See Troubleshooting.", systemImage: "lifepreserver") }
                if let problem = model.lastModelProblem { Label(problem, systemImage: "exclamationmark.bubble") }
            }
            Section("Works without internet") {
                Label("Reading stories already downloaded", systemImage: "checkmark")
                Label("Summaries already made", systemImage: "checkmark")
                Label("Asking about stories on this iPhone", systemImage: caps.onDeviceModel == .available ? "checkmark" : "xmark")
                Label("Getting new stories needs the internet", systemImage: "wifi")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.canvas)
        .navigationTitle("Smart summaries")
    }

    func modelText(_ a: DeviceCapabilities.ModelAvailability) -> String {
        switch a {
        case .available: "Ready"
        case .deviceNotEligible: "Not on this iPhone (key sentences are used instead)"
        case .notEnabled: "Turned off in iPhone Settings"
        case .modelNotReady: "Downloading, try again later"
        case .unavailable: "Not available right now"
        }
    }
}

// MARK: Alerts

struct AlertSettings: View {
    @Environment(AppModel.self) private var model
    @State private var permissionDenied = false

    var body: some View {
        @Bindable var m = model
        Form {
            Section {
                Toggle("Updates on stories I follow", isOn: $m.library.settings.alertsForFollowed)
            } footer: { Text("Follow a story by pressing and holding it, or with the bell in the full story. Up to 3 alerts at a time, made on this iPhone.") }
            Section {
                Toggle("Daily catch-up reminder", isOn: $m.library.settings.dailyBriefing)
                if m.library.settings.dailyBriefing {
                    DatePicker("Time", selection: Binding(
                        get: { Calendar.current.date(from: DateComponents(hour: m.library.settings.briefingHour, minute: m.library.settings.briefingMinute)) ?? Date() },
                        set: { d in
                            let c = Calendar.current.dateComponents([.hour, .minute], from: d)
                            m.library.settings.briefingHour = c.hour ?? 8; m.library.settings.briefingMinute = c.minute ?? 0
                        }), displayedComponents: .hourAndMinute)
                }
                Toggle("Quiet at night (10 pm to 7 am)", isOn: $m.library.settings.quietAtNight)
            }
            if permissionDenied {
                Section {
                    Label("Notifications are off for Lumen in iPhone Settings.", systemImage: "bell.slash")
                    Button("Open iPhone Settings") {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
                    }
                }
            }
            Section {
                Text("Without a server, iPhone decides when Lumen can check for news in the background (usually every 15 to 60 minutes), so alerts aren't instant.")
                    .font(.footnote).foregroundStyle(Theme.inkSecondary)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.canvas)
        .navigationTitle("Alerts")
        .onChange(of: m.library.settings.alertsForFollowed) { apply() }
        .onChange(of: m.library.settings.dailyBriefing) { apply() }
        .onChange(of: m.library.settings.briefingHour) { apply() }
        .onChange(of: m.library.settings.briefingMinute) { apply() }
        .onDisappear { m.saveLibrary() }
    }

    private func apply() {
        Task {
            let ok = await AlertScheduler.apply(model.library.settings)
            permissionDenied = !ok
        }
    }
}

enum AlertScheduler {
    static let briefingID = "daily-briefing"

    /// Asks permission when an alert is first switched on, and (re)schedules the daily reminder.
    @MainActor static func apply(_ s: ReaderSettings) async -> Bool {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [briefingID])
        guard s.alertsForFollowed || s.dailyBriefing else { return true }
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        guard granted else { return false }
        if s.dailyBriefing {
            let content = UNMutableNotificationContent()
            content.title = "Your catch-up is ready"
            content.body = "The most important stories since yesterday, in the time you have."
            content.userInfo = ["url": "lumen://rush"]
            let trigger = UNCalendarNotificationTrigger(dateMatching: DateComponents(hour: s.briefingHour, minute: s.briefingMinute), repeats: true)
            try? await center.add(UNNotificationRequest(identifier: briefingID, content: content, trigger: trigger))
        }
        return true
    }

    static func isQuietTime(_ s: ReaderSettings, now: Date = Date()) -> Bool {
        guard s.quietAtNight else { return false }
        let h = Calendar.current.component(.hour, from: now)
        return h >= 22 || h < 7
    }
}

// MARK: News sources

struct SourcesSettings: View {
    @Environment(AppModel.self) private var model
    @State private var link = ""
    @State private var adding = false
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                ForEach(model.builtInSources) { f in
                    Toggle(isOn: Binding(get: { !model.library.disabledFeedIDs.contains(f.id) },
                                         set: { model.setSource(f, enabled: $0) })) {
                        VStack(alignment: .leading) {
                            Text(model.publisherName(f.publisherID))
                            if let h = model.feedHealth[f.id], h.paused != nil || h.consecutiveFailures > 2 {
                                Text("Having trouble updating").font(.caption).foregroundStyle(Theme.breaking)
                            }
                        }
                    }
                }
            } header: { Text("Included") } footer: {
                Text("Outlets whose terms let Lumen show and summarise their news.")
            }

            if !model.suggestedOutlets.isEmpty {
                Section {
                    NavigationLink { PopularOutletsView() } label: {
                        LabeledContent("Popular outlets", value: "\(Set(model.suggestedOutlets.map(\.publisherID)).count) to add")
                    }
                    let home = model.library.prefs.homeCountries.first ?? "US"
                    let preset = model.presetOutlets(countries: [home], topics: Set(model.library.prefs.followedTopics.compactMap(Topic.init(rawValue:))))
                    if !preset.isEmpty {
                        Button("Add the main outlets for \(Locale.current.localizedString(forRegionCode: home) ?? home)") {
                            Haptics.success(); model.addOutlets(preset)
                        }
                    }
                } header: { Text("Popular outlets") } footer: {
                    Text("These outlets allow personal reading of their feeds. Adding one makes it your own feed: you'll see their headlines, photos and summaries on this iPhone, always linked to their site.")
                }
            }

            let mine = model.library.userFeeds
            if !mine.isEmpty {
                Section("Added by you") {
                    ForEach(mine) { f in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.publisherName(f.publisherID))
                            if let t = f.topicHint { Text(t.displayName).font(.caption).foregroundStyle(Theme.inkSecondary) }
                        }
                    }
                        .onDelete { idx in for i in idx { model.removeUserFeed(mine[i]) } }
                }
            }

            Section {
                TextField("Paste a feed link (https://…)", text: $link)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button {
                    adding = true; message = nil
                    Task {
                        let error = await model.addFeed(link: link)
                        adding = false
                        if let error { message = error; Haptics.warning() } else { message = "Added."; link = ""; Haptics.success() }
                    }
                } label: { adding ? AnyView(ProgressView()) : AnyView(Text("Add feed")) }
                .disabled(link.isEmpty || adding)
                if let message { Text(message).font(.footnote).foregroundStyle(message == "Added." ? Theme.accent : Theme.breaking) }
            } header: { Text("Add any news feed") } footer: {
                Text("Most news sites have an RSS feed. Look for \"RSS\" at the bottom of their pages.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.canvas)
        .navigationTitle("News sources")
    }
}

/// Every popular outlet, by country, with search. Each row is one feed (an outlet can have several:
/// top stories, technology, business...).
struct PopularOutletsView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""

    var body: some View {
        let home = model.library.prefs.homeCountries
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let all = model.suggestedOutlets.filter { f in
            q.isEmpty || label(f).lowercased().contains(q) || (f.countryCode.flatMap { Locale.current.localizedString(forRegionCode: $0) } ?? "").lowercased().contains(q)
        }
        let groups = Dictionary(grouping: all) { $0.countryCode ?? "ZZ" }
        let order = groups.keys.sorted { a, b in
            let ia = home.firstIndex(of: a) ?? Int.max, ib = home.firstIndex(of: b) ?? Int.max
            if ia != ib { return ia < ib }
            if groups[a]!.count != groups[b]!.count { return groups[a]!.count > groups[b]!.count }
            return a < b
        }
        List {
            if all.isEmpty {
                ContentUnavailableView.search(text: query)
            }
            ForEach(order, id: \.self) { code in
                let feeds = groups[code]!.sorted { label($0) < label($1) }
                Section {
                    ForEach(feeds) { f in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(model.publisherName(f.publisherID))
                                Text(f.topicHint?.displayName ?? "Top stories").font(.caption).foregroundStyle(Theme.inkSecondary)
                            }
                            Spacer()
                            Button("Add") { Haptics.success(); model.addSuggested(f) }
                                .buttonStyle(.glass)
                                .accessibilityLabel("Add \(label(f))")
                        }
                    }
                } header: {
                    HStack {
                        Text("\(Flag.emoji(code)) \(Locale.current.localizedString(forRegionCode: code) ?? "International")")
                        Spacer()
                        if feeds.count > 1 {
                            Button("Add all") { Haptics.success(); model.addOutlets(feeds) }
                                .font(.footnote.weight(.semibold))
                                .textCase(nil)
                        }
                    }
                }
            }
        }
        .searchable(text: $query, prompt: "Outlet, topic or country")
        .scrollContentBackground(.hidden)
        .background(Theme.canvas)
        .navigationTitle("Popular outlets")
        .animation(.snappy, value: model.suggestedOutlets.count)
    }

    private func label(_ f: FeedSource) -> String {
        model.publisherName(f.publisherID) + " " + (f.topicHint?.displayName ?? "Top stories")
    }
}

// MARK: Widgets

struct WidgetSettings: View {
    var body: some View {
        Form {
            Section("Add a widget") {
                Label("Press and hold an empty part of your Home Screen", systemImage: "1.circle")
                Label("Tap Edit, then Add Widget", systemImage: "2.circle")
                Label("Search for Lumen and pick a size", systemImage: "3.circle")
            }
            Section {
                Button("Refresh widgets now") { Haptics.tap(); WidgetCenter.shared.reloadAllTimelines() }
            } footer: {
                #if FREE_PROVISIONING
                Text("On a free Apple ID, widgets show the top stories from included outlets (not your personal feed), because Apple doesn't let free apps share data with widgets.")
                #else
                Text("Widgets show your top stories and update after Lumen refreshes.")
                #endif
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.canvas)
        .navigationTitle("Widgets")
    }
}

// MARK: Privacy & data

struct PrivacySettings: View {
    @Environment(AppModel.self) private var model
    @State private var confirmReset = false
    @State private var confirmHistory = false
    @State private var exportURL: URL?

    var body: some View {
        Form {
            Section("What Lumen keeps") {
                Label("Your saved stories, interests and settings", systemImage: "iphone")
                Label("What you read and skip, to tune your feed", systemImage: "iphone")
                Label("Recent news from your sources", systemImage: "iphone")
                Text("All of it stays on this iPhone. Lumen has no servers and no accounts. News comes straight from each outlet.")
                    .font(.footnote).foregroundStyle(Theme.inkSecondary)
            }
            Section {
                if let exportURL { ShareLink("Save or share my data", item: exportURL) }
                else { Button("Export my data") { exportURL = model.exportMyData() } }
            } footer: { Text("A readable file with everything Lumen keeps about you.") }
            Section {
                Button("Clear reading history") { confirmHistory = true }
                Button("Clear downloaded news") { Task { await model.clearCachedNews() } }
                Button("Reset everything", role: .destructive) { confirmReset = true }
            } footer: { Text("Clearing history or news keeps your saved stories and settings.") }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.canvas)
        .navigationTitle("Privacy & data")
        .confirmationDialog("Forget what you've read and what Lumen has learned?", isPresented: $confirmHistory, titleVisibility: .visible) {
            Button("Clear reading history", role: .destructive) { Haptics.warning(); model.clearReadingHistory() }
        }
        .confirmationDialog("Erase saved stories, settings, history and news from this iPhone?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Reset everything", role: .destructive) { Haptics.warning(); Task { await model.eraseEverything() } }
        }
    }
}

// MARK: Help

struct HelpSettings: View {
    var body: some View {
        Form {
            Section("How Lumen works") {
                help("Where the news comes from", "Straight from each outlet's public news feed. Every story links to the original.")
                help("How summaries are made", "Your iPhone writes them from the outlets' own text, then checks each sentence against the articles. If it can't, you see key sentences from the articles instead.")
                help("Why a story is in your feed", "The small line under each story says why: an interest you follow, your country, or a big story many outlets are covering.")
                help("Outside My Bubble", "Important stories from topics you don't usually read, so your feed doesn't get narrow.")
                help("Catch me up", "Tell Lumen how much time you have and it picks the most important stories since you last looked.")
            }
            Section("Gestures") {
                ForEach(GestureTip.all) { tip in help(tip.title, tip.detail) }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.canvas)
        .navigationTitle("Help")
    }

    func help(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).textStyle(Tokens.Typography.label)
            Text(text).font(.footnote).foregroundStyle(Theme.inkSecondary)
        }
        .padding(.vertical, 2)
    }
}
