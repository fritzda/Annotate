import SwiftUI
import UIKit

@MainActor
final class StudioMarkupStyles: LiveStudioFeature {
    struct Values: Codable {
        var width: Double
        var opacity: Double
        var cursor: Double
        static func initial(_ tool: LiveStudioTool) -> Self {
            Values(width: tool == .marker ? 18 : 4, opacity: tool == .marker ? 0.48 : 1, cursor: 20)
        }
    }
    private let preference = StudioPreference("markupStyles", default: [String: Values]())
    private unowned let studio: LiveStudioPad
    init(studio: LiveStudioPad) {
        self.studio = studio
        studio.cursorDiameter = { [weak self] tool in CGFloat(self?.values(tool).cursor ?? 20) }
        studio.style = { [weak self] tool in
            let state = self?.values(tool) ?? Values.initial(tool)
            return (CGFloat(state.width), CGFloat(state.opacity))
        }
        studio.onPickerInkStyle = { [weak self] tool, width, opacity in
            guard let self else { return }
            var updated = values(tool)
            let width = min(48, max(1, Double(width)))
            let opacity = min(1, max(0.01, Double(opacity)))
            guard abs(updated.width - width) > 0.001 || abs(updated.opacity - opacity) > 0.001 else { return }
            updated.width = width
            updated.opacity = opacity
            var all = preference.value
            all[tool.rawValue] = updated
            preference.value = all
        }
    }
    func values(_ tool: LiveStudioTool) -> Values {
        var stored = preference.value[tool.rawValue] ?? Values.initial(tool)
        stored.width = max(1, min(48, stored.width)); stored.opacity = max(0.01, min(1, stored.opacity))
        stored.cursor = max(4, min(96, stored.cursor))
        return stored
    }
    private func change(_ tool: LiveStudioTool, _ key: WritableKeyPath<Values, Double>, _ value: Double) {
        var styles = preference.value
        var setting = values(tool); setting[keyPath: key] = value
        styles[tool.rawValue] = setting
        preference.value = styles
        if tool == studio.tool { studio.applyTool(); studio.refresh() }
    }
    func items(in section: StudioMenuSection) -> [UIMenuElement] {
        guard section == .ink || section == .settings else { return [] }
        let adjustable = LiveStudioTool.allCases.filter { $0 != .cursor && $0 != .eraser }
        let choices = adjustable.map { tool in
            UIAction(title: tool.title, image: UIImage(systemName: tool.symbol)) { [weak self] _ in self?.edit(tool) }
        }
        return [UIMenu(title: "Tool size and opacity", image: UIImage(systemName: "slider.horizontal.3"), children: choices)]
    }
    private func edit(_ tool: LiveStudioTool) {
        let state = values(tool)
        studio.present(StudioControlSheet(tool.title + " style") {
            StudioValueSlider("Line width", value: state.width, in: 1...48, step: 1,
                              format: { String(Int($0)) + " pt" }) { [weak self] in self?.change(tool, \.width, $0) }
            StudioValueSlider("Cursor size", value: state.cursor, in: 4...96, step: 1,
                              format: { String(Int($0)) + " pt" }) { [weak self] in self?.change(tool, \.cursor, $0) }
            StudioValueSlider("Opacity", value: state.opacity, in: 0.01...1, step: 0.01,
                              format: { $0.formatted(.percent.precision(.fractionLength(0))) }) { [weak self] in self?.change(tool, \.opacity, $0) }
        })
    }
}
