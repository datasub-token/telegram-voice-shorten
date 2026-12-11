import Foundation
import UIKit
import Display
import ComponentFlow
import TelegramPresentationData
import GlassBackgroundComponent

/// Shorten, beside Enhance over a voice draft (`ChatInputDictationLiveCard`): a glass capsule as Enhance is, with scissors
/// and its title in Enhance's type. While the voice is being cut, the title says so and pulses, as Enhance's does while
/// the text is rewritten.
final class ChatInputDictationShortenButton: UIView {
    private static let height: CGFloat = 40.0

    var action: (() -> Void)?

    private let background: GlassBackgroundView
    /// What the glass shows, apart from the glass's own content view, whose alpha the glass resets on every update.
    private let contentContainer: UIView
    private let icon: UIImageView
    private let titleLabel: ImmediateTextView
    private let button: HighlightTrackingButton
    private var theme: PresentationTheme?

    override init(frame: CGRect) {
        self.background = GlassBackgroundView()
        self.contentContainer = UIView()
        self.contentContainer.isUserInteractionEnabled = false
        self.icon = UIImageView()
        self.titleLabel = ImmediateTextView()
        self.button = HighlightTrackingButton()

        super.init(frame: frame)

        self.addSubview(self.background)
        self.background.contentView.addSubview(self.contentContainer)
        self.contentContainer.addSubview(self.icon)
        self.contentContainer.addSubview(self.titleLabel)
        self.background.contentView.addSubview(self.button)

        self.button.addTarget(self, action: #selector(self.pressed), for: .touchUpInside)
        self.button.highligthedChanged = { [weak self] highlighted in
            guard let self else {
                return
            }
            let transition: ContainedViewLayoutTransition = highlighted ? .immediate : .animated(duration: 0.2, curve: .easeInOut)
            transition.updateAlpha(layer: self.contentContainer.layer, alpha: highlighted ? 0.55 : 1.0)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard self.alpha > 0.01, self.isUserInteractionEnabled, self.background.frame.contains(point) else {
            return nil
        }
        // While it works it takes the touch and does nothing with it, rather than letting it through to the chat.
        return self.button.isUserInteractionEnabled ? self.button : self
    }

    @objc private func pressed() {
        self.action?()
    }

    /// Lays it out and returns its size. Like Enhance, it is anchored at its bottom leading corner.
    func update(theme: PresentationTheme, title: String, isProcessing: Bool, transition: ContainedViewLayoutTransition) -> CGSize {
        let height = ChatInputDictationShortenButton.height
        let textColor = theme.chat.inputPanel.primaryTextColor
        if self.theme !== theme {
            self.theme = theme
            self.icon.image = UIImage(systemName: "scissors", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15.0, weight: .semibold))?.withRenderingMode(.alwaysTemplate)
        }
        // In the title's color, as Enhance's glyph is.
        self.icon.tintColor = textColor

        // A new title takes the old one's place through a crossfade, as on Enhance.
        var titleSnapshot: UIView?
        if let previousTitle = self.titleLabel.attributedText?.string, previousTitle != title, transition.isAnimated {
            titleSnapshot = self.titleLabel.snapshotView(afterScreenUpdates: false)
        }
        self.titleLabel.attributedText = NSAttributedString(string: title, font: Font.semibold(15.0), textColor: textColor)
        let titleSize = self.titleLabel.updateLayout(CGSize(width: 220.0, height: height))

        // [✂ Shorten], in Enhance's measures: 12 before the glyph's 24-point box, 6 after it, 13 after the title.
        let iconBoxSize = CGSize(width: 24.0, height: 24.0)
        let leftInset: CGFloat = 12.0
        let size = CGSize(width: leftInset + iconBoxSize.width + 6.0 + titleSize.width + 13.0, height: height)

        let glassFrame = CGRect(origin: CGPoint(), size: size)
        transition.updateFrame(view: self.background, frame: glassFrame)
        transition.updateFrame(view: self.contentContainer, frame: glassFrame)
        self.background.update(size: size, cornerRadius: height * 0.5, isDark: theme.overallDarkAppearance, tintColor: .init(kind: .panel), isInteractive: true, transition: ComponentTransition(transition))
        self.button.frame = glassFrame

        let iconBox = CGRect(x: leftInset, y: floor((height - iconBoxSize.height) * 0.5), width: iconBoxSize.width, height: iconBoxSize.height)
        if let image = self.icon.image {
            transition.updateFrame(view: self.icon, frame: image.size.centered(in: iconBox))
        }
        let titleFrame = CGRect(origin: CGPoint(x: iconBox.maxX + 6.0, y: floor((height - titleSize.height) * 0.5)), size: titleSize)
        if let titleSnapshot {
            titleSnapshot.frame = self.titleLabel.frame
            self.contentContainer.insertSubview(titleSnapshot, aboveSubview: self.titleLabel)
            titleSnapshot.layer.animateAlpha(from: CGFloat(self.titleLabel.layer.presentation()?.opacity ?? 1.0), to: 0.0, duration: 0.16, removeOnCompletion: false, completion: { [weak titleSnapshot] _ in
                titleSnapshot?.removeFromSuperview()
            })
            self.titleLabel.frame = titleFrame
            self.titleLabel.layer.animateAlpha(from: 0.0, to: 1.0, duration: 0.22)
        } else {
            transition.updateFrame(view: self.titleLabel, frame: titleFrame)
        }

        self.button.isUserInteractionEnabled = !isProcessing
        // VoiceOver reads it by its title ("Shorten", "Shortening…" while it can't be pressed).
        self.button.accessibilityLabel = title
        self.button.accessibilityTraits = isProcessing ? [.button, .notEnabled, .updatesFrequently] : .button

        if isProcessing {
            if self.titleLabel.layer.animation(forKey: "processing") == nil {
                let pulse = CABasicAnimation(keyPath: "opacity")
                pulse.fromValue = 1.0 as NSNumber
                pulse.toValue = 0.45 as NSNumber
                pulse.duration = 0.7
                pulse.autoreverses = true
                pulse.repeatCount = .infinity
                self.titleLabel.layer.add(pulse, forKey: "processing")
            }
        } else {
            self.titleLabel.layer.removeAnimation(forKey: "processing")
        }
        return size
    }

    /// It grows out of the trailing edge of Enhance (`anchorX`, in its own coordinates) and comes to rest without
    /// bouncing past its place, as Enhance grows out of the field's corner.
    func animateIn(anchorX: CGFloat) {
        let view = self.background
        let anchor = CGPoint(x: anchorX, y: view.frame.midY)
        view.layer.animateAlpha(from: 0.0, to: 1.0, duration: 0.2)
        view.layer.animateSpring(from: 0.5 as NSNumber, to: 1.0 as NSNumber, keyPath: "transform.scale", duration: 0.5, damping: 120.0)
        let offset = CGPoint(x: (anchor.x - view.center.x) * 0.5, y: (anchor.y - view.center.y) * 0.5)
        view.layer.animateSpring(from: NSValue(cgPoint: offset), to: NSValue(cgPoint: CGPoint()), keyPath: "position", duration: 0.5, damping: 120.0, additive: true)
    }
}
