import Foundation

/// Physical posture of the phone, derived from the iOS 27.1 hinge API
/// (`onHingeChange` -> `hinge.status`, `hinge.angle`) plus interface orientation.
///
/// iOS exposes hinge status and angle, and the crease via `reservedRegions(kind: .division)`,
/// but no "tabletop"/"book" posture. That classification is ours, kept here so it is unit-tested
/// and can be replaced if Apple adds a posture API.
public enum DevicePosture: String, Sendable, Equatable {
    case slab            // non-folding iPhone, or Duo closed on the outer display
    case flat            // Duo fully open (~180°)
    case tabletop        // partly open, fold horizontal: top half viewing, bottom half controls
    case book            // partly open, fold vertical: two pages side by side
    case tent            // nearly closed or over-opened in an unusual pose; keep it simple
}

public struct HingeReading: Sendable, Equatable {
    public enum Status: Sendable, Equatable { case closed, partiallyOpen, fullyOpen }
    public var status: Status
    public var angleDegrees: Double          // 180 = flat
    public init(status: Status, angleDegrees: Double) { self.status = status; self.angleDegrees = angleDegrees }
}

/// Which way the crease runs on screen, from the division region's frame (wider than tall = horizontal).
public enum FoldAxis: Sendable, Equatable { case horizontal, vertical }

public struct PostureClassifier: Sendable {
    /// Hysteresis band so a phone resting near a threshold doesn't flicker between layouts.
    public var enterHalfOpenBelow: Double = 150
    public var exitHalfOpenAbove: Double = 162
    public var tentBelow: Double = 60

    public private(set) var current: DevicePosture = .slab

    public init() {}

    /// - Parameters:
    ///   - hinge: nil on devices without a hinge (all non-Duo iPhones).
    ///   - foldAxis: from the active `.division` reserved region; nil when no region is active.
    public mutating func update(hinge: HingeReading?, foldAxis: FoldAxis?) -> DevicePosture {
        guard let h = hinge else { current = .slab; return current }
        let next: DevicePosture
        switch h.status {
        case .closed:
            next = .slab
        case .fullyOpen:
            next = .flat
        case .partiallyOpen:
            let wasHalfOpen = current == .tabletop || current == .book
            let threshold = wasHalfOpen ? exitHalfOpenAbove : enterHalfOpenBelow
            if h.angleDegrees < tentBelow {
                next = .tent
            } else if h.angleDegrees < threshold {
                switch foldAxis {
                case .horizontal: next = .tabletop
                case .vertical: next = .book
                case nil: next = current == .tabletop || current == .book ? current : .flat
                }
            } else {
                next = .flat
            }
        }
        current = next
        return next
    }
}

/// Layout decision for a given window size and posture. Pure function, so every combination is
/// testable without a device. Widths are in points from the scene, never from the screen.
public struct LayoutPlan: Sendable, Equatable {
    public enum Arrangement: Sendable, Equatable {
        case singleColumn             // phone-width: full-screen story pager
        case twoPane                  // wide: feed list + reader side by side
        case splitAcrossFold          // book posture: one pane per side of the crease
        case stackedAcrossFold        // tabletop: reader above the crease, controls/audio below
    }
    public enum Chrome: Sendable, Equatable { case tabBar, sidebar, verticalToolbar }

    public var arrangement: Arrangement
    public var chrome: Chrome
    public var readingColumnMaxWidth: Double
    public var avoidsCrease: Bool

    public static func make(width: Double, height: Double, posture: DevicePosture,
                            usesVerticalToolbar: Bool) -> LayoutPlan {
        let chrome: Chrome = usesVerticalToolbar ? .verticalToolbar : (width >= 900 ? .sidebar : .tabBar)
        switch posture {
        case .tabletop:
            return LayoutPlan(arrangement: .stackedAcrossFold, chrome: chrome, readingColumnMaxWidth: 680, avoidsCrease: true)
        case .book:
            return LayoutPlan(arrangement: .splitAcrossFold, chrome: chrome, readingColumnMaxWidth: 520, avoidsCrease: true)
        case .slab, .flat, .tent:
            // 600 pt: below this a second pane would squeeze the reading column under ~300 pt.
            let twoPane = width >= 600 && width > height * 0.95 || width >= 820
            return LayoutPlan(arrangement: twoPane ? .twoPane : .singleColumn, chrome: chrome,
                              readingColumnMaxWidth: twoPane ? 620 : 600, avoidsCrease: false)
        }
    }
}
