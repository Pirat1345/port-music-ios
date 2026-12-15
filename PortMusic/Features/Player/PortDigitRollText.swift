import SwiftUI
import UIKit

/// UIKit digit-by-digit rolling time label modeled after `SGRDigitRoll` from `chroma-1.2.0.ipa`
/// (`spotifyglass.dylib`): outgoing digits translate away and fade out over 0.25s (Ease-In),
/// while incoming digits spring into place over 0.45s (damping 0.8).
public final class PortDigitRollView: UIView {
    private var currentText: String = ""
    private var characters: [String] = []
    private var slots: [UILabel] = []
    private var font: UIFont = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    private var color: UIColor = UIColor.white.withAlphaComponent(0.60)
    private var changedAt: CFTimeInterval = 0

    var alignment: NSTextAlignment = .left {
        didSet {
            if oldValue != alignment {
                setNeedsLayout()
            }
        }
    }

    public override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityTraits = .staticText
    }

    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override var intrinsicContentSize: CGSize {
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        var totalWidth: CGFloat = 0
        for ch in characters {
            totalWidth += (ch as NSString).size(withAttributes: attrs).width
        }
        let lineHeight = font.lineHeight > 0 ? font.lineHeight : 14
        return CGSize(width: ceil(totalWidth), height: ceil(lineHeight))
    }

    private func makeSlot(for character: String) -> UILabel {
        let label = UILabel()
        label.text = character
        label.font = font
        label.textColor = color
        label.textAlignment = .center
        label.isAccessibilityElement = false
        addSubview(label)
        return label
    }

    private func frames(for chars: [String]) -> [CGRect] {
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        var widths: [CGFloat] = []
        widths.reserveCapacity(chars.count)
        var totalWidth: CGFloat = 0
        for ch in chars {
            let w = (ch as NSString).size(withAttributes: attrs).width
            widths.append(w)
            totalWidth += w
        }

        let lineHeight = font.lineHeight > 0 ? font.lineHeight : bounds.height
        let hostWidth = bounds.width > 0 ? bounds.width : ceil(totalWidth)
        let hostHeight = bounds.height > 0 ? bounds.height : ceil(lineHeight)

        let startX: CGFloat
        switch alignment {
        case .right:
            startX = hostWidth - totalWidth
        case .center:
            startX = (hostWidth - totalWidth) * 0.5
        default:
            startX = 0
        }

        let y = (hostHeight - lineHeight) * 0.5
        var x = startX
        var result: [CGRect] = []
        result.reserveCapacity(chars.count)
        for w in widths {
            result.append(CGRect(x: x, y: y, width: w, height: lineHeight))
            x += w
        }
        return result
    }

    private func place(_ slot: UILabel, in rect: CGRect) {
        slot.bounds = CGRect(origin: .zero, size: rect.size)
        slot.center = CGPoint(x: rect.midX, y: rect.midY)
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        let targetFrames = frames(for: characters)
        let count = min(slots.count, targetFrames.count)
        for i in 0..<count {
            // Setting bounds + center preserves any active translation transform during animations.
            place(slots[i], in: targetFrames[i])
        }
    }

    private func parseDigitsNumber(_ text: String) -> Int {
        var value = 0
        for scalar in text.unicodeScalars {
            if scalar.value >= 48 && scalar.value <= 57 {
                let digit = Int(scalar.value - 48)
                if value <= (Int.max - digit) / 10 {
                    value = value * 10 + digit
                }
            }
        }
        return value
    }

    private func splitCharacters(_ text: String) -> [String] {
        var result: [String] = []
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .byComposedCharacterSequences) { substring, _, _, _ in
            if let substring {
                result.append(substring)
            }
        }
        return result
    }

    func show(text: String, font: UIFont, color: UIColor, animated: Bool) {
        let styleChanged = (font != self.font) || !color.isEqual(self.color)
        if styleChanged {
            self.font = font
            self.color = color
            for slot in slots {
                slot.font = font
                slot.textColor = color
            }
            invalidateIntrinsicContentSize()
        }

        if text == currentText {
            if styleChanged {
                setNeedsLayout()
            }
            return
        }

        let now = CACurrentMediaTime()
        let shouldAnimate = animated
            && !currentText.isEmpty
            && window != nil
            && (now - changedAt) >= 0.15
            && !UIAccessibility.isReduceMotionEnabled
        changedAt = now

        let newValue = parseDigitsNumber(text)
        let oldValue = parseDigitsNumber(currentText)
        let direction: CGFloat = (newValue < oldValue) ? -1.0 : 1.0
        let lineHeight = font.lineHeight > 0 ? font.lineHeight : bounds.height
        let distance = lineHeight * 0.6

        currentText = text
        accessibilityLabel = text

        let oldChars = characters
        let oldSlots = slots
        let newChars = splitCharacters(text)

        var nextSlots: [UILabel] = []
        nextSlots.reserveCapacity(newChars.count)
        var incoming: [UILabel] = []
        var outgoing: [UILabel] = []

        // Right-aligned slot matching from the trailing edge so changing digit counts
        // (e.g. "9:59" -> "10:00" or "-10:00" -> "-9:59") keep matching positions aligned.
        let maxCount = max(oldChars.count, newChars.count)
        if maxCount > 0 {
            for k in stride(from: maxCount, through: 1, by: -1) {
                let oldIdx = oldChars.count - k
                let newIdx = newChars.count - k
                let oldChar = oldIdx >= 0 ? oldChars[oldIdx] : nil
                let newChar = newIdx >= 0 ? newChars[newIdx] : nil

                if let oldChar, let newChar, oldChar == newChar, oldIdx < oldSlots.count {
                    nextSlots.append(oldSlots[oldIdx])
                } else {
                    if oldIdx >= 0 && oldIdx < oldSlots.count {
                        outgoing.append(oldSlots[oldIdx])
                    }
                    if let newChar {
                        let newSlot = makeSlot(for: newChar)
                        nextSlots.append(newSlot)
                        incoming.append(newSlot)
                    }
                }
            }
        }

        let previousSize = intrinsicContentSize
        characters = newChars
        slots = nextSlots
        if intrinsicContentSize != previousSize {
            invalidateIntrinsicContentSize()
        }

        let targetFrames = frames(for: newChars)

        if !shouldAnimate {
            for slot in outgoing {
                slot.layer.removeAllAnimations()
                slot.removeFromSuperview()
            }
            for i in 0..<min(nextSlots.count, targetFrames.count) {
                let slot = nextSlots[i]
                slot.layer.removeAllAnimations()
                slot.transform = .identity
                slot.alpha = 1.0
                place(slot, in: targetFrames[i])
            }
            return
        }

        let offsetY = direction * distance
        let incomingSet = Set(incoming.map { ObjectIdentifier($0) })

        for slot in incoming {
            if let idx = nextSlots.firstIndex(where: { $0 === slot }), idx < targetFrames.count {
                place(slot, in: targetFrames[idx])
            }
            slot.transform = CGAffineTransform(translationX: 0, y: offsetY)
            slot.alpha = 0.0
        }

        UIView.animate(
            withDuration: 0.25,
            delay: 0,
            options: [.curveEaseIn, .allowUserInteraction, .beginFromCurrentState],
            animations: {
                for slot in outgoing {
                    slot.transform = CGAffineTransform(translationX: 0, y: -offsetY)
                    slot.alpha = 0.0
                }
            },
            completion: { _ in
                for slot in outgoing {
                    slot.removeFromSuperview()
                }
            }
        )

        UIView.animate(
            withDuration: 0.45,
            delay: 0,
            usingSpringWithDamping: 0.8,
            initialSpringVelocity: 0.0,
            options: [.allowUserInteraction, .beginFromCurrentState],
            animations: {
                for i in 0..<min(nextSlots.count, targetFrames.count) {
                    let slot = nextSlots[i]
                    if incomingSet.contains(ObjectIdentifier(slot)) {
                        slot.transform = .identity
                        slot.alpha = 1.0
                    } else {
                        self.place(slot, in: targetFrames[i])
                    }
                }
            },
            completion: nil
        )
    }
}

public struct PortDigitRollText: UIViewRepresentable {
    public let text: String
    public let font: UIFont
    public let color: UIColor
    public var alignment: NSTextAlignment = .left
    public var animated: Bool = true

    public init(
        text: String,
        font: UIFont,
        color: UIColor,
        alignment: NSTextAlignment = .left,
        animated: Bool = true
    ) {
        self.text = text
        self.font = font
        self.color = color
        self.alignment = alignment
        self.animated = animated
    }

    public func makeUIView(context: Context) -> PortDigitRollView {
        let view = PortDigitRollView()
        view.alignment = alignment
        view.show(text: text, font: font, color: color, animated: false)
        return view
    }

    public func updateUIView(_ uiView: PortDigitRollView, context: Context) {
        uiView.alignment = alignment
        uiView.show(text: text, font: font, color: color, animated: animated)
    }

    @available(iOS 16.0, *)
    public func sizeThatFits(_ proposal: ProposedViewSize, uiView: PortDigitRollView, context: Context) -> CGSize? {
        uiView.intrinsicContentSize
    }
}
