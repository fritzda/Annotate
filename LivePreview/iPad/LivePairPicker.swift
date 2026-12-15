import UIKit

@MainActor
final class LivePairPicker: UITableViewController {
    var rows: () -> [(String, () -> Void)] = { [] }
    private var items = [(String, () -> Void)]()

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Connect to a Mac"
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 60
        reload()
    }
    func reload() {
        guard isViewLoaded else { return }
        items = rows()
        tableView.reloadData()
    }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        items.count + 1
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        var content = cell.defaultContentConfiguration()
        content.textProperties.adjustsFontForContentSizeCategory = true
        content.textProperties.numberOfLines = 0
        content.textProperties.lineBreakMode = .byWordWrapping
        if items.indices.contains(indexPath.row) {
            content.text = items[indexPath.row].0
        } else {
            content.text = "On your Mac, click Pair an iPad. Then choose Annotate Mac here. Use Wi-Fi, Bluetooth, or a USB data cable."
            content.textProperties.font = .preferredFont(forTextStyle: .footnote, compatibleWith: traitCollection)
            content.textProperties.color = .secondaryLabel
            cell.selectionStyle = .none
            cell.accessibilityTraits = .staticText
            cell.accessibilityIdentifier = "pairingHelp"
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, willSelectRowAt indexPath: IndexPath) -> IndexPath? {
        items.indices.contains(indexPath.row) ? indexPath : nil
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard items.indices.contains(indexPath.row) else { return }
        items[indexPath.row].1()
    }
}
