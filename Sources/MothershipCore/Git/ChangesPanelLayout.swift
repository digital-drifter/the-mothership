import Foundation

/// How wide the changes panel is over the detail area.
public enum ChangesPanelLayout {
    public static let minWidth = 320.0
    /// What stays visible of the detail area to the panel's left.
    public static let margin = 80.0
    public static let defaultFraction = 0.45

    /// `stored` is the width the user dragged to, if any; `available` is the detail area's width.
    public static func width(stored: Double?, available: Double) -> Double {
        let widest = max(available - margin, minWidth)
        return min(max(stored ?? available * defaultFraction, minWidth), widest)
    }
}
