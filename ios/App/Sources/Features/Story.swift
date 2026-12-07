import SwiftUI
import LumenCore
import LumenDesign

/// Full-screen story card: edge-to-edge photo (only when the source permits images), otherwise
/// a typographic hero in the topic's accent. Never AI-generated imagery of real events.
struct StoryCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let item: RankedStory
    var onOpen: () -> Void
    @State private var summary: StorySummary?
    @State private var liked = false

    var story: Story { item.story }
    var topic: Topic? { story.topics.first }
    var lead: Article? { model.articles(of: story).first }
    /// Best photo in the cluster: any member article whose source permits images. Credited to that outlet.
    var photo: Article? { model.articles(of: story).first { $0.imageURL != nil } }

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
                } else if summary == nil {
                    SkeletonLines(count: 4)
                }
                Spacer(minLength: 0)
                footer
            }
            .padding(.horizontal, Tokens.Space.xl)
            .padding(.vertical, Tokens.Space.lg)
            .frame(maxWidth: Tokens.Layout.readingMeasureMax, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.surface)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { like() }
        .contextMenu { StoryActions(story: story) }
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "More like this") { like() }
        .accessibilityAction(named: "Save") { model.toggleBookmark(story) }
        .accessibilityAction(named: "Open details") { onOpen() }
        .task(id: story.id) {
            summary = await model.summary(for: story, mode: model.library.readingStyle.suggestedMode(at: Date()))
        }
    }

    @ViewBuilder private var hero: some View {
        ZStack(alignment: .bottomLeading) {
            if let p = photo, let url = p.imageURL {
                DownsampledImage(url: url).frame(maxWidth: .infinity).aspectRatio(Tokens.Layout.cardImageAspect, contentMode: .fill).clipped()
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
                Image(systemName: "heart.fill").font(.system(size: 72)).foregroundStyle(.white)
                    .shadow(radius: 12).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(reduceMotion ? .opacity : .scale.combined(with: .opacity))
            }
        }
    }

    private var kicker: some View {
        HStack(spacing: Tokens.Space.sm) {
            if story.publisherCount >= 4 {
                Label("\(story.publisherCount) sources", systemImage: "square.stack.3d.up").foregroundStyle(Theme.ink)
            }
            if let t = topic { Text(t.rawValue).foregroundStyle(Theme.topic(t)) }
            Text(story.lastUpdatedAt, format: .relative(presentation: .named)).foregroundStyle(Theme.inkTertiary)
        }
        .textStyle(Tokens.Typography.kicker)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.sm) {
            if let s = summary { AIDisclosure(summary: s) }
            HStack {
                if let a = lead {
                    Text(model.publisherName(a.publisherID)).textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkSecondary)
                }
                Spacer()
                Button { model.toggleBookmark(story) } label: {
                    Image(systemName: model.isBookmarked(story) ? "bookmark.fill" : "bookmark")
                }
                .sensoryFeedback(.success, trigger: model.isBookmarked(story))
                .accessibilityLabel(model.isBookmarked(story) ? "Remove bookmark" : "Bookmark")
                if let url = lead?.url { ShareLink(item: url) { Image(systemName: "square.and.arrow.up") } }
                Button("More", action: onOpen).buttonStyle(.glass)
            }
            .frame(minHeight: Tokens.Layout.minTapTarget)
            .font(.title3)
            .tint(Theme.ink)
            if let reason = item.explanation.reasons.first {
                Text(ReasonText.text(reason)).textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkTertiary)
            }
        }
    }

    private func like() {
        model.record(.liked, for: story)
        withAnimation(Motion.spring(Tokens.Motion.snappy, reduceMotion: reduceMotion)) { liked = true }
        Task { try? await Task.sleep(for: .milliseconds(700)); withAnimation { liked = false } }
    }
}

struct AIDisclosure: View {
    let summary: StorySummary
    var body: some View {
        let text: String = switch summary.engine {
        case .onDeviceModel: "Summarised by Apple Intelligence on your iPhone · checked against sources"
        case .privateCloudCompute: "Summarised with Apple Private Cloud Compute · checked against sources"
        case .extractive: "Key sentences from the sources, selected on your iPhone"
        case .publisherText: "Publisher's own text"
        }
        Label(text, systemImage: summary.isAIGenerated ? "apple.intelligence" : "text.alignleft")
            .textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkTertiary)
    }
}

enum ReasonText {
    static func text(_ r: RankingExplanation.Reason) -> String {
        switch r {
        case .majorStory(let n): "Major story · covered by \(n) publishers"
        case .followedTopic(let t): "Because you follow \(t.rawValue.capitalized)"
        case .followedStory: "A story you follow has an update"
        case .yourCountry(let c): "News from \(Locale.current.localizedString(forRegionCode: c) ?? c)"
        case .readsSimilar(let t): "You often read \(t.rawValue.capitalized)"
        case .discovery: "Something different"
        case .fresh: "Just in"
        }
    }
}

struct StoryActions: View {
    @Environment(AppModel.self) private var model
    let story: Story
    var body: some View {
        Button { model.toggleBookmark(story) } label: { Label(model.isBookmarked(story) ? "Remove bookmark" : "Bookmark", systemImage: "bookmark") }
        Button { model.addToReadLater(story) } label: { Label("Read later", systemImage: "clock") }
        Button { model.record(.disliked, for: story); model.rerank() } label: { Label("Show less like this", systemImage: "hand.thumbsdown") }
        if let t = story.topics.first {
            Button(role: .destructive) { model.record(.hidTopic, for: story); model.rerank() } label: { Label("Hide \(t.rawValue.capitalized)", systemImage: "eye.slash") }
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
    @Environment(\.openURL) private var openURL
    let story: Story
    @State private var mode: SummaryMode = .standard
    @State private var summary: StorySummary?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.Space.xl) {
                Text(summary?.headline ?? story.representativeTitle).textStyle(Tokens.Typography.display).foregroundStyle(Theme.ink)
                Picker("Reading mode", selection: $mode) {
                    Text("Brief").tag(SummaryMode.ultra)
                    Text("Standard").tag(SummaryMode.standard)
                    Text("Detailed").tag(SummaryMode.detailed)
                    Text("Bullets").tag(SummaryMode.bullets)
                    Text("Simple").tag(SummaryMode.simple)
                }
                .pickerStyle(.segmented)
                if let s = summary {
                    Text(s.body).textStyle(Tokens.Typography.summary).foregroundStyle(Theme.ink)
                    AIDisclosure(summary: s)
                } else { SkeletonLines(count: 5) }

                if let delta = model.whatChanged(story) {
                    section("What changed since you last read") {
                        ForEach(delta.newArticles) { a in
                            Label(a.title, systemImage: "sparkle").textStyle(Tokens.Typography.body).foregroundStyle(Theme.ink)
                        }
                        if !delta.newFigures.isEmpty {
                            Text("New figures: " + delta.newFigures.joined(separator: ", ")).textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkSecondary)
                        }
                    }
                }
                if let s = summary, !s.body.isEmpty {
                    DisclosureGroup("Evidence") { EvidenceView(report: model.evidence(for: story, text: s.body)) }
                        .textStyle(Tokens.Typography.label)
                }
                section("Coverage") {
                    ForEach(model.articles(of: story)) { a in
                        Button { if let u = model.safeURL(a.url) { openURL(u) } } label: {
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
                            Label(e.claim.rawValue.capitalized, systemImage: Theme.claim(e.claim).symbol)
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
                        Label(r.kind.rawValue.capitalized, systemImage: Theme.claim(r.kind).symbol).foregroundStyle(Theme.claim(r.kind).color)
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
            Text(report.strict ? "Strict checking applied (consequential topic)." : "Standard checking applied.")
                .textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkTertiary)
        }
    }

    func statusText(_ r: EvidenceRecord) -> String {
        switch r.status {
        case .supported: "Supported by \(r.independentSourceCount) independent source\(r.independentSourceCount == 1 ? "" : "s")"
        case .partiallySupported: "Partly supported"
        case .unsupported: "Not found in sources"
        case .disputed: "Sources disagree"
        }
    }
}
