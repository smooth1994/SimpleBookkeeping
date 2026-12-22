import PhotosUI
import SnapKit

extension LedgerHome: PHPickerViewControllerDelegate {
    func choosePhoto() {
        // The system picker grants access only to the selected image.
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 1
        config.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        present(picker, animated: true)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true) { [weak self] in
            guard let self, let provider = results.first?.itemProvider else { return }
            let progress = ScanProgress()
            self.view.addSubview(progress)
            progress.snp.makeConstraints { $0.edges.equalToSuperview() }
            Task {
                defer { progress.removeFromSuperview() }
                do {
                    let data = try await ReceiptScanner.imageData(from: provider)
                    switch try await ReceiptScanner.importImage(data) {
                    case .recorded(let entry): self.saved(entry, message: "已自动记账")
                    case .duplicate(let entry): self.saved(entry, message: "已记过，未重复添加")
                    case .review(let draft): self.showEditor(draft.entry, review: draft)
                    }
                } catch { self.showError(error) }
            }
        }
    }
}
