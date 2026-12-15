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
        let bytes = renderPNG(in: board, desktop: image, scale: frame.map { CGFloat($0.width) / board.width } ?? 2)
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

    func renderPNG(in board: CGRect, desktop: CGImage?, scale: CGFloat) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        return UIGraphicsImageRenderer(bounds: board, format: format).pngData { output in
            let context = output.cgContext
            if let desktop { UIImage(cgImage: desktop).draw(in: board) }
            else {
                studio.controller.view.traitCollection.performAsCurrent {
                    UIColor.systemBackground.setFill(); UIRectFill(board)
                    studio.canvasColor.withAlphaComponent(studio.canvasOpacity).setFill()
                    context.fill(board)
                }
            }
            studio.surface.guides.layer.render(in: context)
            if studio.visible {
                studio.canvas.traitCollection.performAsCurrent {
                    studio.canvas.drawing.image(from: board, scale: scale).draw(in: board)
                }
                LiveInkRenderer.draw(studio.vectors, in: context, size: board.size)
            }
        }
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
