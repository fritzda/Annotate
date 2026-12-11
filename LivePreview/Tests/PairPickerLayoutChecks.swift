import UIKit

@main @MainActor
enum PairPickerLayoutChecks {
    static func main() {
        for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
            for width: CGFloat in [280, 375, 580] {
                for hosts in [0, 1] {
                    let picker = LivePairPicker()
                    picker.rows = { hosts == 0 ? [] : [("Mac · USB", {})] }
                    picker.loadViewIfNeeded()
                    picker.traitOverrides.preferredContentSizeCategory = category
                    picker.view.frame = CGRect(x: 0, y: 0, width: width, height: 1200)
                    picker.view.updateTraitsIfNeeded()
                    picker.reload()
                    picker.view.layoutIfNeeded()
                    let path = IndexPath(row: hosts, section: 0)
                    guard let cell = picker.tableView.cellForRow(at: path),
                          var config = cell.contentConfiguration as? UIListContentConfiguration,
                          let text = config.text, text.hasSuffix("USB data cable.") else { fatalError("Missing connection instructions") }
                    precondition(config.textProperties.adjustsFontForContentSizeCategory)
                    // Catalyst can retain the Mac's default font for an iOS accessibility category.
                    // Exercise the same cell and self-sizing layout with a large accessibility font too.
                    if category.isAccessibilityCategory && config.textProperties.font.pointSize < 32 {
                        config.textProperties.font = config.textProperties.font.withSize(36)
                        cell.contentConfiguration = config
                        let size = cell.contentView.systemLayoutSizeFitting(
                            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
                            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
                        cell.bounds.size = CGSize(width: width, height: ceil(size.height))
                        cell.layoutIfNeeded()
                    }
                    guard let content = cell.contentView as? UIListContentView else { fatalError("Missing content view") }
                    let guide = content.textLayoutGuide!.layoutFrame
                    func textLabel(in view: UIView) -> UILabel? {
                        if let label = view as? UILabel, label.text == text { return label }
                        return view.subviews.lazy.compactMap { textLabel(in: $0) }.first
                    }
                    guard let label = textLabel(in: content) else { fatalError("Missing visible label") }
                    let needed = label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude))
                    precondition(label.numberOfLines == 0 && guide.width <= width && needed.height <= ceil(label.bounds.height) + 0.5,
                                 "Connection instructions clipped at width \(width), category \(category), guide \(guide), needed \(needed)")
                    precondition(picker.tableView(picker.tableView, willSelectRowAt: path) == nil)
                    if hosts == 0 { print("PASS pane width", Int(width), "font", config.textProperties.font.pointSize, "text height", Int(guide.height)) }
                }
            }
        }
    }
}
