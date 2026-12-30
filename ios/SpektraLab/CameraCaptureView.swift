//  CameraCaptureView.swift — take a photo and send it straight to the darkroom.
//
//  The smallest useful camera path: Apple's own camera UI takes the picture,
//  and the captured frame is handed back to the view model, which files it on
//  the wall and opens it in the editor so the next thing on screen is the
//  print being developed.

import SwiftUI
import UIKit

struct CameraCaptureView: UIViewControllerRepresentable {
    /// Called once with the captured frame. The presenter dismisses the picker.
    var onCapture: (UIImage) -> Void
    /// Called when the person backs out without taking a photo.
    var onCancel: () -> Void

    /// Whether this device can take pictures at all (the simulator cannot).
    @MainActor
    static var isAvailable: Bool {
        UIImagePickerController.isSourceTypeAvailable(.camera)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.delegate = context.coordinator
        picker.sourceType = .camera
        picker.mediaTypes = ["public.image"]
        picker.cameraCaptureMode = .photo
        picker.modalPresentationStyle = .fullScreen
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        private let parent: CameraCaptureView

        init(_ parent: CameraCaptureView) {
            self.parent = parent
        }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            if let image = (info[.originalImage] ?? info[.editedImage]) as? UIImage {
                parent.onCapture(image)
            } else {
                parent.onCancel()
            }
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.onCancel()
        }
    }
}
