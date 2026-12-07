import SwiftUI
import LumenCore
import LumenDesign

/// Catch me up: pick how much time you have, get the must-know stories as a card deck.
/// Swipe right = read later, left = skip, up = more like this, down = less like this.
/// Undo brings the last card back. Every swipe has a button too.
struct RushView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var budget: Double?
    @State private var deck: [RankedStory] = []
    @State private var index = 0
    @State private var drag: CGSize = .zero
    @State private var mode: SummaryMode = .ultra
    @State private var history: [Int] = []
    @State private var stamp: String?

    var body: some View {
        NavigationStack {
            Group {
                if budget == nil { picker }
                else if index >= deck.count { done }
                else { cards }
            }
            .background(Theme.canvas)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
    }

    enum SinceChoice: String, CaseIterable, Identifiable { case lastVisit = "Since my last visit", thisMorning = "This morning", yesterday = "Since yesterday", lastWeek = "Last week"; var id: String { rawValue } }
    @State private var since: SinceChoice = .lastVisit
    @State private var coverage: CatchUpBriefing?

    private var picker: some View {
        VStack(spacing: Tokens.Space.xl) {
            Text("Catch me up").textStyle(Tokens.Typography.display).multilineTextAlignment(.center)
            Picker("From", selection: $since) { ForEach(SinceChoice.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.menu)
            Text("How much time do you have?").textStyle(Tokens.Typography.headlineSm)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 120))], spacing: Tokens.Space.md) {
                ForEach([60.0, 120, 300, 600, 900], id: \.self) { secs in
                    Button {
                        let s: CatchUpRequest.Since = switch since {
                        case .lastVisit: .lastSession(model.library.lastSessionAt ?? Date().addingTimeInterval(-86_400))
                        case .thisMorning: .thisMorning
                        case .yesterday: .yesterday
                        case .lastWeek: .lastWeek
                        }
                        let brief = model.catchUp(CatchUpRequest(since: s, budgetSeconds: secs))
                        deck = brief.items.map(\.ranked); mode = brief.mode; coverage = brief; budget = secs
                    } label: {
                        Text("\(Int(secs / 60)) min").textStyle(Tokens.Typography.headlineSm).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent).controlSize(.extraLarge)
                }
            }
        }
        .padding(Tokens.Space.xxl)
    }

    private var cards: some View {
        VStack(spacing: Tokens.Space.xl) {
            if let c = coverage {
                Text("From \(c.coverageStart.formatted(date: .abbreviated, time: .shortened)) to now\(c.latestSourceAt.map { " · newest \($0.formatted(date: .omitted, time: .shortened))" } ?? "")")
                    .textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkTertiary)
            }
            ProgressView(value: Double(index), total: Double(max(1, deck.count)))
                .tint(Theme.ink).padding(.horizontal, Tokens.Space.xl)
                .accessibilityLabel("Story \(index + 1) of \(deck.count)")
            ZStack {
                ForEach(Array(deck.enumerated().reversed()), id: \.element.story.id) { i, item in
                    if i >= index && i < index + 3 {
                        RushCard(item: item, mode: mode)
                            .offset(i == index ? drag : .zero)
                            .rotationEffect(.degrees(i == index && !reduceMotion ? Double(drag.width / 25) : 0))
                            .scaleEffect(1 - CGFloat(i - index) * 0.04)
                            .offset(y: CGFloat(i - index) * 10)
                            .gesture(i == index ? swipe : nil)
                            .overlay(alignment: .top) {
                                if i == index, let stamp { Text(stamp).textStyle(Tokens.Typography.label).padding(Tokens.Space.sm)
                                    .background(.thinMaterial, in: .capsule).padding(Tokens.Space.lg) }
                            }
                    }
                }
            }
            .padding(.horizontal, Tokens.Space.lg)
            HStack(spacing: Tokens.Space.xl) {
                Button { undo() } label: { Image(systemName: "arrow.uturn.backward").font(.title2) }
                    .accessibilityLabel("Undo").disabled(history.isEmpty)
                Button { decide(.skip) } label: { Image(systemName: "xmark").font(.title) }
                    .accessibilityLabel("Skip")
                Button { decide(.less) } label: { Image(systemName: "hand.thumbsdown").font(.title2) }
                    .accessibilityLabel("Less like this")
                Button { decide(.more) } label: { Image(systemName: "hand.thumbsup").font(.title2) }
                    .accessibilityLabel("More like this")
                Button { decide(.save) } label: { Image(systemName: "bookmark.fill").font(.title) }
                    .accessibilityLabel("Read later")
            }
            .buttonStyle(.glass).controlSize(.large)
            Text("Swipe right to read later, left to skip, up for more like this, down for less.")
                .textStyle(Tokens.Typography.meta).foregroundStyle(Theme.inkTertiary).multilineTextAlignment(.center)
        }
    }

    enum Choice { case save, skip, more, less }

    private var swipe: some Gesture {
        DragGesture()
            .onChanged { v in
                drag = v.translation
                let w = v.translation.width, h = v.translation.height
                let newStamp: String? = abs(w) > 70 && abs(w) > abs(h) ? (w > 0 ? "Read later" : "Skip")
                    : abs(h) > 70 ? (h < 0 ? "More like this" : "Less like this") : nil
                if newStamp != stamp { stamp = newStamp; if newStamp != nil { Haptics.soft() } }
            }
            .onEnded { v in
                let w = v.translation.width, h = v.translation.height
                if abs(w) > 110 && abs(w) > abs(h) { decide(w > 0 ? .save : .skip) }
                else if abs(h) > 110 { decide(h < 0 ? .more : .less) }
                else { stamp = nil; withAnimation(Motion.spring(Tokens.Motion.snappy, reduceMotion: reduceMotion)) { drag = .zero } }
            }
    }

    private func decide(_ choice: Choice) {
        guard index < deck.count else { return }
        let s = deck[index].story
        switch choice {
        case .save: model.addToReadLater(s); model.record(.bookmarked, for: s); Haptics.success()
        case .skip: model.record(.skipped(seconds: 3), for: s); Haptics.tap()
        case .more: model.record(.liked, for: s); Haptics.success()
        case .less: model.record(.disliked, for: s); Haptics.firm()
        }
        let exit: CGSize = switch choice {
        case .save: CGSize(width: 600, height: 0)
        case .skip: CGSize(width: -600, height: 0)
        case .more: CGSize(width: 0, height: -900)
        case .less: CGSize(width: 0, height: 900)
        }
        history.append(index)
        withAnimation(Motion.spring(Tokens.Motion.snappy, reduceMotion: reduceMotion)) { drag = exit }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(180))
            drag = .zero; stamp = nil; index += 1
        }
    }

    private func undo() {
        guard let last = history.popLast() else { return }
        Haptics.tap()
        if model.library.readLater.last == deck[last].story.id { model.removeFromReadLater(deck[last].story.id) }
        withAnimation(Motion.spring(Tokens.Motion.snappy, reduceMotion: reduceMotion)) { index = last }
    }

    private var done: some View {
        VStack(spacing: Tokens.Space.lg) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 64)).foregroundStyle(Theme.claim(.confirmed).color)
                .symbolEffect(.bounce, value: index)
            Text("You're caught up").textStyle(Tokens.Typography.display)
            Text("\(model.library.readLater.count) stories waiting in Saved > Read later").textStyle(Tokens.Typography.body).foregroundStyle(Theme.inkSecondary)
            if !history.isEmpty { Button("Undo last card") { undo() } }
            Button("Done") { dismiss() }.buttonStyle(.glassProminent).controlSize(.large)
        }
        .sensoryFeedback(.success, trigger: index)
    }
}

struct RushCard: View {
    @Environment(AppModel.self) private var model
    let item: RankedStory
    let mode: SummaryMode
    @State private var summary: StorySummary?
    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.md) {
            if let url = model.articles(of: item.story).first?.imageURL {
                DownsampledImage(url: url).frame(height: 200).clipped().clipShape(.rect(cornerRadius: Tokens.Radius.md))
            }
            Text(summary?.headline ?? item.story.representativeTitle).textStyle(Tokens.Typography.headline)
            Text(summary?.body ?? "").textStyle(Tokens.Typography.summary).foregroundStyle(Theme.inkSecondary)
            Spacer(minLength: 0)
            if let s = summary { AIDisclosure(summary: s) }
        }
        .padding(Tokens.Space.xl)
        .frame(maxWidth: 560, maxHeight: 560, alignment: .topLeading)
        .background(Theme.surface, in: .rect(cornerRadius: Tokens.Radius.lg))
        .shadow(color: .black.opacity(Tokens.Elevation.card.opacity), radius: Tokens.Elevation.card.blur / 2, y: Tokens.Elevation.card.y)
        .task(id: item.story.id) { summary = await model.summary(for: item.story, mode: mode) }
    }
}
