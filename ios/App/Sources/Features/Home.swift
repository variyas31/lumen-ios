import SwiftUI
import LumenCore
import LumenDesign

/// Home: swipeable feed tabs (For You, Top, Latest, Finance, Local, topics...) along the top;
/// within a tab, a full-screen vertical story pager (one story per screen, ~60-second reads).
///
/// Gesture grammar (no conflicts with each other or with iOS edge gestures):
///   vertical swipe   -> next / previous story
///   horizontal swipe -> next / previous tab (Home only)
///   double tap       -> "more like this" (heart burst + haptic)
///   long press       -> actions menu (save, read later, less like this, hide topic, share, report)
///   tap "More"       -> story detail: perspectives, timeline, reading modes, original link
/// Rush mode and onboarding training use a card deck where horizontal swipes mean save / skip.
/// Every gesture has a visible button and a VoiceOver action.
struct HomeView: View {
    @Environment(AppModel.self) private var model
    @State private var tab: HomeTab = .forYou
    @State private var showRush = false
    @State private var detail: Story?

    var tabs: [HomeTab] {
        [.forYou, .top, .latest, .finance, .local] + [Topic.world, .technology, .science, .sport, .health, .culture].map(HomeTab.topic)
    }

    var body: some View {
        AdaptiveContainer {
            VStack(spacing: 0) {
                TabStrip(tabs: tabs, selection: $tab)
                StatusBanner()
                TabView(selection: $tab) {
                    ForEach(tabs) { t in
                        StoryPager(items: model.feed(for: t), onOpen: { detail = $0 })
                            .tag(t)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
            }
            .background(Theme.canvas)
            .overlay(alignment: .bottomTrailing) {
                Button { showRush = true } label: {
                    Label("Rush: last 24h", systemImage: "bolt.fill")
                        .textStyle(Tokens.Typography.label)
                        .padding(.horizontal, Tokens.Space.lg).padding(.vertical, Tokens.Space.md)
                }
                .buttonStyle(.glassProminent)
                .padding(Tokens.Space.lg)
                .accessibilityHint("A timed catch-up of the most important stories from the last 24 hours")
            }
        } secondary: {
            if let d = detail ?? model.feed(for: tab).first?.story {
                StoryDetailView(story: d)
            } else {
                EmptyStateView(symbol: "newspaper", title: "Pick a story", message: "Stories open here.")
            }
        } controls: {
            StoryControls(story: detail ?? model.feed(for: tab).first?.story)
        }
        .sheet(item: $detail) { StoryDetailView(story: $0).presentationDetents([.large]) }
        .fullScreenCover(isPresented: $showRush) { RushView() }
        .refreshable { await model.refresh() }
    }
}

struct TabStrip: View {
    let tabs: [HomeTab]
    @Binding var selection: HomeTab
    @Namespace private var underline
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Tokens.Space.xl) {
                    ForEach(tabs) { t in
                        Button { selection = t } label: {
                            VStack(spacing: Tokens.Space.xs) {
                                Text(t.title)
                                    .textStyle(Tokens.Typography.label)
                                    .foregroundStyle(selection == t ? Theme.ink : Theme.inkTertiary)
                                Capsule().fill(selection == t ? Theme.ink : .clear).frame(height: 2)
                                    .matchedGeometryEffect(id: selection == t ? "u" : t.id, in: underline)
                            }
                            .frame(minHeight: Tokens.Layout.minTapTarget)
                        }
                        .id(t)
                        .accessibilityAddTraits(selection == t ? .isSelected : [])
                    }
                }
                .padding(.horizontal, Tokens.Space.lg)
            }
            .onChange(of: selection) { _, new in
                withAnimation(Motion.spring(Tokens.Motion.snappy, reduceMotion: reduceMotion)) { reader.scrollTo(new, anchor: .center) }
            }
        }
        .sensoryFeedback(.selection, trigger: selection)
    }
}

struct StoryPager: View {
    @Environment(AppModel.self) private var model
    let items: [RankedStory]
    var onOpen: (Story) -> Void
    @State private var current: String?
    @State private var enteredAt = Date()

    var body: some View {
        if items.isEmpty {
            EmptyStateView(symbol: "sparkles", title: model.phase == .refreshing ? "Gathering today's news" : "Nothing here yet",
                           message: model.phase == .offline ? "You're offline. Saved stories are still available." : "Pull to refresh.")
        } else {
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(items, id: \.story.id) { item in
                        StoryCard(item: item, onOpen: { onOpen(item.story) })
                            .containerRelativeFrame([.horizontal, .vertical])
                            .id(item.story.id)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollIndicators(.hidden)
            .scrollPosition(id: $current)
            .onChange(of: current) { old, _ in
                // Implicit signal: dwell time on the card we just left.
                if let old, let s = items.first(where: { $0.story.id == old })?.story {
                    let dwell = Date().timeIntervalSince(enteredAt)
                    model.record(dwell < 1.5 ? .skipped(seconds: dwell) : .read(seconds: dwell), for: s)
                }
                enteredAt = Date()
            }
            .sensoryFeedback(.selection, trigger: current)
            .ignoresSafeArea(edges: .bottom)
        }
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
