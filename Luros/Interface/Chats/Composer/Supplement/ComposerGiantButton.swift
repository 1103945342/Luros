// Lakr233's Inhouse Code, from FlowDown.
// I CAN DO WHAT THE FUCK I WANT.

import UIKit

/// FlowDown's square icon tile with its caption underneath.
///
/// The panel sits below the composer's glass card, on the chat's background
/// rather than on it, so the tile carries that same material itself: its 5%
/// wash was all but invisible over a picture, and the icon and caption with
/// it.
final class ComposerGiantButton: UIButton {
    private let iconView = UIImageView()
    private let backgroundView = UIVisualEffectView()
    private let labelView = UILabel()
    private var observer: NSObjectProtocol?
    @objc dynamic var actionBlock: () -> Void = {}

    init(title: String, icon: String) {
        super.init(frame: .zero)
        backgroundView.clipsToBounds = true
        backgroundView.layer.cornerRadius = 16
        backgroundView.layer.cornerCurve = .continuous
        backgroundView.isUserInteractionEnabled = false
        addSubview(backgroundView)
        observer = NotificationCenter.default.addObserver(
            forName: UIAccessibility.reduceTransparencyStatusDidChangeNotification,
            object: nil,
            queue: .main,
        ) { [weak self] _ in
            self?.applySurfaceAppearance()
        }
        applySurfaceAppearance()
        iconView.contentMode = .scaleAspectFit
        iconView.tintColor = .label.withAlphaComponent(0.75)
        iconView.image = UIImage(named: icon)?.withRenderingMode(.alwaysTemplate)
        backgroundView.contentView.addSubview(iconView)
        labelView.text = title
        labelView.textAlignment = .center
        labelView.font = .preferredFont(forTextStyle: .footnote)
        labelView.adjustsFontForContentSizeCategory = true
        labelView.adjustsFontSizeToFitWidth = true
        labelView.minimumScaleFactor = 0.7
        labelView.textColor = .secondaryLabel
        backgroundView.contentView.addSubview(labelView)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = title
        addTarget(self, action: #selector(onTapped), for: .primaryActionTriggered)
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applySurfaceAppearance()
    }

    @objc private dynamic func applySurfaceAppearance() {
        let reduceTransparency = UIAccessibility.isReduceTransparencyEnabled
        let highContrast = traitCollection.accessibilityContrast == .high
        let pixel = 1 / max(1, traitCollection.displayScale)
        if reduceTransparency {
            backgroundView.effect = nil
            backgroundView.backgroundColor = .secondarySystemGroupedBackground
            backgroundView.layer.borderWidth = pixel
            backgroundView.layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
        } else {
            backgroundView.backgroundColor = .clear
            backgroundView.layer.borderWidth = highContrast ? pixel : 0
            backgroundView.layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
            if #available(iOS 26, *) {
                backgroundView.effect = UIGlassEffect()
            } else {
                backgroundView.effect = UIBlurEffect(style: .systemThinMaterial)
            }
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("Use init(title:icon:)")
    }

    @objc dynamic private func onTapped() {
        actionBlock()
    }

    override var isHighlighted: Bool {
        didSet {
            backgroundView.contentView.alpha = isHighlighted ? 0.4 : 1
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        backgroundView.frame = bounds
        // The caption is on the glass with the icon now, so the tile's height
        // is the button's whole height: the icon sits in what the caption
        // leaves over it.
        let labelHeight = max(32, labelView.font.lineHeight + 12)
        let iconArea = max(0, bounds.height - labelHeight)
        iconView.frame = CGRect(
            x: (bounds.width - 28) / 2,
            y: (iconArea - 28) / 2,
            width: 28,
            height: 28,
        )
        labelView.frame = CGRect(
            x: 8,
            y: iconArea,
            width: max(0, bounds.width - 16),
            height: min(labelHeight, bounds.height),
        )
    }
}