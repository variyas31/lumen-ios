import SwiftUI
import LumenCore
import LumenDesign

/// Catch me up: pick a period and how much time you have, get the must-know stories as a card deck.
/// Swipe right = read later, left = skip, up = more like this, down = less like this.
/// Undo brings the last card back. Every swipe has a button too. Ends with "You're caught up".
struct RushView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var budget: Double?
    @State private var startedAt = Date()
    @State private var deck: [RankedStory] = []
    @State private var index = 0
    @State private var drag: CGSize = .zero
    @State private var mode: SummaryMode = .ultra
    @State private var history: [Int] = []
    @State private var savedCount = 0

    private let threshold: CGFloat = 110

    enum SinceChoice: String, CaseIterable, Identifiable {
        case lastVisit = "Since my last visit", thisMorning = "This morning", yesterday = "Since yesterday", lastWeek = "Last week"
        var id: String { rawValue }
    }
    @State private var since: SinceChoice = .lastVisit
    @State private var coverage: CatchUpBriefing?

    enum Choice { case save, skip, more, less }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Theme.canvas.ignoresSafeArea()
            Group {
                if budget == nil { picker.transition(.opacity) }
                else if index >= deck.count { done.transition(.scale(scale: 0.94).combined(with: .opacity)) }
                else { cards.transition(.move(edge: .trailing).combined(with: .opacity)) }
            }
            .animation(Motion.spring(Tokens.Motion.page, reduceMotion: reduceMotion), value: budget)
            .animation(Motion.spring(Tokens.Motion.page, reduceMotion: reduceMotion), value: index >= deck.count)

            Button { dismiss() } label: { Image(systemName: "xmark") }
                .buttonStyle(IconButtonStyle())
                .padding(Tokens.Space.lg)
                .accessibilityLabel("Close")
        }
    }

    // MARK: Picker

    private func request(_ secs: Double) -> CatchUpRequest {
        let s: CatchUpRequest.Since = switch since {
        case .lastVisit: .lastSession(model.library.lastSessionAt ?? Date().addingTimeInterval(-86_400))
        case .thisMorning: .thisMorning
        case .yesterday: .yesterday
        case .lastWeek: .lastWeek
        }
        return CatchUpRequest(since: s, budgetSeconds: secs)
    }

    private var picker: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.Space.xl) {
                VStack(alignment: .leading, spacing: Tokens.Space.sm) {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 26, weight: .bold))
                        .foregroundStyle(Theme.surface)
                        .frame(width: 56, height: 56)
                        .background(Theme.ink, in: .circle)
                        .padding(.bottom, Tokens.Space.sm)
                    Text("Catch me up").textStyle(Tokens.Typography.display).foregroundStyle(Theme.ink)
                    Text("The stories that matter from the time you pick, cut to fit the minutes you have.")
                        .textStyle(Tokens.Typography.body).foregroundStyle(Theme.inkSecondary)
                }

                VStack(alignment: .leading, spacing: Tokens.Space.sm) {
                    Text("From").textStyle(Tokens.Typography.label).foregroundStyle(Theme.inkTertiary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: Tokens.Space.sm) {
                            ForEach(SinceChoice.allCases) { c in
                                let on = since == c
                                Button { withAnimation(.snappy) { since = c } } label: {
                                    Text(c.rawValue).textStyle(Tokens.Typography.label)
                                        .foregroundStyle(on ? Theme.surface : Theme.ink)
                                        .padding(.horizontal, Tokens.Space.lg).frame(minHeight: Tokens.Layout.minTapTarget)
                                        .background(on ? Theme.ink : Theme.surface, in: .capsule)
                                        .overlay(Capsule().strokeBorder(on ? Color.clear : Theme.hairline))
                                }
                                .buttonStyle(PressableStyle())
                                .accessibilityAddTraits(on ? .isSelected : [])
                            }
                        }
                    }
                    .onChange(of: since) { Haptics.selection() }
                }

                VStack(alignment: .leading, spacing: Tokens.Space.sm) {
                    Text("I have").textStyle(Tokens.Typography.label).foregroundStyle(Theme.inkTertiary)
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: Tokens.Space.md), GridItem(.flexible())], spacing: Tokens.Space.md) {
                        ForEach([60.0, 120, 300, 600], id: \.self) { secs in
                            // Each option says how many stories it holds before you commit.
                            let n = model.catchUp(request(secs)).items.count
                            Button { start(secs) } label: {
                                VStack(alignment: .leading, spacing: Tokens.Space.xs) {
                                    Text("\(Int(secs / 60)) min").textStyle(Tokens.Typography.headline).foregroundStyle(Theme.ink)
                                    Text(n == 0 ? "Nothing new yet" : "\(n) \(n == 1 ? "story" : "stories")")
                                        .textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkSecondary)
                                        .contentTransition(.numericText())
                                }
                                .frame(maxWidth: .infinity, minHeight: 96, alignment: .bottomLeading)
                                .padding(Tokens.Space.lg)
                                .lumenCard(radius: Tokens.Radius.md)
                            }
                            .buttonStyle(PressableStyle(scale: 0.95))
                            .disabled(n == 0)
                            .opacity(n == 0 ? 0.5 : 1)
                            .accessibilityLabel("\(Int(secs / 60)) minutes, \(n) stories")
                        }
                    }
                }
            }
            .padding(Tokens.Space.xl)
            .padding(.top, Tokens.Space.xxxl)
            .frame(maxWidth: Tokens.Layout.readingMeasureMax)
            .frame(maxWidth: .infinity)
        }
    }

    private func start(_ secs: Double) {
        Haptics.tap()
        let brief = model.catchUp(request(secs))
        deck = brief.items.map(\.ranked); mode = brief.mode; coverage = brief
        index = 0; savedCount = 0; history = []; startedAt = Date()
        budget = secs
    }

    // MARK: Deck

    private var cards: some View {
        VStack(spacing: Tokens.Space.lg) {
            VStack(alignment: .leading, spacing: Tokens.Space.sm) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(index + 1) of \(deck.count)").textStyle(Tokens.Typography.label).foregroundStyle(Theme.ink)
                        .contentTransition(.numericText())
                    Spacer()
                    if let budget {
                        TimelineView(.periodic(from: startedAt, by: 1)) { ctx in
                            let left = max(0, budget - ctx.date.timeIntervalSince(startedAt))
                            Text(left > 0 ? "\(Duration.seconds(left).formatted(.time(pattern: .minuteSecond))) left" : "Time's up. Finish when you like")
                                .textStyle(Tokens.Typography.numeric)
                                .foregroundStyle(left > 0 ? Theme.inkSecondary : Theme.claim(.developing).color)
                        }
                    }
                }
                .padding(.trailing, 56)   // room for the close button
                StepIndicator(count: deck.count, current: index, activeColor: Theme.accent)
                if let c = coverage {
                    Text("From \(c.coverageStart.formatted(date: .abbreviated, time: .shortened)) to now")
                        .textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkTertiary)
                }
            }
            .padding(.horizontal, Tokens.Space.xl)
            .padding(.top, Tokens.Space.lg)

            ZStack {
                ForEach(Array(deck.enumerated().reversed()), id: \.element.story.id) { i, item in
                    if i >= index && i < index + 3 {
                        let depth = CGFloat(i - index)
                        RushCard(item: item, mode: mode, lean: i == index ? lean : .zero)
                            .offset(i == index ? drag : .zero)
                            .rotationEffect(.degrees(i == index && !reduceMotion ? Double(drag.width / 22) : 0), anchor: .bottom)
                            .scaleEffect(1 - depth * 0.05)
                            .offset(y: depth * 14)
                            .opacity(depth >= 2 ? 0.6 : 1)
                            .gesture(i == index ? swipe : nil)
                            .allowsHitTesting(i == index)
                            .accessibilityHidden(i != index)
                            .accessibilityAction(named: "Read later") { decide(.save) }
                            .accessibilityAction(named: "Skip") { decide(.skip) }
                            .accessibilityAction(named: "More like this") { decide(.more) }
                            .accessibilityAction(named: "Less like this") { decide(.less) }
                    }
                }
            }
            .padding(.horizontal, Tokens.Space.lg)
            .frame(maxHeight: .infinity)

            HStack(spacing: Tokens.Space.md) {
                Button { undo() } label: { Image(systemName: "arrow.uturn.backward") }
                    .buttonStyle(IconButtonStyle()).accessibilityLabel("Undo").disabled(history.isEmpty)
                    .opacity(history.isEmpty ? 0.4 : 1)
                Button { decide(.less) } label: { Image(systemName: "hand.thumbsdown") }
                    .buttonStyle(IconButtonStyle()).accessibilityLabel("Less like this")
                Button { decide(.skip) } label: { Label("Skip", systemImage: "xmark") }
                    .buttonStyle(.glass).controlSize(.large)
                Button { decide(.save) } label: { Label("Read later", systemImage: "bookmark.fill").lineLimit(1) }
                    .buttonStyle(InkButtonStyle())
                Button { decide(.more) } label: { Image(systemName: "hand.thumbsup") }
                    .buttonStyle(IconButtonStyle()).accessibilityLabel("More like this")
            }
            Text("Swipe right to read later, left to skip, up for more like this, down for less.")
                .textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkTertiary).multilineTextAlignment(.center)
                .padding(.horizontal, Tokens.Space.xl)
                .padding(.bottom, Tokens.Space.md)
        }
    }

    /// Where the drag is heading, -1...1 on each axis, for the card's stamp and edge glow.
    private var lean: CGSize {
        CGSize(width: max(-1, min(1, drag.width / threshold)), height: max(-1, min(1, drag.height / threshold)))
    }

    private var swipe: some Gesture {
        DragGesture()
            .onChanged { v in
                let before = abs(drag.width) > threshold || abs(drag.height) > threshold
                drag = v.translation
                let after = abs(drag.width) > threshold || abs(drag.height) > threshold
                if before != after { Haptics.soft() }   // tick as the swipe crosses the commit point
            }
            .onEnded { v in
                let w = v.translation.width, h = v.translation.height
                let pw = v.predictedEndTranslation.width, ph = v.predictedEndTranslation.height
                if (abs(w) > threshold || abs(pw) > threshold * 2.2) && abs(w) > abs(h) { decide((abs(w) > threshold ? w : pw) > 0 ? .save : .skip) }
                else if abs(h) > threshold || abs(ph) > threshold * 2.2 { decide((abs(h) > threshold ? h : ph) < 0 ? .more : .less) }
                else { withAnimation(Motion.spring(Tokens.Motion.bouncy, reduceMotion: reduceMotion)) { drag = .zero } }
            }
    }

    private func decide(_ choice: Choice) {
        guard index < deck.count else { return }
        let s = deck[index].story
        switch choice {
        case .save: model.addToReadLater(s); model.record(.bookmarked, for: s); savedCount += 1; Haptics.success()
        case .skip: model.record(.skipped(seconds: 3), for: s); Haptics.tap()
        case .more: model.record(.liked, for: s); Haptics.success()
        case .less: model.record(.disliked, for: s); Haptics.firm()
        }
        let exit: CGSize = switch choice {
        case .save: CGSize(width: 700, height: drag.height + 40)
        case .skip: CGSize(width: -700, height: drag.height + 40)
        case .more: CGSize(width: drag.width, height: -1000)
        case .less: CGSize(width: drag.width, height: 1000)
        }
        history.append(index)
        withAnimation(Motion.spring(Tokens.Motion.snappy, reduceMotion: reduceMotion)) { drag = exit }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(200))
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { drag = .zero }
            withAnimation(Motion.spring(Tokens.Motion.smooth, reduceMotion: reduceMotion)) { index += 1 }
        }
    }

    private func undo() {
        guard let last = history.popLast() else { return }
        Haptics.tap()
        if model.library.readLater.last == deck[last].story.id {
            model.removeFromReadLater(deck[last].story.id)
            savedCount = max(0, savedCount - 1)
        }
        withAnimation(Motion.spring(Tokens.Motion.snappy, reduceMotion: reduceMotion)) { index = last }
    }

    // MARK: Done

    @State private var ringDrawn = false

    private var done: some View {
        VStack(spacing: Tokens.Space.lg) {
            ZStack {
                Circle().stroke(Theme.hairline, lineWidth: 8)
                Circle().trim(from: 0, to: ringDrawn ? 1 : 0)
                    .stroke(Theme.lamp, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: "checkmark")
                    .font(.system(size: 44, weight: .bold))
                    .foregroundStyle(Theme.ink)
                    .scaleEffect(ringDrawn ? 1 : 0.4)
                    .opacity(ringDrawn ? 1 : 0)
            }
            .frame(width: 120, height: 120)
            .padding(.bottom, Tokens.Space.md)
            .accessibilityHidden(true)

            Text("You're caught up").textStyle(Tokens.Typography.display).foregroundStyle(Theme.ink)
            Text(summaryLine).textStyle(Tokens.Typography.body).foregroundStyle(Theme.inkSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
            Button("Done") { dismiss() }
                .buttonStyle(InkButtonStyle())
                .frame(maxWidth: 260)
                .padding(.top, Tokens.Space.md)
            if !history.isEmpty {
                Button("Undo last card") { undo() }
                    .textStyle(Tokens.Typography.label).foregroundStyle(Theme.inkSecondary)
                    .frame(minHeight: Tokens.Layout.minTapTarget)
            }
        }
        .padding(Tokens.Space.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            ringDrawn = false
            withAnimation(reduceMotion ? nil : Animation.spring(response: 0.9, dampingFraction: 0.8).delay(0.15)) { ringDrawn = true }
            Haptics.success()
        }
    }

    private var summaryLine: String {
        let minutes = max(1, Int(Date().timeIntervalSince(startedAt) / 60))
        let stories = "\(deck.count) \(deck.count == 1 ? "story" : "stories")"
        let saved = savedCount == 0 ? "Nothing added to Read later." : "\(savedCount) waiting in Saved > Read later."
        return "\(stories) in about \(minutes) min. \(saved)"
    }
}

struct RushCard: View {
    @Environment(AppModel.self) private var model
    let item: RankedStory
    let mode: SummaryMode
    /// -1...1 on each axis while dragging: right = read later, left = skip, up = more, down = less.
    var lean: CGSize = .zero
    @State private var summary: StorySummary?

    struct Stamp { let title: String; let symbol: String; let fill: Color; let text: Color; let strength: Double }

    private var stamp: Stamp? {
        let w = Double(lean.width), h = Double(lean.height)
        guard max(abs(w), abs(h)) > 0.15 else { return nil }
        if abs(w) >= abs(h) {
            if w > 0 { return Stamp(title: "Read later", symbol: "bookmark.fill", fill: Theme.lamp, text: Theme.onLamp, strength: w) }
            return Stamp(title: "Skip", symbol: "xmark", fill: Theme.ink, text: Theme.surface, strength: -w)
        }
        if h < 0 { return Stamp(title: "More like this", symbol: "hand.thumbsup.fill", fill: Theme.accent, text: Theme.onAccent, strength: -h) }
        return Stamp(title: "Less like this", symbol: "hand.thumbsdown.fill", fill: Theme.inkSecondary, text: Theme.surface, strength: h)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.md) {
            if model.showPhotos, let url = model.articles(of: item.story).first(where: { $0.imageURL != nil })?.imageURL {
                DownsampledImage(url: url).frame(height: 190).frame(maxWidth: .infinity).clipped()
                    .clipShape(.rect(cornerRadius: Tokens.Radius.md, style: .continuous))
                    .accessibilityHidden(true)
            }
            StoryTagRow(topic: item.story.topics.first, updated: item.story.lastUpdatedAt)
            Text(summary?.headline ?? item.story.representativeTitle)
                .textStyle(Tokens.Typography.headline).foregroundStyle(Theme.ink)
                .lineLimit(4).minimumScaleFactor(0.85)
            CoverageSpectrum(bands: model.coverage(of: item.story), height: 6)
            if let body = summary?.body {
                Text(body).textStyle(Tokens.Typography.summary).foregroundStyle(Theme.inkSecondary)
                    .transition(.opacity)
            } else {
                SkeletonLines(count: 3)
            }
            Spacer(minLength: 0)
            if let s = summary { AIDisclosure(summary: s) }
        }
        .padding(Tokens.Space.xl)
        .frame(maxWidth: 560, maxHeight: 600, alignment: .topLeading)
        .lumenCard(elevation: Tokens.Elevation.floating)
        .overlay {
            if let st = stamp {
                RoundedRectangle(cornerRadius: Tokens.Radius.lg, style: .continuous)
                    .strokeBorder(st.fill, lineWidth: 3)
                    .opacity(min(1, st.strength))
            }
        }
        .overlay(alignment: .top) {
            if let st = stamp {
                Label(st.title, systemImage: st.symbol)
                    .textStyle(Tokens.Typography.headlineSm)
                    .foregroundStyle(st.text)
                    .padding(.horizontal, Tokens.Space.lg).padding(.vertical, Tokens.Space.sm)
                    .background(st.fill, in: .capsule)
                    .rotationEffect(.degrees(lean.width >= 0 ? -6 : 6))
                    .opacity(min(1, st.strength * 1.4))
                    .padding(Tokens.Space.lg)
                    .accessibilityHidden(true)
            }
        }
        .task(id: item.story.id) {
            let s = await model.summary(for: item.story, mode: mode)
            withAnimation(.easeOut(duration: 0.25)) { summary = s }
        }
    }
}
