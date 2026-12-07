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
    @Namespace private var zoom

    var body: some View {
        AdaptiveContainer {
            VStack(spacing: 0) {
                header
                FeedStrip(lenses: model.lenses, selection: $lens)
                StatusBanner()
                StoryPager(lens: lens, items: model.feed(lens), zoom: zoom, onOpen: { detail = $0 })
                    .id(lens)
                    .transition(.opacity)
                    .onChange(of: lens) { Haptics.selection() }
            }
            .background(Theme.canvas.ignoresSafeArea())
        } secondary: {
            if let d = detail ?? model.feed(lens).first?.story {
                StoryDetailView(story: d)
            } else {
                EmptyStateView(symbol: "newspaper", title: "Pick a story", message: "It opens here.")
            }
        } controls: {
            StoryControls(story: detail ?? model.feed(lens).first?.story)
        }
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
    var onOpen: (Story) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var current: String?
    @State private var enteredAt = Date()
    @State private var lessToast: Story?
    @State private var reasonFor: Story?

    var body: some View {
        if items.isEmpty {
            ScrollView {
                EmptyStateView(symbol: model.phase == .offline ? "wifi.slash" : "tray",
                               title: model.phase == .refreshing ? "Getting today's news" : "Nothing here yet",
                               message: model.phase == .offline ? "You're offline. Your saved stories are still here." : lens.explainer + " Pull down to refresh.",
                               loading: model.phase == .refreshing || model.phase == .launching)
                    .frame(minHeight: 420)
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
            .onChange(of: current) { old, _ in
                Haptics.selection()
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

struct EmptyStateView: View {
    let symbol: String, title: String, message: String
    var loading = false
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
        }
        .frame(maxWidth: 360, alignment: .leading)
        .padding(Tokens.Space.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// Indeterminate loader in the app's own language: spectrum bands pulsing one after another.
struct LoadingSpectrum: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { ctx in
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
