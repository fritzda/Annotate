import PencilKit
import UIKit

@MainActor
final class StudioMarkupStyles: LiveStudioFeature {
    struct Values: Codable, Equatable {
        var width: Double
        var opacity: Double
        var cursor: Double

        static func initial(_ tool: LiveStudioTool) -> Self {
            Values(width: tool == .marker ? 18 : 4, opacity: tool == .marker ? 0.48 : 1, cursor: 20)
        }
    }

    private let preference: StudioPreference<[String: Values]>
    private var styles: [String: Values]
    private unowned let studio: LiveStudioPad

    convenience init(studio: LiveStudioPad) { self.init(studio: studio, defaults: .standard) }

    init(studio: LiveStudioPad, defaults: UserDefaults) {
        self.studio = studio
        preference = StudioPreference("markupStyles", default: [:], defaults: defaults)
        styles = preference.value
        studio.cursorDiameter = { [weak self] tool in CGFloat(self?.values(tool).cursor ?? 20) }
        studio.style = { [weak self] tool in
            let state = self?.values(tool) ?? Values.initial(tool)
            return (state.width, state.opacity)
        }
        studio.onPickerInkStyle = { [weak self] tool, width, opacity in
            guard let self else { return }
            var state = values(tool)
            state.width = width
            state.opacity = opacity
            store(state, for: tool)
        }
    }

    /// PencilKit clamps each ink to its own supported range before drawing.
    static func widthRange(for tool: LiveStudioTool) -> ClosedRange<Double> {
        let range: ClosedRange<CGFloat>
        switch tool {
        case .pen: range = PKInkingTool.InkType.pen.validWidthRange
        case .marker: range = PKInkingTool.InkType.marker.validWidthRange
        default: return 1...48
        }
        return max(1, range.lowerBound)...min(48, range.upperBound)
    }

    static func widths(for tool: LiveStudioTool) -> [Double] {
        switch tool {
        case .pen: [1, 3, 6, 12, 24]
        case .marker: [8, 12, 18, 30, 48]
        default: [1, 4, 10, 24, 48]
        }
    }

    private func bounded(_ value: Values, for tool: LiveStudioTool) -> Values {
        let range = Self.widthRange(for: tool)
        return Values(width: min(range.upperBound, max(range.lowerBound, value.width)),
                      opacity: min(1, max(0.01, value.opacity)), cursor: min(96, max(4, value.cursor)))
    }

    func values(_ tool: LiveStudioTool) -> Values {
        bounded(styles[tool.rawValue] ?? .initial(tool), for: tool)
    }

    private func store(_ values: Values, for tool: LiveStudioTool) {
        let next = bounded(values, for: tool)
        guard next != self.values(tool) else { return }
        styles[tool.rawValue] = next
        preference.value = styles
    }

    func change(_ tool: LiveStudioTool, _ key: WritableKeyPath<Values, Double>, to value: Double) {
        var state = values(tool)
        state[keyPath: key] = value
        store(state, for: tool)
        if tool == studio.tool { studio.applyTool() }
        studio.refresh()
    }

    func items(in section: StudioMenuSection) -> [UIMenuElement] {
        guard section == .ink || section == .settings else { return [] }
        let choices = LiveStudioTool.allCases.map { tool in
            UIAction(title: tool.title, image: UIImage(systemName: tool.symbol)) { [weak self] _ in
                self?.studio.showToolInspector(tool)
            }
        }
        return [UIMenu(title: "Tool settings", image: UIImage(systemName: "slider.horizontal.3"), children: choices)]
    }
}
