import SwiftUI
import LumenCore
import LumenDesign

// MARK: - Root: Breef's five places (Feed, Explore, Finance, Saved, Settings)

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tab = 0
    var body: some View {
        Group {
            if !model.library.onboarded {
                OnboardingView().transition(.opacity)
            } else {
                // Today · Explore · Ask · Library (chosen 2026-12-07). Finance lives at the top of
                // Explore; Settings opens from the profile button on every tab.
                TabView(selection: $tab) {
                    Tab("Today", systemImage: "newspaper", value: 0) { HomeView() }
                    Tab("Explore", systemImage: "safari", value: 1) { NavigationStack { ExploreView().profileButton() } }
                    Tab("Ask", systemImage: "sparkles", value: 2) { NavigationStack { AskView().profileButton() } }
                    Tab("Library", systemImage: "books.vertical", value: 3) { NavigationStack { SavedView().profileButton() } }
                        .badge(model.library.readLater.count)
                }
                // Bottom tab bar on iPhone; a sidebar / top bar when the unfolded Duo or landscape is wide enough.
                .tabViewStyle(.sidebarAdaptable)
                .tabBarMinimizeBehavior(.onScrollDown)
                .onChange(of: tab) { Haptics.selection() }
                .transition(.opacity.combined(with: .scale(scale: 1.03)))
            }
        }
        .animation(Motion.spring(Tokens.Motion.gentle, reduceMotion: reduceMotion), value: model.library.onboarded)
        .tint(Theme.accent)
        .modifier(AppearanceModifier())
    }
}

// MARK: - Onboarding: the promise, your interests, where you are

struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var step = 0
    @State private var topics: Set<Topic> = []
    @State private var countries: Set<String> = [Locale.current.region?.identifier ?? "US"]
    @State private var name = ""
    @State private var city = ""
    @State private var addPopular = true
    let markets = ["US", "GB", "AU", "IN", "CA", "NZ", "SG", "DE", "FR", "IE", "ZA", "AE"]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                StepIndicator(count: 3, current: step)
                Spacer()
                if step > 0 {
                    Button("Back") { go(step - 1) }
                        .textStyle(Tokens.Typography.label).foregroundStyle(Theme.inkSecondary)
                        .frame(minHeight: Tokens.Layout.minTapTarget)
                }
            }
            .padding(.horizontal, Tokens.Space.xl)
            .frame(minHeight: Tokens.Layout.minTapTarget)

            ZStack(alignment: .topLeading) {
                switch step {
                case 0: welcome.transition(page)
                case 1: interests.transition(page)
                default: place.transition(page)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            cta
                .padding(.horizontal, Tokens.Space.xl)
                .padding(.bottom, Tokens.Space.lg)
        }
        .frame(maxWidth: Tokens.Layout.readingMeasureMax)
        .frame(maxWidth: .infinity)
        .background(Theme.canvas.ignoresSafeArea())
        .onChange(of: step) { Haptics.selection() }
    }

    private var page: AnyTransition {
        reduceMotion ? .opacity : .asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                              removal: .move(edge: .leading).combined(with: .opacity))
    }

    private func go(_ s: Int) {
        withAnimation(Motion.spring(Tokens.Motion.page, reduceMotion: reduceMotion)) { step = s }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xl) {
            Image("Wordmark").resizable().scaledToFit().frame(height: 36).accessibilityLabel("Lumen")
                .padding(.top, Tokens.Space.lg)
            Spacer(minLength: Tokens.Space.xl)
            // The welcome moment: a spectrum of outlets sweeping in, then the promise.
            CoverageSpectrum(bands: (0..<8).map { CoverageBand(publisherID: "\($0)", name: "", isWire: false, index: $0) },
                             height: 14, showsLabel: false)
                .accessibilityHidden(true)
            Text("Every story, from every side, in about a minute.")
                .textStyle(Tokens.Typography.display).foregroundStyle(Theme.ink)
            Text("Lumen reads trusted outlets, groups their reports of the same event, and explains it on this iPhone. Nothing about what you read is sent to us.")
                .textStyle(Tokens.Typography.summary).foregroundStyle(Theme.inkSecondary)
            TextField("Your first name (optional)", text: $name)
                .textContentType(.givenName)
                .textStyle(Tokens.Typography.body)
                .padding(.horizontal, Tokens.Space.lg).frame(minHeight: 52)
                .background(Theme.surface, in: .rect(cornerRadius: Tokens.Radius.sm, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.sm, style: .continuous).strokeBorder(Theme.hairline))
            Spacer()
        }
        .padding(.horizontal, Tokens.Space.xl)
    }

    private var interests: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.Space.lg) {
                Text("What do you care about?").textStyle(Tokens.Typography.display).foregroundStyle(Theme.ink)
                Text("Pick at least one. These become feeds along the top. You can change them any time in Settings.")
                    .textStyle(Tokens.Typography.body).foregroundStyle(Theme.inkSecondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: Tokens.Space.sm)], spacing: Tokens.Space.sm) {
                    ForEach(Topic.allCases.filter { $0 != .local }, id: \.self) { t in
                        TopicChip(topic: t, on: topics.contains(t)) {
                            Haptics.selection()
                            withAnimation(Motion.spring(Tokens.Motion.bouncy, reduceMotion: reduceMotion)) {
                                if topics.contains(t) { topics.remove(t) } else { topics.insert(t) }
                            }
                        }
                        .accessibilityIdentifier("topic-\(t.rawValue)")
                    }
                }
            }
            .padding(.horizontal, Tokens.Space.xl)
            .padding(.vertical, Tokens.Space.lg)
        }
    }

    private var place: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.Space.lg) {
                Text("Where are you?").textStyle(Tokens.Typography.display).foregroundStyle(Theme.ink)
                Text("Your first choice is your National feed. Add a city for Local news.")
                    .textStyle(Tokens.Typography.body).foregroundStyle(Theme.inkSecondary)
                TextField("Your city (optional)", text: $city)
                    .textContentType(.addressCity)
                    .textStyle(Tokens.Typography.body)
                    .padding(.horizontal, Tokens.Space.lg).frame(minHeight: 52)
                    .background(Theme.surface, in: .rect(cornerRadius: Tokens.Radius.sm, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.sm, style: .continuous).strokeBorder(Theme.hairline))
                VStack(spacing: 0) {
                    ForEach(markets, id: \.self) { code in
                        let on = countries.contains(code)
                        Button {
                            Haptics.selection()
                            withAnimation(.snappy) { if on { countries.remove(code) } else { countries.insert(code) } }
                        } label: {
                            HStack(spacing: Tokens.Space.md) {
                                Text(Flag.emoji(code)).font(.title2).accessibilityHidden(true)
                                Text(Locale.current.localizedString(forRegionCode: code) ?? code)
                                    .textStyle(Tokens.Typography.body).foregroundStyle(Theme.ink)
                                Spacer()
                                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .foregroundStyle(on ? Theme.accent : Theme.hairline)
                                    .contentTransition(.symbolEffect(.replace))
                            }
                            .padding(.horizontal, Tokens.Space.lg)
                            .frame(minHeight: 56)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(on ? .isSelected : [])
                        if code != markets.last { Divider().overlay(Theme.hairline).padding(.leading, 60) }
                    }
                }
                .lumenCard(radius: Tokens.Radius.md)
                Toggle(isOn: $addPopular) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Add popular outlets for these countries").textStyle(Tokens.Typography.body).foregroundStyle(Theme.ink)
                        Text("Shows their photos and summaries. You can remove any in Settings > News sources.")
                            .textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkSecondary)
                    }
                }
                .tint(Theme.accent)
                .padding(Tokens.Space.lg)
                .lumenCard(radius: Tokens.Radius.md)
                .accessibilityIdentifier("addPopularToggle")
            }
            .padding(.horizontal, Tokens.Space.xl)
            .padding(.vertical, Tokens.Space.lg)
        }
    }

    @ViewBuilder private var cta: some View {
        switch step {
        case 0:
            Button("Get started") { Haptics.tap(); go(1) }
                .buttonStyle(LampButtonStyle())
                .frame(maxWidth: .infinity)
        case 1:
            Button(topics.isEmpty ? "Pick at least one topic" : "Continue with \(topics.count) \(topics.count == 1 ? "topic" : "topics")") { Haptics.tap(); go(2) }
                .buttonStyle(InkButtonStyle())
                .disabled(topics.isEmpty)
                .contentTransition(.numericText())
        default:
            Button("Start reading") { finish() }
                .accessibilityIdentifier("startReading")
                .buttonStyle(InkButtonStyle())
                .disabled(countries.isEmpty)
        }
    }

    private func finish() {
        Haptics.success()
        model.library.settings.displayName = name.trimmingCharacters(in: .whitespaces)
        model.library.settings.city = city.trimmingCharacters(in: .whitespaces)
        let ordered = ([Locale.current.region?.identifier].compactMap { $0 }.filter(countries.contains)) + countries.sorted().filter { $0 != Locale.current.region?.identifier }
        model.completeOnboarding(topics: topics, countries: ordered)
        // One tap: the big outlets for your countries, so real photos and summaries show from minute one.
        if addPopular { model.addOutlets(model.presetOutlets(countries: ordered, topics: topics)) }
    }
}

/// Topic chip: outlined when off; fills with the topic colour and gains a check when on.
struct TopicChip: View {
    let topic: Topic
    let on: Bool
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: Tokens.Space.sm) {
                Image(systemName: on ? "checkmark" : "plus")
                    .font(.system(size: 14, weight: .bold))
                    .contentTransition(.symbolEffect(.replace))
                Text(topic.displayName).textStyle(Tokens.Typography.label)
                Spacer(minLength: 0)
            }
            .foregroundStyle(on ? Color.white : Theme.ink)
            .padding(.horizontal, Tokens.Space.lg)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background {
                RoundedRectangle(cornerRadius: Tokens.Radius.sm, style: .continuous)
                    .fill(on ? Theme.topic(topic) : Theme.surface)
                RoundedRectangle(cornerRadius: Tokens.Radius.sm, style: .continuous)
                    .strokeBorder(on ? Color.clear : Theme.hairline)
            }
        }
        .buttonStyle(PressableStyle(scale: 0.95))
        .accessibilityAddTraits(on ? .isSelected : [])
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
                    NavigationLink { FinanceView() } label: {
                        HStack(spacing: Tokens.Space.md) {
                            Image(systemName: "chart.line.uptrend.xyaxis").font(.title3.weight(.semibold))
                                .foregroundStyle(Theme.onAccent).frame(width: 44, height: 44)
                                .background(Theme.accent, in: .rect(cornerRadius: 10, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Finance").textStyle(Tokens.Typography.headlineSm)
                                Text("\(model.financeStories.count) market and economy stories, linked to companies")
                                    .textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkSecondary)
                            }
                        }
                        .padding(.vertical, Tokens.Space.xs)
                    }
                    .accessibilityIdentifier("exploreFinance")
                    Button { Haptics.tap(); showCatchUp = true } label: {
                        Label("Catch me up", systemImage: "bolt.fill")
                    }
                }
                let developing = model.ranked.filter { $0.story.sourceCount >= 3 }.prefix(8)
                if !developing.isEmpty {
                    Section("Developing stories") {
                        ForEach(Array(developing), id: \.story.id) { r in
                            Button { detail = r.story } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(r.story.representativeTitle).textStyle(Tokens.Typography.body).foregroundStyle(Theme.ink)
                                    Text("\(r.story.sourceCount) updates, timeline inside").textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkTertiary)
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
        .scrollContentBackground(.hidden)
        .background(Theme.canvas)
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
                    StoryRowContent(story: r.story)
                }
            }
            .swipeActions(edge: .leading) { Button { Haptics.success(); model.toggleBookmark(r.story) } label: { Label("Save", systemImage: "bookmark") }.tint(Theme.accent) }
            .swipeActions(edge: .trailing) { Button { Haptics.tap(); model.addToReadLater(r.story) } label: { Label("Later", systemImage: "clock") }.tint(.orange) }
        }
        .overlay { if items.isEmpty {
            ContentUnavailableView {
                Label("No stories yet", systemImage: "tray")
            } description: {
                Text("Stories appear here as outlets report them.")
            } actions: {
                Button("Check now") { Task { await model.refresh(userInitiated: true) } }
            }
        } }
        .refreshable { await model.refresh(userInitiated: true) }
        .scrollContentBackground(.hidden)
        .background(Theme.canvas)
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
                            StoryRowContent(story: item.story)
                        }
                    }
                    .swipeActions(edge: .leading) { Button { model.toggleBookmark(item.story) } label: { Label("Save", systemImage: "bookmark") }.tint(Theme.accent) }
                }
            }
        }
        .refreshable { await model.refresh(userInitiated: true) }
        .scrollContentBackground(.hidden)
        .background(Theme.canvas)
        .navigationTitle("Finance")
        .sheet(item: $detail) { StoryDetailView(story: $0) }
    }
}

// MARK: - Ask (answers only from stories on this iPhone)

struct AskView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var initialQuestion = ""
    /// Set when opened from a story: the conversation is about that story.
    var about: Story? = nil
    @State private var question = ""
    @State private var detail: Story?
    @State private var link: URL?
    @State private var working: Task<Void, Never>?
    @FocusState private var focused: Bool

    var suggestions: [String] {
        about != nil ? ["Why does this matter?", "Explain it simply", "How do the outlets differ?"]
                     : ["What happened today?", "What's new in tech?", "Explain the biggest story simply"]
    }

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: Tokens.Space.lg) {
                    if model.askTurns.isEmpty { intro }
                    ForEach(model.askTurns) { turn in
                        AskTurnView(turn: turn, onFollowUp: send, onOpen: { detail = $0 }, onLink: { link = $0 })
                            .id(turn.id)
                    }
                }
                .padding(Tokens.Space.lg)
                .frame(maxWidth: Tokens.Layout.readingMeasureMax)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: model.askTurns.count) { if let last = model.askTurns.last { withAnimation { reader.scrollTo(last.id, anchor: .top) } } }
        }
        .background(Theme.canvas)
        .safeAreaInset(edge: .bottom) { composer }
        .navigationTitle(about == nil ? "Ask" : "Ask about this story")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !model.askTurns.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { working?.cancel(); model.newConversation() } label: { Label("New conversation", systemImage: "square.and.pencil") }
                }
            }
        }
        .sheet(item: $detail) { StoryDetailView(story: $0).presentationDragIndicator(.visible) }
        .opensLinks($link)
        .onAppear {
            if let about { model.startConversation(about: about) }
            if !initialQuestion.isEmpty && model.askTurns.isEmpty { send(initialQuestion) }
        }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.md) {
            Image(systemName: "sparkles")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(Theme.onAccent)
                .frame(width: 60, height: 60)
                .background(Theme.accent, in: .circle)
            Text(about.map { "Ask about \"\($0.representativeTitle)\"" } ?? "Ask about the news")
                .textStyle(Tokens.Typography.display).foregroundStyle(Theme.ink)
            Text("Answers use only stories on your iPhone and show every outlet they came from. You can also say things like \"show me less sport\" or \"dark mode\".")
                .textStyle(Tokens.Typography.body).foregroundStyle(Theme.inkSecondary)
            VStack(alignment: .leading, spacing: Tokens.Space.sm) {
                ForEach(suggestions, id: \.self) { q in SuggestionChip(text: q) { send(q) } }
            }
            .padding(.top, Tokens.Space.sm)
        }
        .padding(.top, Tokens.Space.xl)
    }

    private var composer: some View {
        let empty = question.trimmingCharacters(in: .whitespaces).isEmpty
        let busy = model.askTurns.last.map { $0.answer == nil } ?? false
        return HStack(spacing: Tokens.Space.sm) {
            TextField(model.askTurns.isEmpty ? "Ask a question" : "Ask a follow-up", text: $question, axis: .vertical)
                .textStyle(Tokens.Typography.body)
                .lineLimit(1...4)
                .focused($focused)
                .submitLabel(.send)
                .onSubmit { send(question) }
                // A multi-line field turns the Return key into a newline; treat it as Send instead.
                .onChange(of: question) { _, new in
                    if new.contains("\n") { send(new.replacingOccurrences(of: "\n", with: " ")) }
                }
                .padding(.horizontal, Tokens.Space.lg).padding(.vertical, Tokens.Space.md)
                .accessibilityIdentifier("askField")
            if busy {
                Button { working?.cancel() } label: { Image(systemName: "stop.fill").font(.system(size: 15, weight: .bold)) }
                    .buttonStyle(IconButtonStyle())
                    .accessibilityLabel("Stop")
                    .padding(.trailing, Tokens.Space.xs)
            } else {
                Button { send(question) } label: { Image(systemName: "arrow.up").font(.system(size: 17, weight: .bold)) }
                    .buttonStyle(IconButtonStyle(active: !empty, activeColor: Theme.accent, activeForeground: Theme.onAccent))
                    .disabled(empty)
                    .accessibilityLabel("Send")
                    .accessibilityIdentifier("askSend")
                    .padding(.trailing, Tokens.Space.xs)
            }
        }
        .background(.regularMaterial, in: .rect(cornerRadius: 26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(Theme.hairline))
        .padding(.horizontal, Tokens.Space.lg)
        .padding(.bottom, Tokens.Space.sm)
    }

    private func send(_ text: String) {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, model.askTurns.last.map({ $0.answer != nil }) ?? true else { return }
        question = ""
        Haptics.tap()
        let turn = AskTurn(question: q)
        withAnimation(Motion.spring(Tokens.Motion.smooth, reduceMotion: reduceMotion)) { model.askTurns.append(turn) }
        working = Task {
            let a = await Companion.answer(q, model: model)
            guard let i = model.askTurns.firstIndex(where: { $0.id == turn.id }) else { return }
            let final = Task.isCancelled ? CompanionAnswer(kind: .nothingFound, text: "Stopped.") : a
            withAnimation(Motion.spring(Tokens.Motion.smooth, reduceMotion: reduceMotion)) { model.askTurns[i].answer = final }
            if !Task.isCancelled { Haptics.success() }
        }
    }
}

/// One question and its structured answer: text, numbered sources, limits, actions, follow-ups.
struct AskTurnView: View {
    @Environment(AppModel.self) private var model
    let turn: AskTurn
    var onFollowUp: (String) -> Void
    var onOpen: (Story) -> Void
    var onLink: (URL) -> Void
    @State private var confirmed: Set<AppAction> = []

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.sm) {
            HStack {
                Spacer(minLength: 48)
                Text(turn.question).textStyle(Tokens.Typography.body).foregroundStyle(Theme.onAccent)
                    .padding(.horizontal, Tokens.Space.lg).padding(.vertical, Tokens.Space.md)
                    .background(Theme.accent, in: .rect(cornerRadius: Tokens.Radius.md, style: .continuous))
            }
            Group {
                if let a = turn.answer { answer(a).transition(.opacity.combined(with: .offset(y: 8))) }
                else { AskProgress().transition(.opacity) }
            }
            .padding(Tokens.Space.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: .rect(cornerRadius: Tokens.Radius.md, style: .continuous))
        }
    }

    @ViewBuilder private func answer(_ a: CompanionAnswer) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.md) {
            if let why = a.limitation {
                Label(why, systemImage: "info.circle")
                    .textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkSecondary)
                    .accessibilityIdentifier("askLimitation")
            }
            Text(a.text).textStyle(Tokens.Typography.summary).foregroundStyle(Theme.ink).textSelection(.enabled)
                .accessibilityIdentifier("askAnswer")
            if !a.actionsDone.isEmpty {
                Label("Changed for you. You can undo it in Settings.", systemImage: "checkmark.circle.fill")
                    .textStyle(Tokens.Typography.meta).foregroundStyle(Theme.accent)
            }
            ForEach(a.actionsToConfirm, id: \.self) { action in
                let done = confirmed.contains(action)
                Button(role: ActionPolicy().risk(of: action) == .confirmDestructive ? .destructive : nil) {
                    Haptics.firm(); model.perform(action); confirmed.insert(action)
                } label: {
                    Label(done ? "Done" : CompanionIntentParser.describe(action), systemImage: done ? "checkmark" : "hand.tap")
                }
                .buttonStyle(.bordered)
                .disabled(done)
            }
            if !a.citations.isEmpty {
                VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                    Text("Sources").textStyle(Tokens.Typography.kicker).foregroundStyle(Theme.inkTertiary)
                    ForEach(a.citations) { c in
                        Button {
                            if let s = model.story(id: c.storyID) { onOpen(s) } else { onLink(c.url) }
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.sm) {
                                Text("\(c.index)").textStyle(Tokens.Typography.numeric).foregroundStyle(Theme.accent).frame(minWidth: 18)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(c.title).textStyle(Tokens.Typography.meta).foregroundStyle(Theme.ink).multilineTextAlignment(.leading)
                                    Text("\(c.publisher) · \(c.publishedAt.formatted(.relative(presentation: .named)))")
                                        .textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkTertiary)
                                }
                                Spacer(minLength: 0)
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(PressableStyle())
                        .accessibilityLabel("Source \(c.index): \(c.title), \(c.publisher)")
                        .accessibilityIdentifier("askCitation")
                    }
                }
            }
            if a.kind == .generated {
                Label("Written by Apple Intelligence on this iPhone. Every number, name and quote was checked against the sources.", systemImage: "checkmark.shield")
                    .textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkTertiary)
            }
            if !a.followUps.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Tokens.Space.sm) { ForEach(a.followUps, id: \.self) { f in SuggestionChip(text: f) { onFollowUp(f) } } }
                }
            }
        }
    }
}

/// Honest progress: shows the stage the answer is really at.
struct AskProgress: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        HStack(spacing: Tokens.Space.sm) {
            ProgressView()
            Text(model.askStage).textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkSecondary)
                .contentTransition(.opacity)
                .animation(.default, value: model.askStage)
        }
        .accessibilityElement(children: .combine)
    }
}

struct SuggestionChip: View {
    let text: String
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(text).textStyle(Tokens.Typography.label).foregroundStyle(Theme.ink)
                .padding(.horizontal, Tokens.Space.lg).frame(minHeight: Tokens.Layout.minTapTarget)
                .background(Theme.surface, in: .capsule)
                .overlay(Capsule().strokeBorder(Theme.hairline))
        }
        .buttonStyle(PressableStyle())
    }
}

/// Three bouncing dots while an answer is being put together.
struct TypingDots: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion || TestMode.isOn)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(spacing: 6) {
                ForEach(0..<3, id: \.self) { i in
                    Circle().fill(Theme.accent).frame(width: 8, height: 8)
                        .offset(y: reduceMotion ? 0 : -4 * max(0, sin(t * 6 - Double(i) * 0.8)))
                }
            }
        }
        .frame(height: 20)
        .accessibilityLabel("Reading the stories on your iPhone")
    }
}

/// Headline, topic and a slim Coverage Spectrum: the row used in lists.
struct StoryRowContent: View {
    @Environment(AppModel.self) private var model
    let story: Story
    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs + 2) {
            StoryTagRow(topic: story.topics.first, updated: story.lastUpdatedAt)
            Text(story.representativeTitle).textStyle(Tokens.Typography.headlineSm).foregroundStyle(Theme.ink)
                .multilineTextAlignment(.leading)
            CoverageSpectrum(bands: model.coverage(of: story), height: 4, showsLabel: false)
                .padding(.top, 2)
        }
        .padding(.vertical, Tokens.Space.xs)
        .accessibilityElement(children: .combine)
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
                            Button { detail = s } label: { StoryRowContent(story: s) }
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
                                Text(b.headline).textStyle(Tokens.Typography.headlineSm).foregroundStyle(Theme.ink)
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
                        Button { detail = s } label: { StoryRowContent(story: s) }
                            .swipeActions { Button { model.toggleFollow(s) } label: { Label("Unfollow", systemImage: "bell.slash") } }
                    }
                }
            }
        }
        .overlay { if model.library.bookmarks.isEmpty && model.library.readLater.isEmpty {
            ContentUnavailableView("Nothing saved yet", systemImage: "bookmark",
                                   description: Text("Double-tap any story to save it. Saved stories stay here, even offline."))
        } }
        .scrollContentBackground(.hidden)
        .background(Theme.canvas)
        .navigationTitle("Library")
        .sheet(item: $detail) { StoryDetailView(story: $0) }
        .opensLinks($link)
    }
}


// MARK: - Profile button (Settings lives here, on every tab)

struct ProfileButton: View {
    @Environment(AppModel.self) private var model
    @State private var show = false
    var body: some View {
        Button { Haptics.tap(); show = true } label: {
            Image(systemName: "person.crop.circle").font(.title2)
        }
        .accessibilityLabel("Profile and settings")
        .accessibilityIdentifier("profileButton")
        .sheet(isPresented: $show) {
            NavigationStack {
                SettingsView()
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { show = false } } }
            }
            .modifier(AppearanceModifier())
        }
    }
}

extension View {
    func profileButton() -> some View {
        toolbar { ToolbarItem(placement: .topBarTrailing) { ProfileButton() } }
    }
}
