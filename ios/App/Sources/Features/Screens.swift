import SwiftUI
import LumenCore
import LumenDesign

// MARK: - Root: Breef's five places (Feed, Explore, Finance, Saved, Settings)

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var tab = 0
    var body: some View {
        Group {
            if !model.library.onboarded {
                OnboardingView()
            } else {
                TabView(selection: $tab) {
                    Tab("Feed", systemImage: "newspaper", value: 0) { HomeView() }
                    Tab("Explore", systemImage: "magnifyingglass", value: 1) { NavigationStack { ExploreView() } }
                    Tab("Finance", systemImage: "chart.line.uptrend.xyaxis", value: 2) { NavigationStack { FinanceView() } }
                    Tab("Saved", systemImage: "bookmark", value: 3) { NavigationStack { SavedView() } }
                        .badge(model.library.readLater.count)
                    Tab("Settings", systemImage: "gearshape", value: 4) { NavigationStack { SettingsView() } }
                }
                .tabBarMinimizeBehavior(.onScrollDown)
                .onChange(of: tab) { Haptics.selection() }
            }
        }
        .tint(Theme.accent)
        .modifier(AppearanceModifier())
    }
}

// MARK: - Onboarding: interests, countries, then a 10-card swipe to warm up the profile

struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @State private var topics: Set<Topic> = []
    @State private var countries: Set<String> = [Locale.current.region?.identifier ?? "US"]
    @State private var name = ""
    @State private var city = ""
    let markets = ["US", "GB", "AU", "IN", "CA", "NZ", "SG", "DE", "FR", "IE", "ZA", "AE"]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Tokens.Space.xxl) {
                    Image("Wordmark").resizable().scaledToFit().frame(height: 36).accessibilityLabel("Lumen")
                    Text("Your news, understood in a minute.").textStyle(Tokens.Typography.display)
                    Text("Everything is learned and kept on this iPhone. Nothing about what you read is sent to us.")
                        .textStyle(Tokens.Typography.body).foregroundStyle(Theme.inkSecondary)
                    TextField("Your first name (optional)", text: $name).textFieldStyle(.roundedBorder).textContentType(.givenName)
                    Text("What do you care about?").textStyle(Tokens.Typography.headlineSm)
                    Text("Pick at least one. These become feeds along the top. You can change them any time in Settings.")
                        .textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkSecondary)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: Tokens.Space.md)], spacing: Tokens.Space.md) {
                        ForEach(Topic.allCases.filter { $0 != .local }, id: \.self) { t in
                            let on = topics.contains(t)
                            Button { if on { topics.remove(t) } else { topics.insert(t) } } label: {
                                Text(t.displayName).textStyle(Tokens.Typography.label)
                                    .frame(maxWidth: .infinity, minHeight: 56)
                                    .foregroundStyle(on ? .white : Theme.ink)
                                    .background(on ? Theme.topic(t) : Theme.surface, in: .rect(cornerRadius: Tokens.Radius.md))
                            }
                            .accessibilityAddTraits(on ? .isSelected : [])
                            .simultaneousGesture(TapGesture().onEnded { Haptics.selection() })
                        }
                    }
                    Text("Where are you?").textStyle(Tokens.Typography.headlineSm)
                    Text("Your first choice is your National feed.").textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkSecondary)
                    FlowChips(items: markets, selected: $countries) { Locale.current.localizedString(forRegionCode: $0) ?? $0 }
                    TextField("Your city, for Local news (optional)", text: $city).textFieldStyle(.roundedBorder).textContentType(.addressCity)
                }
                .padding(Tokens.Space.xl)
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    Haptics.success()
                    model.library.settings.displayName = name.trimmingCharacters(in: .whitespaces)
                    model.library.settings.city = city.trimmingCharacters(in: .whitespaces)
                    let ordered = ([Locale.current.region?.identifier].compactMap { $0 }.filter(countries.contains)) + countries.sorted().filter { $0 != Locale.current.region?.identifier }
                    model.completeOnboarding(topics: topics, countries: ordered)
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

// MARK: - Explore: search, ask, catch up, topics, developing stories, countries

struct ExploreView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var detail: Story?
    @State private var showCatchUp = false

    var body: some View {
        List {
            if !query.isEmpty {
                let results = model.search(query)
                Section(results.isEmpty ? "No stories match" : "\(results.count) stories") {
                    ForEach(results.prefix(40), id: \.story.id) { r in storyRow(r.story) }
                }
                Section {
                    NavigationLink { AskView(initialQuestion: query) } label: {
                        Label("Ask about \u{201C}\(query)\u{201D}", systemImage: "sparkles")
                    }
                } footer: { Text("Answers only use stories already on your iPhone, with links to each outlet.") }
            } else {
                Section {
                    Button { Haptics.tap(); showCatchUp = true } label: {
                        Label("Catch me up", systemImage: "bolt.fill")
                    }
                    NavigationLink { AskView() } label: { Label("Ask about the news", systemImage: "sparkles") }
                }
                let developing = model.ranked.filter { $0.story.sourceCount >= 3 }.prefix(8)
                if !developing.isEmpty {
                    Section("Developing stories") {
                        ForEach(Array(developing), id: \.story.id) { r in
                            Button { detail = r.story } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(r.story.representativeTitle).textStyle(Tokens.Typography.body).foregroundStyle(Theme.ink)
                                    Text("\(r.story.sourceCount) updates · timeline inside").textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkTertiary)
                                }
                            }
                            .swipeActions { Button { model.toggleFollow(r.story) } label: { Label("Follow", systemImage: "bell") }.tint(Theme.accent) }
                        }
                    }
                }
                Section("Topics") {
                    ForEach(Topic.allCases.filter { $0 != .local }, id: \.self) { t in
                        let following = model.library.prefs.followedTopics.contains(t.rawValue)
                        NavigationLink { StoryList(title: t.displayName, items: model.feed(.topic(t))) } label: {
                            LabeledContent(t.displayName, value: "\(model.feed(.topic(t)).count)")
                        }
                        .swipeActions {
                            Button {
                                Haptics.tap()
                                if following { model.library.prefs.followedTopics.remove(t.rawValue) } else { model.library.prefs.followedTopics.insert(t.rawValue) }
                                model.saveLibrary(); model.rerank()
                            } label: { Label(following ? "Unfollow" : "Follow", systemImage: following ? "minus" : "plus") }
                                .tint(following ? .gray : Theme.accent)
                        }
                    }
                }
                Section("Around the world") {
                    let counts = Dictionary(grouping: model.stories.flatMap { $0.countryCodes }, by: { $0 }).mapValues(\.count)
                    ForEach(Array(counts.sorted { $0.value > $1.value }.prefix(20)), id: \.key) { entry in
                        let name = Locale.current.localizedString(forRegionCode: entry.key) ?? entry.key
                        NavigationLink {
                            StoryList(title: name, items: model.ranked.filter { $0.story.countryCodes.contains(entry.key) })
                        } label: { LabeledContent(name, value: "\(entry.value)") }
                    }
                }
            }
        }
        .searchable(text: $query, prompt: "Search stories, people, places")
        .navigationTitle("Explore")
        .sheet(item: $detail) { StoryDetailView(story: $0) }
        .fullScreenCover(isPresented: $showCatchUp) { RushView() }
    }

    func storyRow(_ s: Story) -> some View {
        Button { detail = s } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(s.representativeTitle).textStyle(Tokens.Typography.body).foregroundStyle(Theme.ink)
                Text(s.lastUpdatedAt, format: .relative(presentation: .named)).textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkTertiary)
            }
        }
    }
}

/// A simple list of stories (a topic, a country), each opening the full story.
struct StoryList: View {
    @Environment(AppModel.self) private var model
    let title: String
    let items: [RankedStory]
    @State private var detail: Story?
    var body: some View {
        List(items.prefix(60), id: \.story.id) { r in
            Button { detail = r.story } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(r.story.representativeTitle).textStyle(Tokens.Typography.body).foregroundStyle(Theme.ink)
                    Text("\(r.story.publisherCount) outlet\(r.story.publisherCount == 1 ? "" : "s") · \(r.story.lastUpdatedAt.formatted(.relative(presentation: .named)))")
                        .textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkTertiary)
                }
            }
            .swipeActions(edge: .leading) { Button { Haptics.success(); model.toggleBookmark(r.story) } label: { Label("Save", systemImage: "bookmark") }.tint(Theme.accent) }
            .swipeActions(edge: .trailing) { Button { Haptics.tap(); model.addToReadLater(r.story) } label: { Label("Later", systemImage: "clock") }.tint(.orange) }
        }
        .overlay { if items.isEmpty { ContentUnavailableView("No stories yet", systemImage: "tray") } }
        .navigationTitle(title)
        .sheet(item: $detail) { StoryDetailView(story: $0) }
    }
}

struct FinanceView: View {
    @Environment(AppModel.self) private var model
    @State private var detail: Story?
    var body: some View {
        List {
            Section {
                Label("Business and economy news from your sources. Live share prices need a paid data licence, so they're not shown yet.",
                      systemImage: "info.circle")
                    .textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkSecondary)
            }
            let items = model.financeStories
            Section(items.isEmpty ? "No business stories yet" : "Business & economy") {
                ForEach(items, id: \.story.id) { item in
                    Button { detail = item.story } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.story.representativeTitle).textStyle(Tokens.Typography.body).foregroundStyle(Theme.ink)
                            Text("\(item.story.publisherCount) outlet\(item.story.publisherCount == 1 ? "" : "s") · \(item.story.lastUpdatedAt.formatted(.relative(presentation: .named)))")
                                .textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkTertiary)
                        }
                    }
                    .swipeActions(edge: .leading) { Button { model.toggleBookmark(item.story) } label: { Label("Save", systemImage: "bookmark") }.tint(Theme.accent) }
                }
            }
        }
        .refreshable { await model.refresh(userInitiated: true) }
        .navigationTitle("Finance")
        .sheet(item: $detail) { StoryDetailView(story: $0) }
    }
}

// MARK: - Ask (answers only from stories on this iPhone)

struct AskView: View {
    @Environment(AppModel.self) private var model
    var initialQuestion = ""
    @State private var question = ""
    @State private var answer: String?
    @State private var thinking = false
    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.lg) {
            if thinking { ProgressView("Reading the stories on your iPhone…") }
            else if let answer { ScrollView { Text(answer).textStyle(Tokens.Typography.body).textSelection(.enabled) } }
            else {
                Text("Ask anything about today's news. Answers only use stories already on your iPhone, and list every outlet used.")
                    .textStyle(Tokens.Typography.body).foregroundStyle(Theme.inkSecondary)
                ForEach(["What happened today?", "What's new in tech?", "Explain the biggest story simply"], id: \.self) { q in
                    Button(q) { question = q; ask() }.buttonStyle(.glass)
                }
            }
            Spacer()
            TextField("Ask a question", text: $question).textFieldStyle(.roundedBorder).submitLabel(.send)
                .onSubmit { ask() }
        }
        .padding(Tokens.Space.xl)
        .navigationTitle("Ask")
        .onAppear { if !initialQuestion.isEmpty && answer == nil { question = initialQuestion; ask() } }
    }

    func ask() {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !thinking else { return }
        thinking = true
        Haptics.tap()
        Task { answer = await Companion.answer(q, model: model); thinking = false; Haptics.success() }
    }
}

// MARK: - Saved

struct SavedView: View {
    @Environment(AppModel.self) private var model
    @State private var detail: Story?
    @State private var link: URL?
    var body: some View {
        List {
            if !model.library.readLater.isEmpty {
                Section("Read later") {
                    ForEach(model.library.readLater, id: \.self) { id in
                        if let s = model.story(id: id) {
                            Button { detail = s } label: { Text(s.representativeTitle).foregroundStyle(Theme.ink) }
                                .swipeActions { Button(role: .destructive) { Haptics.tap(); model.removeFromReadLater(id) } label: { Label("Done", systemImage: "checkmark") } }
                        }
                    }
                }
            }
            if !model.library.bookmarks.isEmpty {
                Section("Saved stories") {
                    ForEach(model.library.bookmarks) { b in
                        Button {
                            if let s = model.story(id: b.storyID) { detail = s } else { link = b.url }
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(b.headline).foregroundStyle(Theme.ink)
                                Text("Saved \(b.savedAt.formatted(.relative(presentation: .named)))").textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkTertiary)
                            }
                        }
                        .swipeActions { Button(role: .destructive) { Haptics.tap(); model.removeBookmark(b.storyID) } label: { Label("Remove", systemImage: "trash") } }
                        .contextMenu {
                            ShareLink(item: b.url) { Label("Share", systemImage: "square.and.arrow.up") }
                            Button(role: .destructive) { model.removeBookmark(b.storyID) } label: { Label("Remove", systemImage: "trash") }
                        }
                    }
                }
            }
            let followed = model.stories.filter { model.isFollowing($0) }
            if !followed.isEmpty {
                Section("Stories you follow") {
                    ForEach(followed) { s in
                        Button { detail = s } label: { Text(s.representativeTitle).foregroundStyle(Theme.ink) }
                            .swipeActions { Button { model.toggleFollow(s) } label: { Label("Unfollow", systemImage: "bell.slash") } }
                    }
                }
            }
        }
        .overlay { if model.library.bookmarks.isEmpty && model.library.readLater.isEmpty {
            ContentUnavailableView("Nothing saved yet", systemImage: "bookmark",
                                   description: Text("Tap the bookmark on any story, or press and hold a story for more options."))
        } }
        .navigationTitle("Saved")
        .sheet(item: $detail) { StoryDetailView(story: $0) }
        .opensLinks($link)
    }
}
