import SwiftUI
import UIKit
import LumenCore
import LumenDesign

/// Feed: Breef's way of reading, rebuilt for iPhone.
///
/// Feeds along the top (For You, Top, Local, National, World, My World, Outside My Bubble, Latest,
/// then the topics you chose). One story per screen, ~60-second reads, with the next headline
/// peeking at the bottom ("Up next").
///
/// Gestures (every one also has a button or a VoiceOver action):
///   swipe up / down      next / previous story (TikTok-style, one story per screen)
///   double-tap           save
///   swipe right          show less like this (moves on; Undo and "Why?" appear)
///   swipe left           read the original article on the outlet's site
///   pinch                shorter / longer summary
///   press and hold       follow, share, more like this, all outlets + timeline
///   tap the feed names   change feed (swipe the strip to see them all)
///   tap photo            full-screen photo with zoom
///   tap "Up next"        jump to the next story
///   pull down at top     refresh
struct HomeView: View {
    @Environment(AppModel.self) private var model
    @State private var lens: FeedLens = .forYou
    @State private var showCatchUp = false
    /// Sheet-presented story (phone layout only).
    @State private var detail: Story?
    /// The one current story, shared by every layout: the card on screen in portrait, the selected
    /// headline and the reader in landscape / unfolded. Rotating or folding keeps it.
    @State private var selectedID: String?
    @State private var showTips = false
    @Namespace private var zoom

    /// Below this pane height a full-screen card is too cramped, so wide layouts list headlines.
    static let minPagerHeight: CGFloat = 520

    private var items: [RankedStory] { model.feed(lens) }
    private var selectedStory: Story? {
        selectedID.flatMap { id in items.first { $0.story.id == id }?.story } ?? items.first?.story
    }

    var body: some View {
        AdaptiveContainer { plan in
            VStack(spacing: 0) {
                header
                FeedStrip(lenses: model.lenses, selection: $lens)
                StatusBanner()
                GeometryReader { geo in
                    Group {
                        if plan.showsReaderPane && geo.size.height < Self.minPagerHeight {
                            // Wide but short (phone landscape): a scannable headline column; the
                            // reader beside it shows the selection.
                            HeadlineList(items: items, selection: $selectedID)
                        } else {
                            // Phone portrait, and tall wide panes such as the unfolded iPhone Duo:
                            // the swipe deck keeps every gesture. With a reader pane beside it, the
                            // current card is what the reader shows, so opening never adds a sheet.
                            StoryPager(lens: lens, items: items, zoom: zoom, current: $selectedID,
                                       onOpen: { story in
                                           if plan.showsReaderPane { selectedID = story.id } else { detail = story }
                                       })
                        }
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                }
                .id(lens)
                .transition(.opacity)
            }
            .background(Theme.canvas.ignoresSafeArea())
        } secondary: { _ in
            if let d = selectedStory {
                StoryDetailView(story: d, showsClose: false)
                    .id(d.id)
                    .transition(.opacity)
            } else {
                EmptyStateView(symbol: "newspaper", title: "Pick a story", message: "It opens here.")
            }
        } controls: { _ in
            StoryControls(story: selectedStory)
        }
        .animation(.snappy, value: selectedID)
        .onChange(of: lens) { Haptics.selection(); selectedID = nil }
        .sheet(item: $detail) { story in
            // The detail zooms out of the card it came from.
            StoryDetailView(story: story)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .navigationTransition(.zoom(sourceID: story.id, in: zoom))
        }
        .fullScreenCover(isPresented: $showCatchUp) { RushView() }
        .sheet(isPresented: $showTips) {
            GestureTipsView { showTips = false; model.library.settings.showGestureTips = false; model.saveLibrary() }
        }
        .task {
            if model.library.settings.showGestureTips {
                try? await Task.sleep(for: .seconds(1.2))
                showTips = true
            }
        }
        .onChange(of: model.lenses) { _, new in if !new.contains(lens) { lens = .forYou } }
    }

    private var header: some View {
        HStack(spacing: Tokens.Space.sm) {
            Image("BrandMark").resizable().scaledToFit().frame(width: 26, height: 26).accessibilityHidden(true)
            Text(greeting).textStyle(Tokens.Typography.headline).foregroundStyle(Theme.ink).lineLimit(1).minimumScaleFactor(0.7)
            Spacer()
            Button { Haptics.tap(); showCatchUp = true } label: {
                Label("Catch me up", systemImage: "bolt.fill")
            }
            .buttonStyle(LampButtonStyle(compact: true))
            .accessibilityHint("The most important stories in the time you have")
            ProfileButton()
        }
        .padding(.horizontal, Tokens.Space.lg)
        .padding(.top, Tokens.Space.sm)
    }

    private var greeting: String {
        let h = Calendar.current.component(.hour, from: Date())
        let name = model.library.settings.displayName.trimmingCharacters(in: .whitespaces)
        let part = h < 12 ? "Good morning" : h < 18 ? "Good afternoon" : "Good evening"
        return name.isEmpty ? part : "\(part), \(name)"
    }
}

/// The feed names along the top. Tap to switch, or swipe the stories sideways.
/// Press and hold a topic to stop following it.
struct FeedStrip: View {
    @Environment(AppModel.self) private var model
    let lenses: [FeedLens]
    @Binding var selection: FeedLens
    @Namespace private var pill
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Tokens.Space.xs) {
                    ForEach(lenses) { l in
                        let on = selection == l
                        Button {
                            withAnimation(Motion.spring(Tokens.Motion.snappy, reduceMotion: reduceMotion)) { selection = l }
                        } label: {
                            // The selected feed sits in an ink pill that slides to the next one you pick.
                            Text(l.title)
                                .textStyle(Tokens.Typography.label)
                                .foregroundStyle(on ? Theme.surface : Theme.inkSecondary)
                                .padding(.horizontal, Tokens.Space.md + 2)
                                .frame(minHeight: 36)
                                .background {
                                    if on { Capsule().fill(Theme.ink).matchedGeometryEffect(id: "pill", in: pill) }
                                }
                                .frame(minHeight: Tokens.Layout.minTapTarget)
                                .contentShape(.rect)
                        }
                        .buttonStyle(PressableStyle(scale: 0.94))
                        .id(l)
                        .accessibilityAddTraits(selection == l ? .isSelected : [])
                        .accessibilityHint(l.explainer)
                        .contextMenu {
                            Text(l.explainer)
                            if case .topic(let t) = l {
                                Button(role: .destructive) {
                                    model.library.prefs.followedTopics.remove(t.rawValue)
                                    model.saveLibrary(); model.rerank()
                                } label: { Label("Stop following \(t.displayName)", systemImage: "minus.circle") }
                            }
                        }
                    }
                }
                .padding(.horizontal, Tokens.Space.md)
            }
            .onChange(of: selection) { _, new in
                withAnimation(Motion.spring(Tokens.Motion.snappy, reduceMotion: reduceMotion)) { reader.scrollTo(new, anchor: .center) }
            }
        }
    }
}

struct StoryPager: View {
    @Environment(AppModel.self) private var model
    let lens: FeedLens
    let items: [RankedStory]
    let zoom: Namespace.ID
    /// Shared with HomeView so the same story stays current across rotation and folding.
    @Binding var current: String?
    var onOpen: (Story) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var enteredAt = Date()
    @State private var lessToast: Story?
    @State private var reasonFor: Story?

    var body: some View {
        if items.isEmpty {
            ScrollView {
                emptyState.frame(minHeight: 420)
            }
            .refreshable { await model.refresh(userInitiated: true) }
        } else {
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.story.id) { i, item in
                        StoryCard(item: item,
                                  isCurrent: (current ?? items.first?.story.id) == item.story.id,
                                  upNext: i + 1 < items.count ? items[i + 1].story : nil,
                                  onOpen: { onOpen(item.story) },
                                  onUpNext: { withAnimation { current = i + 1 < items.count ? items[i + 1].story.id : "end" } },
                                  onLessLikeThis: {
                                      model.record(.disliked, for: item.story)
                                      withAnimation { lessToast = item.story; current = i + 1 < items.count ? items[i + 1].story.id : "end" }
                                  })
                            .matchedTransitionSource(id: item.story.id, in: zoom)
                            .padding(.horizontal, Tokens.Layout.cardInset)
                            .padding(.vertical, Tokens.Layout.cardInset / 2)
                            .containerRelativeFrame([.horizontal, .vertical])
                            // The card you're leaving shrinks, dims and softens; the next one grows into place.
                            .scrollTransition(.interactive, axis: .vertical) { content, phase in
                                content
                                    .scaleEffect(reduceMotion || phase.isIdentity ? 1 : 0.92)
                                    .opacity(phase.isIdentity ? 1 : 0.55)
                                    .blur(radius: reduceMotion || phase.isIdentity ? 0 : 2)
                            }
                            .id(item.story.id)
                    }
                    AllCaughtUp(lens: lens)
                        .containerRelativeFrame([.horizontal, .vertical])
                        .id("end")
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollIndicators(.hidden)
            .scrollPosition(id: $current)
            .refreshable { await model.refresh(userInitiated: true) }
            .task(id: items.first?.story.id) { model.prefetch(after: nil, in: items) }
            .overlay(alignment: .top) { newStoriesPill }
            .onChange(of: current) { old, new in
                Haptics.tick()
                // Summaries and photos for the next cards are ready before the swipe gets there.
                model.prefetch(after: new ?? items.first?.story.id, in: items)
                // Learns quietly from how long you stayed on the story you just left.
                if let old, let s = items.first(where: { $0.story.id == old })?.story {
                    let dwell = Date().timeIntervalSince(enteredAt)
                    model.record(dwell < 1.5 ? .skipped(seconds: dwell) : .read(seconds: dwell), for: s)
                }
                enteredAt = Date()
            }
            .overlay(alignment: .bottom) {
                if let s = lessToast {
                    HStack(spacing: Tokens.Space.md) {
                        Label("Showing less like this", systemImage: "hand.thumbsdown.fill").textStyle(Tokens.Typography.label)
                        Spacer()
                        Button("Why?") { reasonFor = s; lessToast = nil }
                        Button("Undo") { Haptics.tap(); model.record(.liked, for: s); withAnimation { current = s.id; lessToast = nil } }
                            .bold()
                    }
                    .padding(Tokens.Space.md)
                    .background(.regularMaterial, in: .capsule)
                    .padding(.horizontal, Tokens.Space.lg).padding(.bottom, Tokens.Space.xl)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .task(id: s.id) {
                        // Long enough to reach Undo with VoiceOver or Switch Control.
                        let secs: Double = UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning ? 20 : (TestMode.isOn ? 15 : 6)
                        try? await Task.sleep(for: .seconds(secs)); withAnimation { lessToast = nil }
                    }
                }
            }
            .sheet(item: $reasonFor) { LessLikeThisSheet(story: $0) }
        }
    }

    @ViewBuilder private var emptyState: some View {
        let loading = model.phase == .refreshing || model.phase == .launching
        let home = model.library.prefs.homeCountries
        let preset = model.library.userFeeds.count < 3
            ? model.presetOutlets(countries: home, topics: Set(model.library.prefs.followedTopics.compactMap(Topic.init(rawValue:))))
            : []
        if model.phase == .offline {
            EmptyStateView(symbol: "wifi.slash", title: "You're offline",
                           message: "New stories will load when you're back online. Your saved stories are in Saved.",
                           actionTitle: "Try again", action: { Task { await model.refresh(userInitiated: true) } })
        } else if loading {
            EmptyStateView(symbol: "tray", title: "Getting today's news",
                           message: "Reading your outlets and grouping their reports. This takes a few seconds.", loading: true)
        } else if !preset.isEmpty && lens == .forYou {
            EmptyStateView(symbol: "newspaper", title: "Add a few outlets",
                           message: "Add the main outlets for where you are and their stories, photos and summaries appear here.",
                           actionTitle: "Add popular outlets", action: { model.addOutlets(preset) })
        } else {
            EmptyStateView(symbol: "tray", title: "Nothing here yet",
                           message: lens.explainer,
                           actionTitle: "Check for new stories", action: { Task { await model.refresh(userInitiated: true) } })
        }
    }

    /// After a refresh finds new stories while you're reading, a pill offers them instead of
    /// moving the feed under your thumb.
    @ViewBuilder private var newStoriesPill: some View {
        let fresh = items.prefix(while: { model.newStoryIDs.contains($0.story.id) }).count
        let readingFurtherDown = (current ?? items.first?.story.id) != items.first?.story.id
        if fresh > 0 && readingFurtherDown {
            Button {
                Haptics.tap()
                withAnimation(Motion.spring(Tokens.Motion.snappy, reduceMotion: reduceMotion)) { current = items.first?.story.id }
                model.acknowledgeNewStories()
            } label: {
                Label("\(fresh) new \(fresh == 1 ? "story" : "stories")", systemImage: "arrow.up")
                    .textStyle(Tokens.Typography.label)
                    .padding(.horizontal, Tokens.Space.lg).padding(.vertical, Tokens.Space.sm)
                    .background(.regularMaterial, in: .capsule)
            }
            .buttonStyle(.plain)
            .padding(.top, Tokens.Space.sm)
            .transition(.move(edge: .top).combined(with: .opacity))
            .accessibilityIdentifier("newStoriesPill")
        }
    }
}

/// The last page of every feed: a clear end, not an endless scroll.
struct AllCaughtUp: View {
    @Environment(AppModel.self) private var model
    let lens: FeedLens
    var body: some View {
        VStack(spacing: Tokens.Space.lg) {
            Image(systemName: "checkmark.seal.fill").font(.system(size: 56)).foregroundStyle(Theme.accent)
                .symbolEffect(.bounce, value: model.lastRefresh)
            Text("You're all caught up").textStyle(Tokens.Typography.display)
            Text("That's everything in \(lens.title) for now. New stories arrive through the day.")
                .textStyle(Tokens.Typography.body).foregroundStyle(Theme.inkSecondary).multilineTextAlignment(.center)
            if let last = model.lastRefresh {
                Text("Updated \(last.formatted(.relative(presentation: .named)))").textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkTertiary)
            }
        }
        .padding(Tokens.Space.xxl)
        .onAppear { Haptics.success() }
    }
}

/// Every empty, offline and error screen: what happened in one human sentence, and one thing to do.
struct EmptyStateView: View {
    let symbol: String, title: String, message: String
    var loading = false
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.md) {
            if loading {
                // A spectrum that keeps pulsing while outlets are being read.
                LoadingSpectrum().frame(width: 180)
            } else {
                Image(systemName: symbol).font(.system(size: 40)).foregroundStyle(Theme.inkTertiary)
            }
            Text(title).textStyle(Tokens.Typography.headline).foregroundStyle(Theme.ink)
            Text(message).textStyle(Tokens.Typography.body).foregroundStyle(Theme.inkSecondary)
            if let actionTitle, let action, !loading {
                Button(actionTitle) { Haptics.tap(); action() }
                    .buttonStyle(InkButtonStyle())
                    .padding(.top, Tokens.Space.sm)
                    .accessibilityIdentifier("emptyStateAction")
            }
        }
        .frame(maxWidth: 360, alignment: .leading)
        .padding(Tokens.Space.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
    }
}

/// Indeterminate loader in the app's own language: spectrum bands pulsing one after another.
struct LoadingSpectrum: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion || TestMode.isOn)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(spacing: 3) {
                ForEach(0..<6, id: \.self) { i in
                    let phase = (sin(t * 3 - Double(i) * 0.6) + 1) / 2
                    Capsule().fill(Theme.spectrum(i))
                        .frame(height: 8)
                        .opacity(reduceMotion ? 1 : 0.25 + 0.75 * phase)
                        .scaleEffect(y: reduceMotion ? 1 : 0.6 + 0.4 * phase)
                }
            }
        }
        .accessibilityLabel("Loading")
    }
}


/// Landscape / unfolded: headlines to scan, one selected; the reader beside it follows.
struct HeadlineList: View {
    @Environment(AppModel.self) private var model
    let items: [RankedStory]
    @Binding var selection: String?

    var body: some View {
        let current = selection ?? items.first?.story.id
        ScrollViewReader { reader in
            List(items, id: \.story.id) { r in
                Button {
                    Haptics.selection()
                    selection = r.story.id
                    model.markSeen(r.story)
                } label: {
                    StoryRowContent(story: r.story)
                        .padding(.vertical, Tokens.Space.xs)
                }
                .listRowBackground(current == r.story.id ? Theme.accent.opacity(0.12) : Color.clear)
                .accessibilityAddTraits(current == r.story.id ? .isSelected : [])
                .accessibilityIdentifier("headlineRow")
                .swipeActions(edge: .leading) {
                    Button { Haptics.success(); model.toggleBookmark(r.story) } label: { Label("Save", systemImage: "bookmark") }.tint(Theme.accent)
                }
                .swipeActions(edge: .trailing) {
                    Button { Haptics.firm(); model.record(.disliked, for: r.story) } label: { Label("Less like this", systemImage: "hand.thumbsdown") }
                }
                .id(r.story.id)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .refreshable { await model.refresh(userInitiated: true) }
            .onAppear { if let id = current { reader.scrollTo(id, anchor: .center) } }
            .overlay { if items.isEmpty { ContentUnavailableView("Nothing here yet", systemImage: "tray", description: Text("Pull down to check for new stories.")) } }
        }
    }
}
