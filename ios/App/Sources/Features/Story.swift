import SwiftUI
import LumenCore
import LumenDesign

/// Full-screen story card: edge-to-edge photo when the source allows photos (and Settings allow
/// them on this network), otherwise a calm colour block in the topic's colour. Never AI images.
struct StoryCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let item: RankedStory
    var upNext: Story? = nil
    var onOpen: () -> Void
    var onUpNext: () -> Void = {}
    /// Swipe right: show less like this (the pager moves on and offers Undo / Why).
    var onLessLikeThis: () -> Void = {}
    @State private var summary: StorySummary?
    @State private var mode: SummaryMode?
    @State private var liked = false
    @State private var showPhoto = false
    @State private var showReasons = false
    @State private var link: URL?
    @State private var swipeX: CGFloat = 0

    var story: Story { item.story }
    var topic: Topic? { story.topics.first }
    var lead: Article? { model.articles(of: story).first }
    /// Best photo in the story: from any outlet whose terms allow photos. Credited to that outlet.
    var photo: Article? { model.showPhotos ? model.articles(of: story).first { $0.imageURL != nil } : nil }
    var activeMode: SummaryMode { mode ?? model.cardSummaryMode }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            hero
            VStack(alignment: .leading, spacing: Tokens.Space.md) {
                kicker
                Text(summary?.headline ?? story.representativeTitle)
                    .textStyle(Tokens.Typography.headline)
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                if let body = summary?.body, !body.isEmpty {
                    Text(body).textStyle(Tokens.Typography.summary).foregroundStyle(Theme.inkSecondary)
                        .contentTransition(.opacity)
                } else if summary == nil {
                    SkeletonLines(count: 4)
                }
                Spacer(minLength: 0)
                footer
                if model.library.settings.showUpNext, let next = upNext { upNextBar(next) }
            }
            .padding(.horizontal, Tokens.Space.xl)
            .padding(.vertical, Tokens.Space.lg)
            .frame(maxWidth: Tokens.Layout.readingMeasureMax, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.surface)
        .offset(x: swipeX)
        .rotationEffect(.degrees(reduceMotion ? 0 : Double(swipeX / 40)), anchor: .bottom)
        .overlay { swipeStamp }
        .contentShape(Rectangle())
        // Double-tap: save (bookmark).
        .onTapGesture(count: 2) { save() }
        // Sideways swipes, TikTok x Tinder style: right = show less like this, left = read the original article.
        .simultaneousGesture(DragGesture(minimumDistance: 24).onChanged { v in
            guard abs(v.translation.width) > abs(v.translation.height) * 1.4 else { return }
            let before = abs(swipeX) > 90
            swipeX = v.translation.width
            if (abs(swipeX) > 90) != before { Haptics.soft() }
        }.onEnded { v in
            let w = v.translation.width
            if abs(w) > 90 && abs(w) > abs(v.translation.height) * 1.4 {
                if w > 0 { Haptics.firm(); onLessLikeThis() }
                else if let a = lead { Haptics.tap(); link = a.url }
            }
            withAnimation(.spring(duration: 0.3)) { swipeX = 0 }
        })
        // Pinch: spread for a longer summary, pinch for a shorter one.
        .simultaneousGesture(MagnifyGesture().onEnded { v in
            if v.magnification > 1.15 { changeLength(longer: true) } else if v.magnification < 0.87 { changeLength(longer: false) }
        })
        .contextMenu { StoryActions(story: story, onLessLikeThis: { showReasons = true }) } preview: {
            StoryPeek(story: story, summary: summary)
        }
        .sheet(isPresented: $showReasons) { LessLikeThisSheet(story: story) }
        .fullScreenCover(isPresented: $showPhoto) {
            if let p = photo, let url = p.imageURL { PhotoViewer(url: url, credit: model.publisherName(p.publisherID)) }
        }
        .opensLinks($link)
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Save") { save() }
        .accessibilityAction(named: "Show less like this") { onLessLikeThis() }
        .accessibilityAction(named: "Read the original article") { if let a = lead { link = a.url } }
        .accessibilityAction(named: "More like this") { like() }
        .accessibilityAction(named: "Longer summary") { changeLength(longer: true) }
        .accessibilityAction(named: "Shorter summary") { changeLength(longer: false) }
        .accessibilityAction(named: "All outlets and timeline") { onOpen() }
        .task(id: "\(story.id)-\(activeMode.rawValue)") {
            summary = await model.summary(for: story, mode: activeMode)
        }
    }

    @ViewBuilder private var hero: some View {
        ZStack(alignment: .bottomLeading) {
            if let p = photo, let url = p.imageURL {
                DownsampledImage(url: url).frame(maxWidth: .infinity).aspectRatio(Tokens.Layout.cardImageAspect, contentMode: .fill).clipped()
                    .contentShape(Rectangle())
                    .onTapGesture { Haptics.tap(); showPhoto = true }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel("Photo. Opens full screen")
                    .overlay(alignment: .bottomTrailing) {
                        Text("Photo: \(model.publisherName(p.publisherID))").textStyle(Tokens.Typography.meta)
                            .foregroundStyle(.white).padding(Tokens.Space.sm)
                            .background(.ultraThinMaterial, in: .capsule).padding(Tokens.Space.sm)
                    }
            } else {
                LinearGradient(colors: [Theme.topic(topic), Theme.topic(topic).opacity(0.55)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    .aspectRatio(Tokens.Layout.cardImageAspect * 1.4, contentMode: .fit)
                    .overlay(alignment: .bottomLeading) {
                        Image(systemName: "text.quote").font(.system(size: 64, weight: .ultraLight)).foregroundStyle(.white.opacity(0.35)).padding(Tokens.Space.xl)
                    }
            }
            if liked {
                Image(systemName: "bookmark.fill").font(.system(size: 72)).foregroundStyle(.white)
                    .shadow(radius: 12).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(reduceMotion ? .opacity : .scale.combined(with: .opacity))
            }
        }
    }

    private var kicker: some View {
        HStack(spacing: Tokens.Space.sm) {
            if story.publisherCount >= 2 {
                Label("\(story.publisherCount) outlets", systemImage: "square.stack.3d.up").foregroundStyle(Theme.ink)
            }
            if let t = topic { Text(t.displayName).foregroundStyle(Theme.topic(t)) }
            Text(story.lastUpdatedAt, format: .relative(presentation: .named)).foregroundStyle(Theme.inkTertiary)
            if model.isFollowing(story) { Image(systemName: "bell.fill").foregroundStyle(Theme.accent).accessibilityLabel("Following") }
        }
        .textStyle(Tokens.Typography.kicker)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.sm) {
            if let s = summary { AIDisclosure(summary: s) }
            HStack(spacing: Tokens.Space.lg) {
                if let a = lead {
                    Button { link = a.url } label: {
                        Text(model.publisherName(a.publisherID)).textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkSecondary).underline()
                    }
                    .accessibilityHint("Opens the original article")
                }
                Spacer()
                Button { Haptics.success(); model.toggleBookmark(story) } label: {
                    Image(systemName: model.isBookmarked(story) ? "bookmark.fill" : "bookmark")
                }
                .accessibilityLabel(model.isBookmarked(story) ? "Remove from saved" : "Save")
                Button { Haptics.soft(); showReasons = true } label: { Image(systemName: "hand.thumbsdown") }
                    .accessibilityLabel("Show less like this")
                if let url = lead?.url { ShareLink(item: url) { Image(systemName: "square.and.arrow.up") } }
                Button(story.publisherCount > 1 ? "\(story.publisherCount) outlets" : "Full story", action: onOpen).buttonStyle(.glass)
            }
            .frame(minHeight: Tokens.Layout.minTapTarget)
            .font(.title3)
            .tint(Theme.ink)
            if let reason = item.explanation.reasons.first {
                Text(ReasonText.text(reason)).textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkTertiary)
            }
        }
    }

    private func upNextBar(_ next: Story) -> some View {
        Button { Haptics.tap(); onUpNext() } label: {
            HStack(spacing: Tokens.Space.sm) {
                Text("UP NEXT").textStyle(Tokens.Typography.kicker).foregroundStyle(Theme.accent)
                Text(next.representativeTitle).textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkSecondary).lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").foregroundStyle(Theme.inkTertiary)
            }
            .padding(.vertical, Tokens.Space.sm)
            .overlay(alignment: .top) { Rectangle().fill(Theme.hairline).frame(height: 1) }
        }
        .accessibilityLabel("Up next: \(next.representativeTitle)")
    }

    private func like() {
        Haptics.success()
        model.record(.liked, for: story)
    }

    private func save() {
        Haptics.success()
        if !model.isBookmarked(story) { model.toggleBookmark(story) }
        withAnimation(Motion.spring(Tokens.Motion.snappy, reduceMotion: reduceMotion)) { liked = true }
        Task { try? await Task.sleep(for: .milliseconds(700)); withAnimation { liked = false } }
    }

    @ViewBuilder private var swipeStamp: some View {
        if abs(swipeX) > 40 {
            Label(swipeX > 0 ? "Show less" : "Read at \(lead.map { model.publisherName($0.publisherID) } ?? "source")",
                  systemImage: swipeX > 0 ? "hand.thumbsdown.fill" : "safari")
                .textStyle(Tokens.Typography.label)
                .padding(Tokens.Space.md)
                .background(.thinMaterial, in: .capsule)
                .opacity(min(1, Double(abs(swipeX) - 40) / 50))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: swipeX > 0 ? .topLeading : .topTrailing)
                .padding(Tokens.Space.xl)
                .allowsHitTesting(false)
        }
    }

    private func changeLength(longer: Bool) {
        let order: [SummaryMode] = [.ultra, .standard, .detailed]
        let i = order.firstIndex(of: activeMode) ?? 1
        let next = order[max(0, min(order.count - 1, i + (longer ? 1 : -1)))]
        guard next != activeMode else { Haptics.warning(); return }
        Haptics.firm()
        withAnimation(.snappy) { mode = next }
        if longer { model.library.readingStyle.record(dwellSeconds: 0, expanded: true, at: Date()) }
    }
}

/// What you see while pressing and holding a card.
struct StoryPeek: View {
    @Environment(AppModel.self) private var model
    let story: Story
    let summary: StorySummary?
    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.sm) {
            Text(story.representativeTitle).textStyle(Tokens.Typography.headlineSm)
            if let b = summary?.body { Text(b).textStyle(Tokens.Typography.body).foregroundStyle(Theme.inkSecondary).lineLimit(6) }
            Text(model.articles(of: story).map { model.publisherName($0.publisherID) }.uniqued().joined(separator: " · "))
                .textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkTertiary)
        }
        .padding(Tokens.Space.lg)
        .frame(width: 340, alignment: .leading)
    }
}

extension Array where Element: Hashable {
    func uniqued() -> [Element] { var seen = Set<Element>(); return filter { seen.insert($0).inserted } }
}

/// "Show less like this" with one tap for the reason (Breef's feedback, without a long form).
struct LessLikeThisSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let story: Story
    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(FeedbackReason.allCases) { r in
                        Button {
                            Haptics.success()
                            model.feedback(r, on: story)
                            dismiss()
                        } label: { Label(r.title, systemImage: r.symbol).foregroundStyle(Theme.ink) }
                    }
                } footer: {
                    Text("This only changes your feed on this iPhone. You can undo it in Settings > Your feed.")
                }
            }
            .navigationTitle("Why show less?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents([.medium])
    }
}

struct AIDisclosure: View {
    let summary: StorySummary
    var body: some View {
        let text: String = switch summary.engine {
        case .onDeviceModel: "Summary written on your iPhone and checked against the articles"
        case .privateCloudCompute: "Summary written with Apple's private cloud and checked against the articles"
        case .extractive: "Key sentences taken straight from the articles"
        case .publisherText: "The outlet's own words"
        }
        Label(text, systemImage: summary.isAIGenerated ? "apple.intelligence" : "text.alignleft")
            .textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkTertiary)
    }
}

enum ReasonText {
    static func text(_ r: RankingExplanation.Reason) -> String {
        switch r {
        case .majorStory(let n): "Big story · \(n) outlets are covering it"
        case .followedTopic(let t): "Because you follow \(t.displayName)"
        case .followedStory: "Update on a story you follow"
        case .yourCountry(let c): "News from \(Locale.current.localizedString(forRegionCode: c) ?? c)"
        case .readsSimilar(let t): "You often read \(t.displayName)"
        case .discovery: "Something different"
        case .fresh: "Just in"
        }
    }
}

struct StoryActions: View {
    @Environment(AppModel.self) private var model
    let story: Story
    var onLessLikeThis: () -> Void = {}
    var body: some View {
        Button { Haptics.success(); model.toggleBookmark(story) } label: {
            Label(model.isBookmarked(story) ? "Remove from saved" : "Save", systemImage: model.isBookmarked(story) ? "bookmark.slash" : "bookmark")
        }
        Button { Haptics.tap(); model.addToReadLater(story) } label: { Label("Read later", systemImage: "clock") }
        Button { Haptics.tap(); model.toggleFollow(story) } label: {
            Label(model.isFollowing(story) ? "Stop following this story" : "Follow this story", systemImage: model.isFollowing(story) ? "bell.slash" : "bell")
        }
        Button { Haptics.success(); model.record(.liked, for: story) } label: { Label("More like this", systemImage: "hand.thumbsup") }
        Button { onLessLikeThis() } label: { Label("Show less like this…", systemImage: "hand.thumbsdown") }
        if let url = model.articles(of: story).first?.url {
            ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
        }
    }
}

struct SkeletonLines: View {
    let count: Int
    @State private var phase = false
    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.sm) {
            ForEach(0..<count, id: \.self) { i in
                RoundedRectangle(cornerRadius: Tokens.Radius.xs).fill(Theme.hairline)
                    .frame(height: 14).frame(maxWidth: i == count - 1 ? 180 : .infinity)
            }
        }
        .opacity(phase ? 0.5 : 1)
        .animation(.easeInOut(duration: 0.9).repeatForever(), value: phase)
        .onAppear { phase = true }
        .accessibilityLabel("Loading summary")
    }
}

/// Story detail: reading modes, what's agreed vs. different, multi-publisher perspectives, timeline.
struct StoryDetailView: View {
    @Environment(AppModel.self) private var model
    let story: Story
    @State private var mode: SummaryMode = .standard
    @State private var summary: StorySummary?
    @State private var link: URL?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.Space.xl) {
                Text(summary?.headline ?? story.representativeTitle).textStyle(Tokens.Typography.display).foregroundStyle(Theme.ink)
                Picker("Length", selection: $mode) {
                    Text("Short").tag(SummaryMode.ultra)
                    Text("Normal").tag(SummaryMode.standard)
                    Text("Longer").tag(SummaryMode.detailed)
                    Text("Points").tag(SummaryMode.bullets)
                    Text("Simple").tag(SummaryMode.simple)
                }
                .pickerStyle(.segmented)
                .onChange(of: mode) { Haptics.selection() }
                HStack {
                    Button { Haptics.tap(); model.toggleFollow(story) } label: {
                        Label(model.isFollowing(story) ? "Following" : "Follow", systemImage: model.isFollowing(story) ? "bell.fill" : "bell")
                    }
                    Button { Haptics.success(); model.toggleBookmark(story) } label: {
                        Label(model.isBookmarked(story) ? "Saved" : "Save", systemImage: model.isBookmarked(story) ? "bookmark.fill" : "bookmark")
                    }
                    if let url = model.articles(of: story).first?.url { ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") } }
                }
                .buttonStyle(.glass)
                if let s = summary {
                    Text(s.body).textStyle(Tokens.Typography.summary).foregroundStyle(Theme.ink)
                    AIDisclosure(summary: s)
                } else { SkeletonLines(count: 5) }

                if let delta = model.whatChanged(story) {
                    section("New since you last looked") {
                        ForEach(delta.newArticles) { a in
                            Label(a.title, systemImage: "sparkle").textStyle(Tokens.Typography.body).foregroundStyle(Theme.ink)
                        }
                        if !delta.newFigures.isEmpty {
                            Text("New figures: " + delta.newFigures.joined(separator: ", ")).textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkSecondary)
                        }
                    }
                }
                if let s = summary, !s.body.isEmpty {
                    DisclosureGroup("How we checked this summary") { EvidenceView(report: model.evidence(for: story, text: s.body)) }
                        .textStyle(Tokens.Typography.label)
                }
                section("Who's reporting it") {
                    ForEach(model.articles(of: story)) { a in
                        Button { Haptics.tap(); link = a.url } label: {
                            VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                                Text(model.publisherName(a.publisherID)).textStyle(Tokens.Typography.kicker).foregroundStyle(Theme.inkTertiary)
                                Text(a.title).textStyle(Tokens.Typography.body).foregroundStyle(Theme.ink).multilineTextAlignment(.leading)
                                Text(a.publishedAt, format: .dateTime.hour().minute().day().month()).textStyle(Tokens.Typography.numeric).foregroundStyle(Theme.inkTertiary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .accessibilityHint("Opens the original article on the publisher's site")
                    }
                }
                section("Timeline") { TimelineView_(entries: TimelineBuilder.build(model.articles(of: story))) }
            }
            .padding(Tokens.Space.xl)
            .frame(maxWidth: Tokens.Layout.readingMeasureMax)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.canvas)
        .opensLinks($link)
        .task(id: "\(story.id)-\(mode.rawValue)") { summary = await model.summary(for: story, mode: mode) }
        .onDisappear { model.markSeen(story) }
    }

    @ViewBuilder func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.md) {
            Text(title).textStyle(Tokens.Typography.kicker).foregroundStyle(Theme.inkSecondary)
            content()
        }
    }
}

/// Vertical event timeline. Milestones get a filled node; new figures are called out.
struct TimelineView_: View {
    @Environment(AppModel.self) private var model
    let entries: [StoryTimelineEntry]
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(entries.enumerated()), id: \.element.id) { i, e in
                HStack(alignment: .top, spacing: Tokens.Space.md) {
                    VStack(spacing: 0) {
                        Circle().fill(e.isMilestone ? Theme.claim(e.claim).color : Theme.hairline).frame(width: 12, height: 12)
                        if i < entries.count - 1 { Rectangle().fill(Theme.hairline).frame(width: 2).frame(maxHeight: .infinity) }
                    }
                    VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                        HStack {
                            Text(e.time, format: .dateTime.hour().minute()).textStyle(Tokens.Typography.numeric)
                            Label(ClaimWords.label(e.claim), systemImage: Theme.claim(e.claim).symbol)
                                .textStyle(Tokens.Typography.meta).foregroundStyle(Theme.claim(e.claim).color)
                        }
                        Text(e.headline).textStyle(Tokens.Typography.body).foregroundStyle(Theme.ink)
                        if !e.newFigures.isEmpty {
                            Text("New figures: " + e.newFigures.joined(separator: ", ")).textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkSecondary)
                        }
                        Text(([e.publisherID] + e.alsoReportedBy).map(model.publisherName).joined(separator: " · "))
                            .textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkTertiary)
                    }
                    .padding(.bottom, Tokens.Space.lg)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// Tabletop bottom half: large, easy controls for the story shown above the fold.
struct StoryControls: View {
    @Environment(AppModel.self) private var model
    let story: Story?
    var body: some View {
        HStack(spacing: Tokens.Space.xxl) {
            if let s = story {
                Button { model.toggleBookmark(s) } label: { Label("Save", systemImage: model.isBookmarked(s) ? "bookmark.fill" : "bookmark") }
                Button { model.addToReadLater(s) } label: { Label("Later", systemImage: "clock") }
                Button { model.record(.disliked, for: s); model.rerank() } label: { Label("Less", systemImage: "hand.thumbsdown") }
            }
        }
        .labelStyle(.titleAndIcon)
        .buttonStyle(.glass)
        .controlSize(.extraLarge)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.surfaceRaised)
    }
}

/// Evidence Mode: each sentence, its status, which publishers support it, how many are independent.
struct EvidenceView: View {
    @Environment(AppModel.self) private var model
    let report: EvidenceReport
    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.lg) {
            ForEach(Array(report.records.enumerated()), id: \.offset) { _, r in
                VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                    Text(r.claim).textStyle(Tokens.Typography.body).foregroundStyle(Theme.ink)
                    HStack(spacing: Tokens.Space.sm) {
                        Label(ClaimWords.label(r.kind), systemImage: Theme.claim(r.kind).symbol).foregroundStyle(Theme.claim(r.kind).color)
                        Text(statusText(r)).foregroundStyle(Theme.inkSecondary)
                    }
                    .textStyle(Tokens.Typography.meta)
                    ForEach(r.supports, id: \.articleID) { s in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(model.publisherName(s.publisherID)) · \(s.publishedAt.formatted(date: .abbreviated, time: .shortened))")
                                .textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkTertiary)
                            if let e = s.excerpt { Text("\u{201C}\(e)\u{201D}").textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkSecondary) }
                        }
                    }
                }
                .accessibilityElement(children: .combine)
            }
            Text(report.strict ? "Extra-careful checking, because this topic affects people's safety, health, money or votes." : "Each sentence was matched against the articles.")
                .textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkTertiary)
        }
    }

    func statusText(_ r: EvidenceRecord) -> String {
        switch r.status {
        case .supported: "Found in \(r.independentSourceCount) separate outlet\(r.independentSourceCount == 1 ? "" : "s")"
        case .partiallySupported: "Partly found in the articles"
        case .unsupported: "Not found in the articles"
        case .disputed: "Outlets disagree"
        }
    }
}

/// Plain words for how sure a statement is.
enum ClaimWords {
    static func label(_ k: ClaimKind) -> String {
        switch k {
        case .confirmed: "Confirmed"
        case .official: "Official statement"
        case .allegation: "Alleged"
        case .developing: "Still developing"
        case .opinion: "Opinion"
        case .prediction: "Prediction"
        case .estimate: "Estimate"
        case .analysis: "Analysis"
        case .disputed: "Disputed"
        case .unverified: "Not yet confirmed"
        }
    }
}
