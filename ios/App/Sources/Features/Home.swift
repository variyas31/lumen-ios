import SwiftUI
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
    @State private var detail: Story?
    @State private var showTips = false

    var body: some View {
        AdaptiveContainer {
            VStack(spacing: 0) {
                header
                FeedStrip(lenses: model.lenses, selection: $lens)
                StatusBanner()
                StoryPager(lens: lens, items: model.feed(lens), onOpen: { detail = $0 })
                    .id(lens)
                    .transition(.opacity)
                    .onChange(of: lens) { Haptics.selection() }
            }
            .background(Theme.canvas)
        } secondary: {
            if let d = detail ?? model.feed(lens).first?.story {
                StoryDetailView(story: d)
            } else {
                EmptyStateView(symbol: "newspaper", title: "Pick a story", message: "It opens here.")
            }
        } controls: {
            StoryControls(story: detail ?? model.feed(lens).first?.story)
        }
        .sheet(item: $detail) { StoryDetailView(story: $0).presentationDetents([.large]) }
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
            Text(greeting).textStyle(Tokens.Typography.headlineSm).foregroundStyle(Theme.ink).lineLimit(1).minimumScaleFactor(0.8)
            Spacer()
            Button { Haptics.tap(); showCatchUp = true } label: {
                Label("Catch me up", systemImage: "bolt.fill").textStyle(Tokens.Typography.label)
            }
            .buttonStyle(.glassProminent)
            .accessibilityHint("The most important stories in the time you have")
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
    @Namespace private var underline
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Tokens.Space.xl) {
                    ForEach(lenses) { l in
                        Button { selection = l } label: {
                            VStack(spacing: Tokens.Space.xs) {
                                Text(l.title)
                                    .textStyle(Tokens.Typography.label)
                                    .foregroundStyle(selection == l ? Theme.ink : Theme.inkTertiary)
                                Capsule().fill(selection == l ? Theme.ink : .clear).frame(height: 2)
                                    .matchedGeometryEffect(id: selection == l ? "u" : l.id, in: underline)
                            }
                            .frame(minHeight: Tokens.Layout.minTapTarget)
                        }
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
                .padding(.horizontal, Tokens.Space.lg)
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
    var onOpen: (Story) -> Void
    @State private var current: String?
    @State private var enteredAt = Date()
    @State private var lessToast: Story?
    @State private var reasonFor: Story?

    var body: some View {
        if items.isEmpty {
            ScrollView {
                EmptyStateView(symbol: model.phase == .refreshing ? "sparkles" : "tray",
                               title: model.phase == .refreshing ? "Getting today's news" : "Nothing here yet",
                               message: model.phase == .offline ? "You're offline. Your saved stories are still here." : lens.explainer + " Pull down to refresh.")
                    .frame(minHeight: 420)
            }
            .refreshable { await model.refresh(userInitiated: true) }
        } else {
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.story.id) { i, item in
                        StoryCard(item: item,
                                  upNext: i + 1 < items.count ? items[i + 1].story : nil,
                                  onOpen: { onOpen(item.story) },
                                  onUpNext: { withAnimation { current = i + 1 < items.count ? items[i + 1].story.id : "end" } },
                                  onLessLikeThis: {
                                      model.record(.disliked, for: item.story)
                                      withAnimation { lessToast = item.story; current = i + 1 < items.count ? items[i + 1].story.id : "end" }
                                  })
                            .containerRelativeFrame([.horizontal, .vertical])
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
            .onChange(of: current) { old, _ in
                Haptics.selection()
                // Learns quietly from how long you stayed on the story you just left.
                if let old, let s = items.first(where: { $0.story.id == old })?.story {
                    let dwell = Date().timeIntervalSince(enteredAt)
                    model.record(dwell < 1.5 ? .skipped(seconds: dwell) : .read(seconds: dwell), for: s)
                }
                enteredAt = Date()
            }
            .ignoresSafeArea(edges: .bottom)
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
                    .padding(.horizontal, Tokens.Space.lg).padding(.bottom, 90)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .task(id: s.id) { try? await Task.sleep(for: .seconds(4)); withAnimation { lessToast = nil } }
                }
            }
            .sheet(item: $reasonFor) { LessLikeThisSheet(story: $0) }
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
            Text("You're all caught up").textStyle(Tokens.Typography.headline)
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

struct EmptyStateView: View {
    let symbol: String, title: String, message: String
    var body: some View {
        VStack(spacing: Tokens.Space.md) {
            Image(systemName: symbol).font(.system(size: 44, weight: .light)).foregroundStyle(Theme.inkTertiary)
                .symbolEffect(.pulse, options: .repeating)
            Text(title).textStyle(Tokens.Typography.headlineSm).foregroundStyle(Theme.ink)
            Text(message).textStyle(Tokens.Typography.body).foregroundStyle(Theme.inkSecondary).multilineTextAlignment(.center)
        }
        .padding(Tokens.Space.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
