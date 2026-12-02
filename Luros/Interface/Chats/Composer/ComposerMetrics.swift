import LurosProtocol
import UIKit

/// The composer's measures, in one place: what the bands space themselves by,
/// how round their corners are, and the colours a control takes in each of its
/// states.
///
/// The numbers are a scale, not a copy: they carry the same ratios and the same
/// intent from one platform's design, read as points on this one and drawn with
/// the system's own materials. Nothing here is a magic number chosen per view.
enum ComposerMetrics {
    /// Space between one thing and the next, smallest first.
    enum Spacing {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 24
    }

    /// Corner radii: the ground, the panels above it, and the rows inside them.
    enum Radius {
        static let sm: CGFloat = 8
        static let md: CGFloat = 10
        static let lg: CGFloat = 14
        static let xl: CGFloat = 16
        static let ground: CGFloat = 20
    }

    /// The text band: two lines at rest, more before it scrolls inside itself.
    enum Input {
        /// What the band is worth before a word is typed: the two lines it
        /// keeps, and the room its own inset asks for. A draft is the one thing
        /// here a reader writes in, so it opens with room to write — and no
        /// more than that: the conversation above is what the card is a
        /// footnote to.
        static let minHeight: CGFloat = 68
        static let maxHeight: CGFloat = 260
        /// The room the text keeps around it, inside the band's own inset.
        static let contentPadding: CGFloat = 4
        static let iconSize: CGFloat = 28
        static let iconSpacing: CGFloat = 10
        // The text band and the row beneath it sit in one card: the band's
        // own inset is the text's breathing room, and the row takes its own,
        // so the card's height is the text plus one row, not text plus two
        // insets' worth of air. The card's foot is thinner than its head: the
        // row is a row of marks, and the ground under it is the page's.
        static let inset = UIEdgeInsets(top: 10, left: 16, bottom: 6, right: 16)
    }

    /// The send button, and the stop it becomes: one control, two jobs.
    enum Send {
        static let diameter: CGFloat = 36
        static let iconSize: CGFloat = 18
        static let inset: CGFloat = 4
    }

    /// A panel that opens above the composer: how tall before it scrolls.
    enum Panel {
        static let maxBodyHeight: CGFloat = 200
        static let maxQueueHeight: CGFloat = 160
        static let maxContextBodyHeight: CGFloat = 160
    }

    /// How a panel arrives and leaves: it grows into place, and leaves faster
    /// than it came, so a dismissal never feels held up.
    enum Animation {
        static let enterDuration: TimeInterval = 0.22
        static let exitDuration: TimeInterval = 0.18
    }
}

/// The colours a composer control takes, resolved per trait collection so a
/// change of appearance repaints without the view asking again.
///
/// The status four are the only colours that carry meaning beyond the system's
/// own: an idle send, a run that can be stopped, a message that will wait its
/// turn, and the ring as it fills toward its threshold.
enum ComposerPalette {
    /// Idle, with something to send.
    static let send = UIColor { traits in
        let high = traits.accessibilityContrast == .high
        if traits.userInterfaceStyle == .dark {
            return high
                ? UIColor(red: 0.36, green: 0.88, blue: 0.55, alpha: 1)
                : UIColor(red: 0.29, green: 0.82, blue: 0.49, alpha: 1)
        }
        return high
            ? UIColor(red: 0.07, green: 0.41, blue: 0.20, alpha: 1)
            : UIColor(red: 0.08, green: 0.50, blue: 0.24, alpha: 1)
    }

    /// What the send button shows while a run is going and nothing is typed:
    /// a stop, in the colour of stopping.
    static let stop = UIColor { traits in
        let high = traits.accessibilityContrast == .high
        if traits.userInterfaceStyle == .dark {
            return high
                ? UIColor(red: 1.00, green: 0.52, blue: 0.52, alpha: 1)
                : UIColor(red: 0.97, green: 0.44, blue: 0.44, alpha: 1)
        }
        return high
            ? UIColor(red: 0.72, green: 0.11, blue: 0.11, alpha: 1)
            : UIColor(red: 0.86, green: 0.15, blue: 0.15, alpha: 1)
    }

    /// Sent during a run: shown at once, its turn taken later.
    static let queued = UIColor { traits in
        let high = traits.accessibilityContrast == .high
        if traits.userInterfaceStyle == .dark {
            return high
                ? UIColor(red: 0.99, green: 0.71, blue: 0.14, alpha: 1)
                : UIColor(red: 0.96, green: 0.62, blue: 0.04, alpha: 1)
        }
        return high
            ? UIColor(red: 0.57, green: 0.25, blue: 0.05, alpha: 1)
            : UIColor(red: 0.71, green: 0.33, blue: 0.04, alpha: 1)
    }

    /// Nothing to send, or a send that cannot be taken right now.
    static let inert = UIColor { traits in
        let high = traits.accessibilityContrast == .high
        return traits.userInterfaceStyle == .dark
            ? UIColor(white: 1, alpha: high ? 0.22 : 0.12)
            : UIColor(white: 0, alpha: high ? 0.14 : 0.06)
    }

    /// A label on a filled control: resolves per trait collection against WCAG
    /// relative luminance so light and dark fills alike clear 4.5:1.
    static func label(on fill: UIColor) -> UIColor {
        UIColor { traits in
            fill.resolvedColor(with: traits).luminance() > 0.179
                ? UIColor(white: 0.11, alpha: 1)
                : .white
        }
    }

    /// The context ring's arc: quiet until the room runs short.
    static func contextLevel(_ fraction: Double) -> UIColor {
        if fraction >= 0.9 { return .systemRed }
        if fraction >= 0.75 { return .systemOrange }
        return .secondaryLabel
    }

    /// The reasoning effort as the lightning's own colour: green where the
    /// model is asked to think least, yellow across the middle, red where it
    /// is asked to think hardest, and grey when it is asked not to think at
    /// all. Every level keeps a hue of its own on that sweep, so two
    /// neighbouring settings never read as the same one.
    static func effort(_ effort: AgentReasoningEffort) -> UIColor {
        let place: CGFloat
        switch effort {
        case .off: return .secondaryLabel
        case .minimal: place = 0
        case .low: place = 0.2
        case .medium: place = 0.4
        case .high: place = 0.62
        case .xhigh: place = 0.8
        case .max: place = 1
        }
        // Darken brightness in light mode so yellow/amber tones stay legible.
        return UIColor { traits in
            let brightness: CGFloat = traits.userInterfaceStyle == .dark ? 0.92 : 0.68
            return UIColor(hue: (1 - place) / 3, saturation: 0.85, brightness: brightness, alpha: 1)
        }
    }

    /// The mode pill, by what the run is allowed to do.
    static func mode(for mode: ComposerMode) -> (fill: UIColor, label: UIColor) {
        let base: UIColor = switch mode {
        case .plan: .systemBlue
        case .build: .systemGreen
        case .auto: .systemRed
        }
        let fill = UIColor { traits in
            let alpha: CGFloat = traits.accessibilityContrast == .high ? 0.12 : 0.18
            return base.resolvedColor(with: traits).withAlphaComponent(alpha)
        }
        return (fill, base)
    }
}

extension UIColor {
    /// WCAG relative luminance of the resolved color in sRGB.
    func luminance() -> CGFloat {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return 0 }
        func linear(_ c: CGFloat) -> CGFloat {
            c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }
}
