import SwiftUI

/// VoxOS's own colour: the app's accents and the notch's are drawn with it.
public enum BrandColor {
    /// Violet, the same hue as the Agent accent in the recorder. Used instead of
    /// `Color.accentColor` so white text on it keeps its contrast whatever the system accent is.
    public static let violet = Color(red: 0.55, green: 0.36, blue: 0.96)
}
