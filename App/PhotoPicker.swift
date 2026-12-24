import PhotosUI
import SnapKit
import UniformTypeIdentifiers

extension LedgerHome: PHPickerViewControllerDelegate {
    func choosePhoto() {
        // The system picker grants access only to the selected images.
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 0
        config.selection = .ordered
        config.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        presentFullScreen(picker)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true) { [weak self] in
            guard let self, !results.isEmpty else { return }
            self.scanImages(providers: results.map(\.itemProvider))
        }
    }

    func openImages(_ urls: [URL]) {
        pendingImages += urls.filter { $0.isFileURL && UTType(filenameExtension: $0.pathExtension)?.conforms(to: .image) == true }
        reviewPendingImages()
    }

    func reviewPendingImages() {
        guard !pendingImages.isEmpty, viewIfLoaded?.window != nil, presentedViewController == nil,
              !view.subviews.contains(where: { $0 is ScanProgress }) else { return }
        let urls = pendingImages
        pendingImages.removeAll()
        let scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
        let providers = urls.compactMap { NSItemProvider(contentsOf: $0) }
        guard providers.count == urls.count else {
            scoped.forEach { $0.stopAccessingSecurityScopedResource() }
            showError(LedgerError.unreadableImage)
            return
        }
        // Opening a document is not consent to record it. Always show a preview.
        scanImages(providers: providers, requireReview: true, scoped: scoped)
    }

    private func scanImages(providers: [NSItemProvider], requireReview: Bool = false, scoped: [URL] = []) {
        let progress = ScanProgress(cancellable: true)
        self.view.addSubview(progress)
        progress.snp.makeConstraints { $0.edges.equalToSuperview() }
        let scan = Task {
            defer {
                progress.onCancel = nil
                progress.removeFromSuperview()
                scoped.forEach { $0.stopAccessingSecurityScopedResource() }
                self.reviewPendingImages()
            }
            do {
                if requireReview || providers.count > 1 {
                    let batch = try await ReceiptScanner.reviewPhotos(providers) { current in
                        progress.setProgress(current, total: providers.count)
                    }
                    try Task.checkCancellation()
                    self.showBatch(batch)
                    return
                }
                let data = try await ReceiptScanner.imageData(from: providers[0])
                let result = try await ReceiptScanner.importImage(data) { [weak progress] part, total in
                    Task { @MainActor in progress?.setTileProgress(part, total: total) }
                }
                try Task.checkCancellation()
                switch result {
                case .batch(let batch): self.showBatch(batch)
                case .recorded(let entry): self.saved(entry, message: "已自动记账")
                case .duplicate(let entry): self.saved(entry, message: "已记过，未重复添加")
                case .review(let draft): self.showEditor(draft.entry, review: draft)
                }
            } catch {
                if !Task.isCancelled { self.showError(error) }
            }
        }
        progress.onCancel = { [weak progress] in
            scan.cancel()
            progress?.removeFromSuperview()
        }
    }
}
