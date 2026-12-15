import CoreImage
import PencilKit
import UniformTypeIdentifiers
import UIKit

@MainActor
final class StudioCapture: NSObject, LiveStudioFeature, UIDocumentPickerDelegate {
    private unowned let studio: LiveStudioPad
    private let ci = CIContext()
    private var exportFolder: URL?
    required init(studio: LiveStudioPad) { self.studio = studio }

    func items(in section: StudioMenuSection) -> [UIMenuElement] {
        guard section == .share else { return [] }
        let choices = [true,false].map { desktop in
            UIAction(title: desktop ? "Current Overlay and Canvas" : "Colored Canvas Only",
                     image: UIImage(systemName: desktop ? "display" : "square.fill"),
                     attributes: studio.ready ? [] : [.disabled]) { [weak self] _ in
                guard let self else { return }
                requestExport(includeDesktop: desktop)
            }
        }
        return [UIMenu(title: "Save screenshot…", image: UIImage(systemName: "camera"), children: choices)]
    }
    func requestExport(includeDesktop: Bool) {
        guard studio.ready, let epoch = studio.controller.activeDisplayEpoch else { return }
        studio.dismissPanel { [weak self] in
            guard let self, studio.ready, studio.controller.activeDisplayEpoch == epoch else { return }
            export(desktop: includeDesktop && studio.showsDesktop)
        }
    }

    private func export(desktop: Bool) {
        guard studio.ready, studio.controller.presentedViewController == nil else { return }
        let board = studio.canvas.bounds
        guard board.width > 0, board.height > 0 else { return }
        let frame = studio.surface.video?.presentedFrame
        var image: CGImage?
        if desktop {
            guard let frame else { failure(); return }
            let input = CIImage(cvPixelBuffer: frame.pixels)
            image = ci.createCGImage(input, from: input.extent)
            guard image != nil else { failure(); return }
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = frame.map { CGFloat($0.width) / board.width } ?? 2
        format.opaque = true
        let bytes = UIGraphicsImageRenderer(bounds: board, format: format).pngData { output in
            let c = output.cgContext
            if let image { UIImage(cgImage: image).draw(in: board) }
            else {
                studio.controller.view.traitCollection.performAsCurrent {
                    UIColor.systemBackground.setFill(); UIRectFill(board)
                    studio.canvasColor.withAlphaComponent(studio.canvasOpacity).setFill()
                    c.fill(board)
                }
            }
            studio.surface.guides.layer.render(in: c)
            if studio.visible {
                studio.canvas.traitCollection.performAsCurrent {
                    studio.canvas.drawing.image(from: board, scale: format.scale).draw(in: board)
                }
                LiveInkRenderer.draw(studio.vectors, in: c, size: board.size)
            }
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
            exportFolder = dir
            let file = dir.appendingPathComponent(desktop ? "Annotated Mac display.png" : "Annotated canvas.png")
            try bytes.write(to: file, options: [.atomic, .completeFileProtection])
            let picker = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
            picker.delegate = self
            studio.controller.present(picker, animated: true)
        } catch { cleanup(); failure() }
    }
    private func failure() {
        let alert = UIAlertController(title: "Couldn’t save this screenshot", message: "Wait for a live frame and try again.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        studio.controller.present(alert, animated: true)
    }
    private func cleanup() {
        if let exportFolder { try? FileManager.default.removeItem(at: exportFolder) }
        exportFolder = nil
    }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { cleanup() }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { cleanup() }
}
