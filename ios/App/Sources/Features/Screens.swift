import SwiftUI
import LumenCore
import LumenDesign

// MARK: - Root: five destinations (Home, Discover, Ask, Saved, You)

struct RootView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        Group {
            if !model.library.onboarded {
                OnboardingView()
            } else {
                TabView {
                    Tab("Home", systemImage: "newspaper") { HomeView() }
                    Tab("Discover", systemImage: "globe.americas") { NavigationStack { DiscoverView() } }
                    Tab("Ask", systemImage: "apple.intelligence") { NavigationStack { AskView() } }
                    Tab("Saved", systemImage: "bookmark") { NavigationStack { SavedView() } }
                    Tab("You", systemImage: "person.crop.circle") { NavigationStack { SettingsView() } }
                }
                .tabBarMinimizeBehavior(.onScrollDown)
            }
        }
        .tint(Theme.accent)
    }
}

// MARK: - Onboarding: interests, countries, then a 10-card swipe to warm up the profile

struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @State private var topics: Set<Topic> = []
    @State private var countries: Set<String> = [Locale.current.region?.identifier ?? "US"]
    let markets = ["US", "GB", "AU", "IN", "CA", "NZ", "SG", "DE", "FR", "IE"]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Tokens.Space.xxl) {
                    Text("Your news, understood in a minute.").textStyle(Tokens.Typography.display)
                    Text("Everything is learned and kept on this iPhone. Nothing about what you read is sent to us.")
                        .textStyle(Tokens.Typography.body).foregroundStyle(Theme.inkSecondary)
                    Text("What do you care about?").textStyle(Tokens.Typography.headlineSm)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: Tokens.Space.md)], spacing: Tokens.Space.md) {
                        ForEach(Topic.allCases.filter { $0 != .local }, id: \.self) { t in
                            let on = topics.contains(t)
                            Button { if on { topics.remove(t) } else { topics.insert(t) } } label: {
                                Text(t.rawValue.capitalized).textStyle(Tokens.Typography.label)
                                    .frame(maxWidth: .infinity, minHeight: 56)
                                    .foregroundStyle(on ? .white : Theme.ink)
                                    .background(on ? Theme.topic(t) : Theme.surface, in: .rect(cornerRadius: Tokens.Radius.md))
                            }
                            .accessibilityAddTraits(on ? .isSelected : [])
                            .sensoryFeedback(.selection, trigger: on)
                        }
                    }
                    Text("Your editions").textStyle(Tokens.Typography.headlineSm)
                    FlowChips(items: markets, selected: $countries) { Locale.current.localizedString(forRegionCode: $0) ?? $0 }
                }
                .padding(Tokens.Space.xl)
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    model.completeOnboarding(topics: topics, countries: Array(countries))
                } label: { Text("Start reading").frame(maxWidth: .infinity) }
                    .buttonStyle(.glassProminent).controlSize(.extraLarge).padding(Tokens.Space.xl)
                    .disabled(topics.count < 1)
            }
            .background(Theme.canvas)
        }
    }
}

struct FlowChips: View {
    let items: [String]
    @Binding var selected: Set<String>
    let label: (String) -> String
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: Tokens.Space.sm)], spacing: Tokens.Space.sm) {
            ForEach(items, id: \.self) { item in
                let on = selected.contains(item)
                Button { if on { selected.remove(item) } else { selected.insert(item) } } label: {
                    Label(label(item), systemImage: on ? "checkmark" : "plus").textStyle(Tokens.Typography.label)
                        .frame(maxWidth: .infinity, minHeight: Tokens.Layout.minTapTarget)
                }
                .buttonStyle(.glass)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}

// MARK: - Discover: countries, topics, finance

struct DiscoverView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        List {
            Section("Finance") { NavigationLink("Markets & business news") { FinanceView() } }
            Section("By country (story counts, last 72 h)") {
                let counts = Dictionary(grouping: model.stories.flatMap { $0.countryCodes }, by: { $0 }).mapValues(\.count)
                ForEach(Array(counts.sorted { $0.value > $1.value }.prefix(20)), id: \.key) { entry in
                    LabeledContent(Locale.current.localizedString(forRegionCode: entry.key) ?? entry.key, value: "\(entry.value)")
                }
            }
            Section("Topics") {
                ForEach(Topic.allCases, id: \.self) { t in
                    LabeledContent(t.rawValue.capitalized, value: "\(model.stories.filter { $0.topics.contains(t) }.count)")
                }
            }
        }
        .navigationTitle("Discover")
    }
}

struct FinanceView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        List {
            Section {
                Label("Live prices need a licensed market-data source. Business and economy news below is fully available.",
                      systemImage: "chart.line.uptrend.xyaxis")
                    .textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkSecondary)
            }
            Section("Business & economy") {
                ForEach(model.feed(for: .finance), id: \.story.id) { item in
                    Text(item.story.representativeTitle).textStyle(Tokens.Typography.body)
                }
            }
        }
        .navigationTitle("Finance")
    }
}

// MARK: - Ask (on-device companion)

struct AskView: View {
    @Environment(AppModel.self) private var model
    @State private var question = ""
    @State private var answer: String?
    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.lg) {
            if let answer { ScrollView { Text(answer).textStyle(Tokens.Typography.body) } }
            else {
                Text("Ask about today's news. Answers come only from stories on your iPhone, with sources.")
                    .textStyle(Tokens.Typography.body).foregroundStyle(Theme.inkSecondary)
            }
            Spacer()
            HStack {
                TextField("What happened today?", text: $question).textFieldStyle(.roundedBorder).submitLabel(.send)
                    .onSubmit { Task { answer = await Companion.answer(question, model: model) } }
            }
        }
        .padding(Tokens.Space.xl)
        .navigationTitle("Ask")
    }
}

// MARK: - Saved

struct SavedView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    var body: some View {
        List {
            Section("Read later") {
                ForEach(model.library.readLater, id: \.self) { id in
                    if let s = model.stories.first(where: { $0.id == id }) { Text(s.representativeTitle) }
                }
            }
            Section("Bookmarks") {
                ForEach(model.library.bookmarks) { b in
                    Button(b.headline) { if let u = model.safeURL(b.url) { openURL(u) } }
                }
            }
        }
        .overlay { if model.library.bookmarks.isEmpty && model.library.readLater.isEmpty {
            ContentUnavailableView("Nothing saved yet", systemImage: "bookmark", description: Text("Swipe right in Rush or tap the bookmark on any story."))
        } }
        .navigationTitle("Saved")
    }
}

// MARK: - Settings (controls that change behaviour immediately)

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmReset = false
    var body: some View {
        @Bindable var m = model
        Form {
            Section("Personalisation") {
                Toggle("Learn from my reading", isOn: Binding(get: { !m.library.profile.isPaused },
                                                             set: { m.library.profile.isPaused = !$0; m.rerank() }))
                LabeledContent("Local vs world") {
                    Slider(value: $m.library.prefs.localVsWorld, in: 0...1) { Text("Local vs world") }
                        .onChange(of: m.library.prefs.localVsWorld) { m.rerank() }
                }
                LabeledContent("Discovery") {
                    Slider(value: $m.library.prefs.discovery, in: 0...0.5) { Text("Discovery") }
                        .onChange(of: m.library.prefs.discovery) { m.rerank() }
                }
                Toggle("Hide sensitive topics", isOn: $m.library.prefs.hideSensitive).onChange(of: m.library.prefs.hideSensitive) { m.rerank() }
                Button("Reset what Lumen has learned", role: .destructive) { m.library.profile.reset(); m.rerank() }
            }
            Section {
                NavigationLink("AI status") { AIStatusView() }
                Picker("Mode", selection: $m.library.aiMode) { ForEach(AIMode.allCases, id: \.self) { Text($0.title).tag($0) } }
                    .onChange(of: m.library.aiMode) { _, new in m.allowPrivateCloudCompute = (new == .enhanced) }
                NavigationLink("News DNA") { NewsDNAView() }
            } header: { Text("Intelligence") } footer: {
                Text(m.library.aiMode.explanation + " Lumen has no servers of its own.")
            }
            Section {
                NavigationLink("Diagnostics") { DiagnosticsView() }
                Button("Clear cached news") { Task { await m.clearCachedNews() } }
                Button("Reset everything", role: .destructive) { confirmReset = true }
            } header: { Text("Data & privacy") } footer: {
                Text("Clearing cached news keeps your bookmarks, settings and what Lumen has learned. Reset everything erases all of it.")
            }
            Section("About") {
                LabeledContent("Sources", value: "\(m.activeFeeds.count) feeds")
                if let r = m.lastRefresh { LabeledContent("Last updated") { Text(r, format: .relative(presentation: .named)) } }
            }
        }
        .navigationTitle("You")
        .confirmationDialog("Erase bookmarks, settings, reading history and cached news from this iPhone?",
                            isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Reset everything", role: .destructive) { Task { await model.eraseEverything() } }
            Button("Cancel", role: .cancel) {}
        }
    }
}

// MARK: - AI status (spec §4): what this iPhone can do, in plain words

struct AIStatusView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let caps = model.capabilities
        List {
            Section("This iPhone") {
                LabeledContent("Apple Intelligence", value: modelText(caps.onDeviceModel))
                LabeledContent("Languages for AI summaries", value: caps.onDeviceModelLanguages.isEmpty ? "None" : caps.onDeviceModelLanguages.sorted().joined(separator: ", "))
                LabeledContent("Smart story grouping", value: caps.embeddingLanguages.isEmpty ? "Basic" : "Enhanced")
                LabeledContent("Temperature", value: caps.thermal >= .serious ? "Warm: AI paused in background" : "Normal")
                LabeledContent("Low Power Mode", value: caps.lowPowerMode ? "On" : "Off")
            }
            Section("Works offline") {
                Label("Reading saved and cached stories", systemImage: "checkmark")
                Label("Summaries already prepared", systemImage: "checkmark")
                Label("Ask about stories on this iPhone", systemImage: caps.onDeviceModel == .available ? "checkmark" : "xmark")
                Label("New stories need the internet", systemImage: "wifi")
            }
            Section("Privacy") {
                Text("Your reading, interests and questions stay on this iPhone. Fetching news contacts publishers directly. " +
                     (model.library.aiMode == .enhanced ? "Private Cloud Compute may be used for long questions." : "No cloud AI is used."))
                    .textStyle(Tokens.Typography.meta)
            }
        }
        .navigationTitle("AI status")
    }

    func modelText(_ a: DeviceCapabilities.ModelAvailability) -> String {
        switch a {
        case .available: "Ready"
        case .deviceNotEligible: "Not available on this iPhone"
        case .notEnabled: "Turned off in Settings"
        case .modelNotReady: "Getting ready"
        case .unavailable: "Unavailable"
        }
    }
}

// MARK: - News DNA (spec §16)

struct NewsDNAView: View {
    @Environment(AppModel.self) private var model
    let dialTopics: [Topic] = [.technology, .business, .economy, .politics, .science, .health, .entertainment, .sport, .world, .local, .climate, .culture]
    var body: some View {
        @Bindable var m = model
        Form {
            Section("Profiles") {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(NewsDNA.presets, id: \.name) { p in
                            Button(p.name) { m.library.dna = p; m.rerank() }
                                .buttonStyle(.glass)
                        }
                    }
                }
            }
            Section("Topics") {
                ForEach(dialTopics, id: \.self) { t in
                    LabeledContent(t.rawValue.capitalized) {
                        Slider(value: Binding(get: { m.library.dna.topicDial[t.rawValue] ?? 0 },
                                              set: { m.library.dna.topicDial[t.rawValue] = $0; m.rerank() }), in: -1...1)
                    }
                }
            }
            Section("Balance") {
                dial("Local \u{2194} International", \.localVsWorld, low: "International", high: "Local")
                dial("Familiar \u{2194} New", \.discovery, low: "Familiar", high: "Discover")
                dial("My interests \u{2194} What matters most", \.importanceVsPersonal, low: "Mine", high: "Important")
                dial("Short \u{2194} Detailed", \.depth, low: "Short", high: "Detailed")
                dial("Breaking \u{2194} Analysis", \.breakingVsAnalysis, low: "Breaking", high: "Analysis")
                dial("Publisher variety", \.publisherDiversity, low: "Relaxed", high: "Mixed")
            }
            Section {
                Toggle("Pause learning", isOn: Binding(get: { m.library.profile.isPaused }, set: { m.library.profile.isPaused = $0 }))
                Button("Reset my recommendations", role: .destructive) { m.library.profile.reset(); m.library.dna = NewsDNA(name: "My News"); m.rerank() }
            }
        }
        .navigationTitle("News DNA")
    }

    func dial(_ title: String, _ kp: WritableKeyPath<NewsDNA, Double>, low: String, high: String) -> some View {
        VStack(alignment: .leading) {
            Text(title).textStyle(Tokens.Typography.label)
            Slider(value: Binding(get: { model.library.dna[keyPath: kp] }, set: { model.library.dna[keyPath: kp] = $0; model.rerank() })) {
                Text(title)
            } minimumValueLabel: { Text(low).font(.caption2) } maximumValueLabel: { Text(high).font(.caption2) }
        }
    }
}
