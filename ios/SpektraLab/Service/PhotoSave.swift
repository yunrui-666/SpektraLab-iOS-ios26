//  PhotoSave.swift — extra Photos writers for the camera: RAW (DNG), Live
//  Photo pairs and 4K video clips.

import Foundation
import Photos
import UIKit
import UniformTypeIdentifiers

extension PhotoLibrary {
    /// Save a single file-like resource (DNG, HEIC, JPEG…) to the system
    /// photo library.
    static func saveData(_ data: Data, uti: String) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw ExportError.permissionDenied
        }
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.uniformTypeIdentifier = uti
            request.addResource(with: .photo, data: data, options: options)
        }
    }

    /// Save a Live Photo: a still plus its paired 3-second movie.
    static func saveLivePhoto(photo: Data, video: URL) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw ExportError.permissionDenied
        }
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .photo, data: photo, options: nil)
            request.addResource(with: .pairedVideo, fileURL: video, options: nil)
        }
    }

    /// Save an in-memory UIImage (contact sheet, recipe poster) to the
    /// system library.
    static func saveImage(_ image: UIImage) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw ExportError.permissionDenied
        }
        guard let data = image.jpegData(compressionQuality: 0.94) else {
            throw ExportError.encodingFailed
        }
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .photo, data: data, options: nil)
        }
    }

    /// Save a recorded movie to the system photo library.
    static func saveVideo(at url: URL) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw ExportError.permissionDenied
        }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
        }
    }
}
