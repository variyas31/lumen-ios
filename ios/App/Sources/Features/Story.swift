import SwiftUI
import LumenCore
import LumenDesign

/// Full-screen story card: edge-to-edge photo when the source allows photos (and Settings allow
/// them on this network), otherwise a calm colour block in the topic's colour. Never AI images.
struct StoryCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let item: RankedStory
    /// True for the card on screen: replays the Coverage Spectrum sweep.
    var isCurrent: Bool = true
    var upNext: Story? = nil
    var onOpen: () -> Void
    var onUpNext: () -> Void = {}
    /// Swipe right: show less like this (the pager moves on and offers Undo / Why).
    var onLessLikeThis: () -> Void = {}
    @State private var summary: StorySummary?
    @State private var mode: SummaryMode?
    @State private var saves = 0
    @State private var showPhoto = false
    @State private var showReasons = false
    @State private var link: URL?
    @State private var swipeX: CGFloat = 0
    /// Distance at which a sideways swipe commits.
    private let swipeThreshold: CGFloat = 110

    var story: Story { item.story }
    var topic: Topic? { story.topics.first }
    var lead: Article? { model.articles(of: story).first }
    /// Best photo in the story: from any outlet whose terms allow photos. Credited to that outlet.
    var photo: Article? { model.showPhotos ? model.articles(of: story).first { $0.imageURL != nil } : nil }
    var activeMode: SummaryMode { mode ?? model.cardSummaryMode }
    var isDeveloping: Bool {
        Date().timeIntervalSince(story.lastUpdatedAt) < 3 * 3600 && story.lastUpdatedAt > story.firstReportedAt.addingTimeInterval(1800)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            hero
            VStack(alignment: .leading, spacing: Tokens.Space.md) {
                kicker
                    .padding(.top, photo == nil ? Tokens.Space.sm : 0)
                // Without a photo, typography leads: the headline goes up to display size.
                Text(summary?.headline ?? story.representativeTitle)
                    .textStyle(photo == nil ? Tokens.Typography.display : Tokens.Typography.headline)
                    .foregroundStyle(Theme.ink)
                    .lineLimit(photo == nil ? 6 : 4)
                    .minimumScaleFactor(0.8)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("storyHeadline")
                    .accessibilityHint("Swipe up or down with three fingers for the next story. Actions: save, show less, original article, length.")
                    .accessibilityAction(named: "Save") { save() }
                    .accessibilityAction(named: "Show less like this") { onLessLikeThis() }
                    .accessibilityAction(named: "Read the original article") { if let a = lead { link = a.url } }
                    .accessibilityAction(named: "More like this") { like() }
                    .accessibilityAction(named: "Longer summary") { changeLength(longer: true) }
                    .accessibilityAction(named: "Shorter summary") { changeLength(longer: false) }
                    .accessibilityAction(named: "All outlets and timeline") { onOpen() }
                CoverageSpectrum(bands: model.coverage(of: story), height: photo == nil ? 10 : 6, reveal: isCurrent)
                    .padding(.vertical, Tokens.Space.xxs)
                    .onTapGesture { Haptics.tap(); onOpen() }
                    .accessibilityHint("Shows every outlet and the timeline")
                Group {
                    if let body = summary?.body, !body.isEmpty {
                        Text(body).textStyle(Tokens.Typography.summary).foregroundStyle(Theme.inkSecondary)
                            .contentTransition(.opacity)
                    } else if summary == nil {
                        SkeletonLines(count: 4)
                    }
                }
                .layoutPriority(-1)
                Spacer(minLength: 0)
                footer
                if model.library.settings.showUpNext, let next = upNext { upNextBar(next) }
            }
            .padding(.horizontal, Tokens.Space.xl)
            .padding(.vertical, Tokens.Space.lg)
            .frame(maxWidth: Tokens.Layout.readingMeasureMax, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .lumenCard()
        .overlay { SparkBurst(trigger: saves) }
        .offset(x: swipeX)
        .rotationEffect(.degrees(reduceMotion ? 0 : Double(swipeX / 40)), anchor: .bottom)
        .overlay { swipeStamp }
        .contentShape(.rect(cornerRadius: Tokens.Radius.lg))
        // Double-tap: save (bookmark).
        .onTapGesture(count: 2) { save() }
        // Sideways swipes, TikTok x Tinder style: right = show less like this, left = read the original article.
        // The card follows the finger the whole way and can be stopped or reversed mid-swipe; it commits
        // on distance (a third of the card) or on a flick, and springs back otherwise.
        .simultaneousGesture(DragGesture(minimumDistance: 20).onChanged { v in
            guard abs(v.translation.width) > abs(v.translation.height) * 1.4 || swipeX != 0 else { return }
            if swipeX == 0 { Haptics.prepare() }
            let before = abs(swipeX) > swipeThreshold
            swipeX = v.translation.width
            if (abs(swipeX) > swipeThreshold) != before { Haptics.threshold() }
        }.onEnded { v in
            let w = v.translation.width
            let flick = abs(v.predictedEndTranslation.width) > 320 && abs(v.predictedEndTranslation.width) > abs(w) * 1.5
            let horizontal = abs(w) > abs(v.translation.height) * 1.2
            guard horizontal, abs(w) > swipeThreshold || flick, w.sign == v.predictedEndTranslation.width.sign else {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) { swipeX = 0 }
                return
            }
            if w > 0 {
                // Fly off to the right, then the pager moves on and offers Undo.
                Haptics.firm()
                withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.28, dampingFraction: 0.9)) { swipeX = 700 }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(reduceMotion ? 120 : 200))
                    onLessLikeThis()
                    swipeX = 0
                }
            } else {
                Haptics.tap()
                if let a = lead { link = a.url }
                withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) { swipeX = 0 }
            }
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
        // Each control stays reachable on its own (VoiceOver, Switch Control, UI tests); the gesture
        // shortcuts are offered as actions on the headline, which VoiceOver reads first.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("storyCard")
        .task(id: "\(story.id)-\(activeMode.rawValue)") {
            summary = await model.summary(for: story, mode: activeMode)
        }
    }

    @ViewBuilder private var hero: some View {
        if let p = photo, let url = p.imageURL {
            DownsampledImage(url: url)
                .frame(maxWidth: .infinity)
                .containerRelativeFrame(.vertical) { h, _ in h * 0.36 }
                .clipped()
                .contentShape(Rectangle())
                .onTapGesture { Haptics.tap(); showPhoto = true }
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel("Photo. Opens full screen")
                .overlay(alignment: .bottomLeading) {
                    Text("Photo: \(model.publisherName(p.publisherID))").textStyle(Tokens.Typography.meta)
                        .foregroundStyle(.white)
                        .padding(.horizontal, Tokens.Space.sm).padding(.vertical, Tokens.Space.xs)
                        .background(.black.opacity(0.45), in: .capsule)
                        .padding(Tokens.Space.md)
                }
        }
        // No photo: no placeholder block. The headline and spectrum carry the card.
    }

    private var kicker: some View {
        HStack(spacing: Tokens.Space.sm) {
            StoryTagRow(topic: topic, updated: story.lastUpdatedAt, isDeveloping: isDeveloping)
            if model.isFollowing(story) {
                Image(systemName: "bell.fill").font(.footnote).foregroundStyle(Theme.accent).accessibilityLabel("Following")
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.md) {
            if let s = summary { AIDisclosure(summary: s) }
            HStack(spacing: Tokens.Space.sm) {
                let saved = model.isBookmarked(story)
                Button { Haptics.success(); model.toggleBookmark(story) } label: {
                    Image(systemName: saved ? "bookmark.fill" : "bookmark")
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(IconButtonStyle(active: saved))
                .accessibilityLabel(saved ? "Remove from saved" : "Save")
                .accessibilityIdentifier("saveButton")
                Button { Haptics.soft(); showReasons = true } label: { Image(systemName: "hand.thumbsdown") }
                    .buttonStyle(IconButtonStyle())
                    .accessibilityLabel("Show less like this")
                if let url = lead?.url {
                    ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }
                        .buttonStyle(IconButtonStyle())
                        .accessibilityLabel("Share")
                }
                Spacer(minLength: 0)
                Button(story.publisherCount > 1 ? "\(story.publisherCount) outlets" : "Full story") { Haptics.tap(); onOpen() }
                    .buttonStyle(InkButtonStyle())
                    .frame(maxWidth: 150)
                    .accessibilityIdentifier("openStoryButton")
            }
            HStack(spacing: Tokens.Space.xs) {
                if let a = lead {
                    Button { link = a.url } label: {
                        Label(model.publisherName(a.publisherID), systemImage: "safari")
                            .textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkSecondary)
                    }
                    .accessibilityHint("Opens the original article")
                }
                if let reason = item.explanation.reasons.first {
                    Text(ReasonText.text(reason)).textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkTertiary)
                }
            }
            .lineLimit(1)
        }
    }

    private func upNextBar(_ next: Story) -> some View {
        Button { Haptics.tap(); onUpNext() } label: {
            HStack(spacing: Tokens.Space.sm) {
                Text("Up next").textStyle(Tokens.Typography.kicker).foregroundStyle(Theme.accent)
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
        saves += 1
        AccessibilityNotification.Announcement("Saved").post()
    }

    @ViewBuilder private var swipeStamp: some View {
        if abs(swipeX) > 40 {
            Label(swipeX > 0 ? "Show less" : "Read at \(lead.map { model.publisherName($0.publisherID) } ?? "source")",
                  systemImage: swipeX > 0 ? "hand.thumbsdown.fill" : "safari")
                .textStyle(Tokens.Typography.label)
                .foregroundStyle(Theme.surface)
                .padding(.horizontal, Tokens.Space.lg).padding(.vertical, Tokens.Space.md)
                .background(Theme.ink, in: .capsule)
                .rotationEffect(.degrees(swipeX > 0 ? -6 : 6))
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
        Label {
            Text(text)
        } icon: {
            Image(systemName: summary.isAIGenerated ? "apple.intelligence" : "text.alignleft")
                .foregroundStyle(summary.isAIGenerated ? Theme.accent : Theme.inkTertiary)
        }
        .textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkTertiary)
        .lineLimit(2)
    }
}

enum ReasonText {
    static func text(_ r: RankingExplanation.Reason) -> String {
        switch r {
        case .majorStory(let n): "Big story: \(n) outlets are covering it"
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
    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.sm + 2) {
            ForEach(0..<count, id: \.self) { i in
                Capsule().fill(Theme.hairline)
                    .frame(height: 12).frame(maxWidth: i == count - 1 ? 160 : .infinity)
            }
        }
        .shimmer()
        .accessibilityLabel("Preparing the summary")
    }
}

/// Story detail: length, what's new, how the summary was checked, who's reporting it, timeline.
struct StoryDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let story: Story
    /// False when shown as a pane beside the headline list (nothing to close).
    var showsClose = true
    @State private var mode: SummaryMode = .standard
    @State private var showAsk = false
    @State private var summary: StorySummary?
    @State private var link: URL?
    @State private var showEvidence = false

    var photo: Article? { model.showPhotos ? model.articles(of: story).first { $0.imageURL != nil } : nil }

    var body: some View {
        let bands = model.coverage(of: story)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let p = photo, let url = p.imageURL {
                    DownsampledImage(url: url)
                        .frame(height: 300)
                        .frame(maxWidth: .infinity)
                        .clipped()
                        .visualEffect { content, proxy in
                            // Stretches when pulled down; gentle parallax when scrolled up.
                            let y = proxy.frame(in: .scrollView).minY
                            return content
                                .scaleEffect(y > 0 ? 1 + y / 300 : 1, anchor: .bottom)
                                .offset(y: y > 0 ? 0 : -y * 0.3)
                        }
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: Tokens.Space.xl) {
                    VStack(alignment: .leading, spacing: Tokens.Space.md) {
                        StoryTagRow(topic: story.topics.first, updated: story.lastUpdatedAt)
                        Text(summary?.headline ?? story.representativeTitle)
                            .textStyle(Tokens.Typography.display).foregroundStyle(Theme.ink)
                            .padding(.trailing, photo == nil ? 44 : 0)
                            .accessibilityAddTraits(.isHeader)
                        CoverageSpectrum(bands: bands, height: 10, maxBands: 12)
                    }

                    HStack(spacing: Tokens.Space.sm) {
                        let following = model.isFollowing(story), saved = model.isBookmarked(story)
                        Button { Haptics.tap(); model.toggleFollow(story) } label: {
                            Label(following ? "Following" : "Follow", systemImage: following ? "bell.fill" : "bell")
                                .contentTransition(.symbolEffect(.replace))
                        }
                        Button { Haptics.success(); model.toggleBookmark(story) } label: {
                            Label(saved ? "Saved" : "Save", systemImage: saved ? "bookmark.fill" : "bookmark")
                                .contentTransition(.symbolEffect(.replace))
                        }
                        Button { Haptics.tap(); showAsk = true } label: { Label("Ask", systemImage: "sparkles") }
                            .accessibilityHint("Ask questions about this story")
                            .accessibilityIdentifier("askAboutStory")
                        if let url = model.articles(of: story).first?.url {
                            ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
                        }
                    }
                    .buttonStyle(.glass)

                    ReadingModePicker(mode: $mode)
                        .onChange(of: mode) { Haptics.selection() }

                    Group {
                        if let s = summary {
                            VStack(alignment: .leading, spacing: Tokens.Space.md) {
                                Text(s.body).textStyle(Tokens.Typography.summary).foregroundStyle(Theme.ink)
                                    .textSelection(.enabled)
                                AIDisclosure(summary: s)
                            }
                            .id(s.mode)
                            .transition(.opacity.combined(with: .offset(y: 6)))
                        } else {
                            SkeletonLines(count: 5)
                        }
                    }
                    .animation(Motion.spring(Tokens.Motion.smooth, reduceMotion: reduceMotion), value: summary?.mode)

                    if let delta = model.whatChanged(story) {
                        VStack(alignment: .leading, spacing: Tokens.Space.md) {
                            SectionTitle(text: "New since you last looked")
                            ForEach(delta.newArticles) { a in
                                Label {
                                    Text(a.title).textStyle(Tokens.Typography.body).foregroundStyle(Theme.ink)
                                } icon: {
                                    Image(systemName: "sparkle").foregroundStyle(Theme.accent)
                                }
                            }
                            if !delta.newFigures.isEmpty {
                                Text("New figures: " + delta.newFigures.joined(separator: ", "))
                                    .textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkSecondary)
                            }
                        }
                        .padding(Tokens.Space.lg)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.accent.opacity(0.08), in: .rect(cornerRadius: Tokens.Radius.md, style: .continuous))
                    }

                    if let s = summary, !s.body.isEmpty {
                        VStack(alignment: .leading, spacing: Tokens.Space.md) {
                            Button {
                                Haptics.tap()
                                withAnimation(Motion.spring(Tokens.Motion.smooth, reduceMotion: reduceMotion)) { showEvidence.toggle() }
                            } label: {
                                HStack {
                                    SectionTitle(text: "How we checked this summary", detail: "Each sentence, and which outlets back it up")
                                    Spacer()
                                    Image(systemName: "chevron.down")
                                        .rotationEffect(.degrees(showEvidence ? 180 : 0))
                                        .foregroundStyle(Theme.inkTertiary)
                                }
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityValue(showEvidence ? "Expanded" : "Collapsed")
                            if showEvidence {
                                EvidenceView(report: model.evidence(for: story, text: s.body))
                                    .transition(.opacity.combined(with: .move(edge: .top)))
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: Tokens.Space.md) {
                        SectionTitle(text: "Who's reporting it", detail: "Opens the original on the outlet's site")
                        ForEach(model.articles(of: story)) { a in
                            let band = bands.first { $0.publisherID == a.publisherID }
                            Button { Haptics.tap(); link = a.url } label: {
                                HStack(alignment: .top, spacing: Tokens.Space.md) {
                                    // Same colour as this outlet's band in the spectrum above.
                                    Capsule().fill(Theme.spectrum(band?.index ?? 0).opacity(band?.isWire == true ? 0.35 : 1))
                                        .frame(width: 5).frame(minHeight: 44)
                                    VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                                        HStack {
                                            Text(model.publisherName(a.publisherID)).textStyle(Tokens.Typography.label).foregroundStyle(Theme.ink)
                                            if band?.isWire == true {
                                                Text("Wire copy").textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkTertiary)
                                            }
                                            Spacer()
                                            Text(a.publishedAt, format: .dateTime.hour().minute().day().month())
                                                .textStyle(Tokens.Typography.numeric).foregroundStyle(Theme.inkTertiary)
                                        }
                                        Text(a.title).textStyle(Tokens.Typography.body).foregroundStyle(Theme.inkSecondary)
                                            .multilineTextAlignment(.leading)
                                    }
                                    Image(systemName: "arrow.up.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.inkTertiary)
                                }
                                .padding(Tokens.Space.md)
                                .background(Theme.surface, in: .rect(cornerRadius: Tokens.Radius.sm, style: .continuous))
                            }
                            .buttonStyle(PressableStyle())
                            .accessibilityHint("Opens the original article on the publisher's site")
                        }
                    }

                    VStack(alignment: .leading, spacing: Tokens.Space.md) {
                        SectionTitle(text: "Timeline")
                        TimelineView_(entries: TimelineBuilder.build(model.articles(of: story)))
                    }
                }
                .padding(.horizontal, Tokens.Space.xl)
                .padding(.top, photo == nil ? Tokens.Space.xxxl : Tokens.Space.xl)
                .padding(.bottom, Tokens.Space.hero)
                .frame(maxWidth: Tokens.Layout.readingMeasureMax, alignment: .leading)
                .frame(maxWidth: .infinity)
                .background(Theme.canvas)
            }
        }
        .background(Theme.canvas)
        .overlay(alignment: .topTrailing) {
            if showsClose {
                Button { dismiss() } label: { Image(systemName: "xmark") }
                    .buttonStyle(IconButtonStyle())
                    .padding(Tokens.Space.lg)
                    .accessibilityLabel("Close")
                    .accessibilityIdentifier("closeStory")
            }
        }
        .opensLinks($link)
        .sheet(isPresented: $showAsk) {
            NavigationStack {
                AskView(about: story)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { showAsk = false } } }
            }
            .presentationDragIndicator(.visible)
        }
        .task(id: "\(story.id)-\(mode.rawValue)") { summary = await model.summary(for: story, mode: mode) }
        .onDisappear { model.markSeen(story) }
    }
}

/// Summary length as a custom segmented control: the chosen option sits on a sliding pill.
struct ReadingModePicker: View {
    @Binding var mode: SummaryMode
    @Namespace private var ns
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    struct Option: Hashable { let mode: SummaryMode; let title: String }
    let modes: [Option] = [.init(mode: .ultra, title: "Short"), .init(mode: .standard, title: "Normal"), .init(mode: .detailed, title: "Longer"),
                           .init(mode: .bullets, title: "Points"), .init(mode: .simple, title: "Simple")]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(modes, id: \.mode) { option in
                let on = mode == option.mode
                Button {
                    withAnimation(Motion.spring(Tokens.Motion.snappy, reduceMotion: reduceMotion)) { mode = option.mode }
                } label: {
                    Text(option.title).textStyle(Tokens.Typography.label)
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .foregroundStyle(on ? Theme.ink : Theme.inkTertiary)
                        .frame(maxWidth: .infinity, minHeight: 38)
                        .background {
                            if on {
                                Capsule().fill(Theme.surface)
                                    .shadow(color: Theme.ink.opacity(0.08), radius: 4, y: 2)
                                    .matchedGeometryEffect(id: "mode", in: ns)
                            }
                        }
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Theme.hairline.opacity(0.6), in: .capsule)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Summary length")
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
                        Circle().strokeBorder(e.isMilestone ? Theme.claim(e.claim).color : Theme.inkTertiary, lineWidth: 2)
                            .background(Circle().fill(e.isMilestone ? Theme.claim(e.claim).color : Color.clear).padding(4))
                            .frame(width: 14, height: 14)
                        if i < entries.count - 1 { Rectangle().fill(Theme.hairline).frame(width: 2).frame(maxHeight: .infinity) }
                    }
                    VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                        HStack {
                            Text(e.time, format: .dateTime.hour().minute()).textStyle(Tokens.Typography.numeric).foregroundStyle(Theme.ink)
                            Label(ClaimWords.label(e.claim), systemImage: Theme.claim(e.claim).symbol)
                                .textStyle(Tokens.Typography.meta).foregroundStyle(Theme.claim(e.claim).color)
                        }
                        Text(e.headline).textStyle(Tokens.Typography.body).foregroundStyle(Theme.ink)
                        if !e.newFigures.isEmpty {
                            Text("New figures: " + e.newFigures.joined(separator: ", ")).textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkSecondary)
                        }
                        Text(([e.publisherID] + e.alsoReportedBy).map(model.publisherName).joined(separator: ", "))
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
                    .buttonStyle(InkButtonStyle()).frame(maxWidth: 160)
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
                    Text(r.claim).textStyle(Tokens.Typography.summary).foregroundStyle(Theme.ink)
                    HStack(spacing: Tokens.Space.sm) {
                        Label(ClaimWords.label(r.kind), systemImage: Theme.claim(r.kind).symbol).foregroundStyle(Theme.claim(r.kind).color)
                        Text(statusText(r)).foregroundStyle(Theme.inkSecondary)
                    }
                    .textStyle(Tokens.Typography.meta)
                    ForEach(r.supports, id: \.articleID) { s in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(model.publisherName(s.publisherID)), \(s.publishedAt.formatted(date: .abbreviated, time: .shortened))")
                                .textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkTertiary)
                            if let e = s.excerpt { Text("\u{201C}\(e)\u{201D}").textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkSecondary) }
                        }
                        .padding(.leading, Tokens.Space.md)
                        .overlay(alignment: .leading) { Rectangle().fill(Theme.hairline).frame(width: 2) }
                    }
                }
                .padding(Tokens.Space.lg)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.surface, in: .rect(cornerRadius: Tokens.Radius.sm, style: .continuous))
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
