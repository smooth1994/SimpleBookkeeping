import PhotosUI
import SnapKit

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
            let providers = results.map(\.itemProvider)
            let progress = ScanProgress(cancellable: true)
            self.view.addSubview(progress)
            progress.snp.makeConstraints { $0.edges.equalToSuperview() }
            let scan = Task {
                defer {
                    progress.onCancel = nil
                    progress.removeFromSuperview()
                }
                do {
                    if providers.count > 1 {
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
}
