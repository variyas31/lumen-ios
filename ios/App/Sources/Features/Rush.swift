import SwiftUI
import LumenCore
import LumenDesign

/// "I'm in a rush": pick 1, 3 or 5 minutes, get the must-know stories of the last 24 h as a card
/// deck. Swipe right = save for later, left = skip, or use the buttons. Each swipe also teaches
/// the on-device interest profile. Ends with a clear "You're caught up".
struct RushView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var budget: Double?
    @State private var deck: [RankedStory] = []
    @State private var index = 0
    @State private var drag: CGSize = .zero
    @State private var mode: SummaryMode = .ultra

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
            Picker("Period", selection: $since) { ForEach(SinceChoice.allCases) { Text($0.rawValue).tag($0) } }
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
                Text("Covers \(c.coverageStart.formatted(date: .abbreviated, time: .shortened)) to now\(c.latestSourceAt.map { " · latest source \($0.formatted(date: .omitted, time: .shortened))" } ?? "")")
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
                    }
                }
            }
            .padding(.horizontal, Tokens.Space.lg)
            HStack(spacing: Tokens.Space.xxxl) {
                Button { decide(save: false) } label: { Image(systemName: "xmark").font(.title) }
                    .accessibilityLabel("Skip")
                Button { decide(save: true) } label: { Image(systemName: "bookmark.fill").font(.title) }
                    .accessibilityLabel("Save for later")
            }
            .buttonStyle(.glass).controlSize(.extraLarge)
        }
    }

    private var swipe: some Gesture {
        DragGesture()
            .onChanged { drag = $0.translation }
            .onEnded { v in
                if abs(v.translation.width) > 110 { decide(save: v.translation.width > 0) }
                else { withAnimation(Motion.spring(Tokens.Motion.snappy, reduceMotion: reduceMotion)) { drag = .zero } }
            }
    }

    private func decide(save: Bool) {
        guard index < deck.count else { return }
        let s = deck[index].story
        if save { model.addToReadLater(s); model.record(.bookmarked, for: s) } else { model.record(.skipped(seconds: 3), for: s) }
        withAnimation(Motion.spring(Tokens.Motion.snappy, reduceMotion: reduceMotion)) {
            drag = CGSize(width: save ? 600 : -600, height: 0)
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(180))
            drag = .zero; index += 1
        }
    }

    private var done: some View {
        VStack(spacing: Tokens.Space.lg) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 64)).foregroundStyle(Theme.claim(.confirmed).color)
                .symbolEffect(.bounce, value: index)
            Text("You're caught up").textStyle(Tokens.Typography.display)
            Text("\(model.library.readLater.count) stories in Read Later").textStyle(Tokens.Typography.body).foregroundStyle(Theme.inkSecondary)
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
