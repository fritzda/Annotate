import SwiftUI
import UIKit

struct StudioPanelHeader: View {
    let title: String
    var symbol: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        HStack(spacing: 10) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
            }
            Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Spacer()
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 30, height: 30)
                    .background(.quaternary, in: Circle())
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
            .keyboardShortcut(.cancelAction)
        }
    }
}

struct StudioSettingsGroup<Content: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Label(title, systemImage: symbol)
                .font(.headline)
                .labelStyle(.titleAndIcon)
                .accessibilityAddTraits(.isHeader)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(15)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 15))
    }
}

struct StudioSettingSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let format: (Double) -> String
    var ink: UIColor?
    var identifier: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title).font(.subheadline.weight(.medium))
                Spacer(minLength: 8)
                Text(format(value)).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
            }
            .accessibilityHidden(true)
            if let ink {
                StudioOpacitySlider(value: $value, range: range, ink: ink, title: title, identifier: identifier)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
            } else {
                Slider(value: $value, in: range)
                    .frame(minHeight: 44)
                    .accessibilityLabel(title)
                    .accessibilityValue(format(value))
                    .accessibilityIdentifier(identifier)
            }
        }
    }

    static func percent(_ value: Double) -> String { value.formatted(.percent.precision(.fractionLength(0))) }
    static func points(_ value: Double) -> String { "\(value.formatted(.number.precision(.fractionLength(0...1)))) pt" }
}

/// The system slider keeps pointer, keyboard and VoiceOver adjustment. Only the track is drawn here.
private struct StudioOpacitySlider: UIViewRepresentable {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let ink: UIColor
    let title: String
    let identifier: String

    func makeUIView(context: Context) -> StudioGradientSlider {
        let slider = StudioGradientSlider()
        slider.setContentHuggingPriority(.defaultLow, for: .horizontal)
        slider.addAction(UIAction { [weak slider, coordinator = context.coordinator] _ in
            if let slider { coordinator.value.wrappedValue = Double(slider.value) }
        }, for: .valueChanged)
        return slider
    }

    func updateUIView(_ slider: StudioGradientSlider, context: Context) {
        context.coordinator.value = $value
        slider.minimumValue = Float(range.lowerBound)
        slider.maximumValue = Float(range.upperBound)
        slider.value = Float(value)
        slider.ink = ink
        slider.accessibilityLabel = title
        slider.accessibilityValue = StudioSettingSlider.percent(value)
        slider.accessibilityIdentifier = identifier
    }

    @MainActor final class Coordinator {
        var value: Binding<Double>
        init(_ value: Binding<Double>) { self.value = value }
    }

    func makeCoordinator() -> Coordinator { Coordinator($value) }
}

@MainActor
final class StudioGradientSlider: UISlider {
    var ink = UIColor.black {
        didSet { if ink != oldValue { updateTrack() } }
    }
    private let rail = CALayer()
    private let gradient = CAGradientLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        let empty = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).image { _ in }
        setMinimumTrackImage(empty, for: .normal)
        setMaximumTrackImage(empty, for: .normal)
        isContinuous = true
        rail.masksToBounds = true
        rail.borderWidth = 1 / max(1, traitCollection.displayScale)
        rail.addSublayer(gradient)
        layer.insertSublayer(rail, at: 0)
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) {
            (slider: StudioGradientSlider, _) in slider.updateTrack()
        }
        updateTrack()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let rect = trackRect(forBounds: bounds)
        let low = thumbRect(forBounds: bounds, trackRect: rect, value: minimumValue).midX
        let high = thumbRect(forBounds: bounds, trackRect: rect, value: maximumValue).midX
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rail.frame = CGRect(x: min(low, high), y: rect.midY - 5, width: abs(high - low), height: 10)
        rail.cornerRadius = 5
        gradient.frame = rail.bounds
        gradient.startPoint = CGPoint(x: low <= high ? 0 : 1, y: 0.5)
        gradient.endPoint = CGPoint(x: low <= high ? 1 : 0, y: 0.5)
        CATransaction.commit()
    }

    private func updateTrack() {
        let tile = UIGraphicsImageRenderer(size: CGSize(width: 10, height: 10)).image { renderer in
            let context = renderer.cgContext
            context.setFillColor(UIColor.systemBackground.resolvedColor(with: traitCollection).cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 10, height: 10))
            context.setFillColor(UIColor.systemGray3.resolvedColor(with: traitCollection).cgColor)
            context.fill([CGRect(x: 0, y: 0, width: 5, height: 5), CGRect(x: 5, y: 5, width: 5, height: 5)])
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rail.backgroundColor = UIColor(patternImage: tile).cgColor
        rail.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
        let resolved = ink.resolvedColor(with: traitCollection)
        gradient.colors = [resolved.withAlphaComponent(0).cgColor, resolved.withAlphaComponent(1).cgColor]
        CATransaction.commit()
    }
}
