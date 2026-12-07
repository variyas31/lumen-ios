import SwiftUI
import SafariServices
import UIKit
import LumenCore
import LumenDesign

// MARK: - Haptics that respect Settings > Feel > Haptics

enum Haptics {
    @MainActor static var enabled = true

    // Kept and prepared, so the first tap of a gesture has no Taptic Engine wake-up lag.
    @MainActor private static let light = UIImpactFeedbackGenerator(style: .light)
    @MainActor private static let softGen = UIImpactFeedbackGenerator(style: .soft)
    @MainActor private static let rigid = UIImpactFeedbackGenerator(style: .rigid)
    @MainActor private static let selectionGen = UISelectionFeedbackGenerator()
    @MainActor private static let notify = UINotificationFeedbackGenerator()

    /// Call when a gesture starts: the feedback that follows lands on the frame it should.
    @MainActor static func prepare() {
        guard enabled else { return }
        rigid.prepare(); softGen.prepare(); notify.prepare()
    }

    /// Meaning, not noise:
    /// - tick: a new story settles on screen (very light)
    /// - threshold: a swipe crosses its trigger point, or backs out of it
    /// - tap / soft / firm: buttons, gentle actions, committed swipes
    /// - success: something was kept (save, follow); warning: can't go further
    @MainActor static func tick() { guard enabled else { return }; softGen.impactOccurred(intensity: 0.45) }
    @MainActor static func threshold() { guard enabled else { return }; rigid.impactOccurred(intensity: 0.6) }
    @MainActor static func tap() { guard enabled else { return }; light.impactOccurred() }
    @MainActor static func soft() { guard enabled else { return }; softGen.impactOccurred() }
    @MainActor static func firm() { guard enabled else { return }; rigid.impactOccurred() }
    @MainActor static func success() { guard enabled else { return }; notify.notificationOccurred(.success) }
    @MainActor static func warning() { guard enabled else { return }; notify.notificationOccurred(.warning) }
    @MainActor static func selection() { guard enabled else { return }; selectionGen.selectionChanged() }
}

// MARK: - Opening links: in-app Safari (Reader available) or the Safari app

struct SafariView: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController {
        let config = SFSafariViewController.Configuration()
        config.entersReaderIfAvailable = false
        let vc = SFSafariViewController(url: url, configuration: config)
        vc.dismissButtonStyle = .close
        return vc
    }
    func updateUIViewController(_ vc: SFSafariViewController, context: Context) {}
}

struct IdentifiedURL: Identifiable { let url: URL; var id: String { url.absoluteString } }

/// Opens an article link the way the user chose in Settings, after the safety check.
struct LinkOpener: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @Binding var link: URL?
    @State private var sheet: IdentifiedURL?

    func body(content: Content) -> some View {
        content
            .onChange(of: link) { _, new in
                guard let new, let safe = model.safeURL(new) else { link = nil; return }
                if model.library.settings.openLinksInApp { sheet = IdentifiedURL(url: safe) } else { openURL(safe) }
                link = nil
            }
            .sheet(item: $sheet) { SafariView(url: $0.url).ignoresSafeArea() }
    }
}

extension View {
    func opensLinks(_ link: Binding<URL?>) -> some View { modifier(LinkOpener(link: link)) }
}

// MARK: - Full-screen photo: pinch to zoom, double-tap to zoom, swipe down to close

struct PhotoViewer: View {
    let url: URL
    let credit: String
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    @State private var dragDown: CGFloat = 0

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Color.black.opacity(1 - min(0.6, Double(abs(dragDown)) / 400)).ignoresSafeArea()
            DownsampledImage(url: url)
                .aspectRatio(contentMode: .fit)
                .scaleEffect(scale)
                .offset(x: offset.width, y: offset.height + dragDown)
                .gesture(
                    MagnifyGesture()
                        .onChanged { v in scale = min(5, max(1, lastScale * v.magnification)) }
                        .onEnded { _ in
                            lastScale = scale
                            if scale <= 1.01 { withAnimation(.spring) { offset = .zero; lastOffset = .zero } }
                        }
                        .simultaneously(with: DragGesture()
                            .onChanged { v in
                                if scale > 1 { offset = CGSize(width: lastOffset.width + v.translation.width, height: lastOffset.height + v.translation.height) }
                                else { dragDown = v.translation.height }
                            }
                            .onEnded { v in
                                if scale > 1 { lastOffset = offset }
                                else if abs(v.translation.height) > 120 { Haptics.soft(); dismiss() }
                                else { withAnimation(.spring) { dragDown = 0 } }
                            })
                )
                .onTapGesture(count: 2) {
                    Haptics.tap()
                    withAnimation(.spring) {
                        if scale > 1 { scale = 1; lastScale = 1; offset = .zero; lastOffset = .zero } else { scale = 2.5; lastScale = 2.5 }
                    }
                }
            Text("Photo: \(credit)").font(.footnote).foregroundStyle(.white.opacity(0.8)).padding()
        }
        .overlay(alignment: .topTrailing) {
            Button { dismiss() } label: { Image(systemName: "xmark").font(.title3.weight(.semibold)).padding(12) }
                .buttonStyle(.glass).padding()
                .accessibilityLabel("Close photo")
        }
        .accessibilityAction(named: "Close") { dismiss() }
    }
}

// MARK: - First-run gesture tips (once; can be shown again from Settings > Help)

struct GestureTip: Identifiable, Hashable {
    let id: Int
    let symbol: String
    let title: String
    let detail: String

    static let all: [GestureTip] = [
        .init(id: 0, symbol: "hand.draw", title: "Swipe up for the next story", detail: "Swipe down to go back. Each story is a 60-second read."),
        .init(id: 1, symbol: "hand.tap", title: "Double-tap to save", detail: "Find it later in Saved."),
        .init(id: 2, symbol: "hand.thumbsdown", title: "Swipe right to see less like this", detail: "Changed your mind? Tap Undo."),
        .init(id: 3, symbol: "safari", title: "Swipe left to read the original", detail: "Opens the article on the outlet's own site."),
        .init(id: 4, symbol: "arrow.up.left.and.arrow.down.right", title: "Pinch to change the length", detail: "Spread for more detail, pinch for less."),
        .init(id: 5, symbol: "hand.point.up.left", title: "Press and hold for more", detail: "Follow the story, share it, or see every outlet and the timeline."),
    ]
}

struct GestureTipsView: View {
    var onDone: () -> Void
    @State private var page = 0

    var body: some View {
        VStack(spacing: Tokens.Space.xl) {
            TabView(selection: $page) {
                ForEach(GestureTip.all) { tip in
                    VStack(spacing: Tokens.Space.lg) {
                        Image(systemName: tip.symbol).font(.system(size: 56, weight: .light))
                            .symbolEffect(.bounce, value: page)
                        Text(tip.title).textStyle(Tokens.Typography.headline).multilineTextAlignment(.center)
                        Text(tip.detail).textStyle(Tokens.Typography.body).foregroundStyle(Theme.inkSecondary).multilineTextAlignment(.center)
                    }
                    .padding(Tokens.Space.xl)
                    .tag(tip.id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .frame(height: 300)
            Button(page == GestureTip.all.count - 1 ? "Start reading" : "Next") {
                Haptics.tap()
                if page == GestureTip.all.count - 1 { onDone() } else { withAnimation { page += 1 } }
            }
            .buttonStyle(.glassProminent).controlSize(.large)
            Button("Skip tips", action: onDone).foregroundStyle(Theme.inkSecondary)
        }
        .padding(Tokens.Space.xl)
        .presentationDetents([.medium])
        .presentationBackground(.regularMaterial)
    }
}

// MARK: - App-wide settings applied at the root

struct AppearanceModifier: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        let s = model.library.settings
        content
            .preferredColorScheme(Self.scheme(s.appearance))
            .modifier(TextSizeModifier(size: s.textSize))
            .transaction { t in if s.reduceMotion { t.animation = nil } }
            .onAppear { Haptics.enabled = s.haptics }
            .onChange(of: s.haptics) { _, on in Haptics.enabled = on }
    }
}

extension AppearanceModifier {
    static func scheme(_ a: ReaderSettings.Appearance) -> ColorScheme? {
        switch a {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

private struct TextSizeModifier: ViewModifier {
    let size: ReaderSettings.TextSize
    func body(content: Content) -> some View {
        switch size {
        case .system: content
        case .smaller: content.dynamicTypeSize(.small)
        case .larger: content.dynamicTypeSize(.xLarge)
        case .largest: content.dynamicTypeSize(.xxxLarge)
        }
    }
}
