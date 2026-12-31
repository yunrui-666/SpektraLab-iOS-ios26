//  FilmCameraController.swift — the film camera's AVFoundation engine.
//
//  A back/front photo session with multi-lens zoom stops (0.5× / 1× / 3× on
//  a multi-lens iPhone), pinch zoom, flash modes, a self-timer, tap-to-focus,
//  an AE/AF lock and a split-compare toggle for the viewfinder. The view
//  lives in `FilmCameraScreen.swift`; a finished capture is published as
//  `shot`.

import AVFoundation
import AudioToolbox
import Combine
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import UIKit

/// One frame taken by the in-app camera, ready to be filed on the wall.
struct FilmShot: Identifiable, Equatable {
    let id = UUID()
    let data: Data
}

/// The five optical blend modes of the double exposure (先叠光后显影).
enum DoubleExposureMode: String, CaseIterable, Identifiable, Sendable {
    case filmAdd, silhouette, highlight, shadow, dream

    var id: String { rawValue }

    var title: String {
        switch self {
        case .filmAdd: return "胶片加光"
        case .silhouette: return "剪影滤色"
        case .highlight: return "高光透叠"
        case .shadow: return "暗影压叠"
        case .dream: return "梦境融合"
        }
    }

    /// The Core Image compositing filter that matches the mode.
    var filterName: String {
        switch self {
        case .filmAdd: return "CIAdditionCompositing"
        case .silhouette: return "CIScreenBlendMode"
        case .highlight: return "CILightenBlendMode"
        case .shadow: return "CIDarkenBlendMode"
        case .dream: return "CISoftLightBlendMode"
        }
    }

    var next: DoubleExposureMode {
        let all = Self.allCases
        let index = all.firstIndex(of: self) ?? 0
        return all[(index + 1) % all.count]
    }
}

/// Session runner kept in a Sendable box so start/stop can hop off the
/// main actor without tripping Swift 6's sendability checks.
private final class FilmCameraSessionBox: @unchecked Sendable {
    let session = AVCaptureSession()
    func start() { session.startRunning() }
    func stop() { session.stopRunning() }
}

@MainActor
final class FilmCameraController: NSObject, ObservableObject {

    enum FlashSetting: String {
        case off, auto, on

        var title: String {
            switch self {
            case .off: return "关"
            case .auto: return "自动"
            case .on: return "开"
            }
        }

        var next: FlashSetting {
            switch self {
            case .off: return .auto
            case .auto: return .on
            case .on: return .off
            }
        }
    }

    struct LensStop: Identifiable, Equatable {
        /// Raw `videoZoomFactor` on the capture device.
        let id: String
        let zoom: CGFloat
        /// What the button says: "0.5×", "1×", "3×".
        let label: String
    }

    @Published private(set) var isReady = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var facing: AVCaptureDevice.Position = .back
    @Published private(set) var hasFlash = false
    @Published private(set) var lensStops: [LensStop] = []
    @Published private(set) var activeLensID = ""
    @Published private(set) var zoomDisplay: CGFloat = 1
    @Published private(set) var countdown = 0
    @Published private(set) var isCapturing = false
    @Published private(set) var focusLocked = false
    @Published var flash: FlashSetting = .off
    @Published var timerSeconds = 0
    /// Whether the viewfinder applies the selected film's LUT.
    @Published private(set) var previewLUTEnabled = true
    /// Whether the split-compare divider (original | film) is on.
    @Published private(set) var splitCompare = false
    /// Bright-line viewfinder guide (24–85 mm style frame).
    @Published private(set) var brightLineEnabled = false
    /// Double exposure: two frames blended in light before the film look.
    @Published private(set) var doubleExposureEnabled = false
    @Published private(set) var doubleExposureMode: DoubleExposureMode = .filmAdd
    /// The first frame of a double exposure waiting for the second.
    @Published private(set) var pendingExposureImage: UIImage?
    /// Colour temperature (Kelvin, 2500...8500) and tint (−100...100).
    @Published private(set) var kelvin: Double = 6500
    @Published private(set) var tintTone: Double = 0
    /// The finished frame, consumed and cleared by the camera screen.
    @Published var shot: FilmShot?

    /// The first frame of a double exposure, waiting for the second.
    private var pendingExposure: Data?
    /// White balance gains currently applied to the viewfinder and captures.
    private var whiteBalanceGains = SIMD3<Float>(1, 1, 1)

    /// The viewfinder's Metal renderer. Kept nonisolated so the capture queue
    /// can hand it frames; all state inside it is behind a lock.
    nonisolated(unsafe) let renderer = FilmViewfinderRenderer()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let videoQueue = DispatchQueue(label: "app.onephoto.camera.video", qos: .userInitiated)
    private var outputsAttached = false

    private let sessionBox = FilmCameraSessionBox()
    var session: AVCaptureSession { sessionBox.session }

    private let photoOutput = AVCapturePhotoOutput()
    private var device: AVCaptureDevice?
    private var configured = false
    /// Display zoom = raw zoom × this (0.5 on triple/dual-wide camera arrays
    /// whose widest lens is the 0.5× ultra-wide).
    private var zoomScale: CGFloat = 1
    private var countdownTask: Task<Void, Never>?

    /// Whether this device has any camera at all (the simulator does not).
    static var isAvailable: Bool {
        let types: [AVCaptureDevice.DeviceType] = [
            .builtInWideAngleCamera, .builtInDualWideCamera,
            .builtInTripleCamera, .builtInTrueDepthCamera,
        ]
        return !AVCaptureDevice.DiscoverySession(deviceTypes: types,
                                                 mediaType: .video,
                                                 position: .unspecified).devices.isEmpty
    }

    // MARK: - lifecycle

    func start() {
        guard !configured else { return }
        guard configure(position: .back) else { return }
        configured = true
        applyDefaultZoom()
        isReady = true
        applyConnectionOrientation()
        let box = sessionBox
        Task.detached(priority: .userInitiated) { box.start() }
    }

    func stop() {
        countdownTask?.cancel()
        countdownTask = nil
        countdown = 0
        guard configured else { return }
        let box = sessionBox
        Task.detached(priority: .utility) { box.stop() }
    }

    // MARK: - configuration

    private static func cameraDevice(for position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        let back: [AVCaptureDevice.DeviceType] = [
            .builtInTripleCamera, .builtInDualWideCamera,
            .builtInDualCamera, .builtInWideAngleCamera,
        ]
        let front: [AVCaptureDevice.DeviceType] = [
            .builtInTrueDepthCamera, .builtInWideAngleCamera,
        ]
        let preferred = position == .back ? back : front
        let discovery = AVCaptureDevice.DiscoverySession(deviceTypes: preferred,
                                                         mediaType: .video,
                                                         position: position)
        for type in preferred {
            if let match = discovery.devices.first(where: { $0.deviceType == type }) {
                return match
            }
        }
        return nil
    }

    private func configure(position: AVCaptureDevice.Position) -> Bool {
        guard let device = Self.cameraDevice(for: position) else {
            errorMessage = position == .back ? "找不到可用的后置相机" : "找不到可用的前置相机"
            return false
        }
        session.beginConfiguration()
        session.sessionPreset = .photo

        for input in session.inputs {
            session.removeInput(input)
        }
        do {
            let input = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(input) else {
                session.commitConfiguration()
                errorMessage = "无法添加相机输入"
                return false
            }
            session.addInput(input)
        } catch {
            session.commitConfiguration()
            errorMessage = "相机初始化失败：\(error.localizedDescription)"
            return false
        }
        self.device = device
        focusLocked = false

        if !outputsAttached {
            guard session.canAddOutput(photoOutput) else {
                session.commitConfiguration()
                errorMessage = "无法添加照片输出"
                return false
            }
            session.addOutput(photoOutput)
            photoOutput.maxPhotoQualityPrioritization = .quality

            guard session.canAddOutput(videoOutput) else {
                session.commitConfiguration()
                errorMessage = "无法添加取景输出"
                return false
            }
            videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
            videoOutput.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
            ]
            videoOutput.alwaysDiscardsLateVideoFrames = true
            session.addOutput(videoOutput)
            outputsAttached = true
        }

        configureZoomStops(for: device)
        hasFlash = device.hasFlash
        facing = position
        renderer.setMirrored(position == .front)
        errorMessage = nil
        session.commitConfiguration()

        // The commit above creates the new input's output connections. The
        // portrait angle has to be applied to *those* connections: setting it
        // inside the configuration block while a session is already running
        // can leave the freshly switched front connection at 0°, which is
        // why the selfie preview arrived sideways.
        applyConnectionOrientation()
        return true
    }

    /// Portrait orientation for the stills, native buffers for the viewfinder.
    ///
    /// The photo connection is rotated 90° so JPEGs come back upright, and
    /// front stills are mirrored to match the viewfinder. The video
    /// connection is deliberately pinned to 0° (the sensor's native landscape
    /// buffers): the preview shader rotates 90° clockwise and mirrors on its
    /// own.
    private func applyConnectionOrientation() {
        if let photo = photoOutput.connection(with: .video) {
            if photo.isVideoRotationAngleSupported(90) {
                photo.videoRotationAngle = 90
            } else if photo.isVideoOrientationSupported {
                photo.videoOrientation = .portrait
            }
            if photo.isVideoMirroringSupported {
                photo.automaticallyAdjustsVideoMirroring = false
                photo.isVideoMirrored = facing == .front
            }
        }
        if let video = videoOutput.connection(with: .video) {
            if video.isVideoRotationAngleSupported(0) {
                video.videoRotationAngle = 0
            }
            if video.isVideoMirroringSupported {
                video.automaticallyAdjustsVideoMirroring = false
                video.isVideoMirrored = false
            }
        }
    }

    /// Re-orients a captured JPEG so the darkroom always receives an upright
    /// portrait frame. The connection's 90° rotation is normally baked into
    /// the photo already; if a connection dropped it, the still arrives
    /// landscape (or with a non-up EXIF orientation) and is redrawn here.
    private static func uprightJPEG(from data: Data) -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return data
        }
        let exif = (properties[kCGImagePropertyOrientation] as? UInt32) ?? 1
        if exif == 1, cgImage.width <= cgImage.height {
            return data
        }
        let orientation: UIImage.Orientation
        switch exif {
        case 2: orientation = .upMirrored
        case 3: orientation = .down
        case 4: orientation = .downMirrored
        case 5: orientation = .leftMirrored
        case 6: orientation = .right
        case 7: orientation = .rightMirrored
        case 8: orientation = .left
        default: orientation = .up
        }
        let upright = UIImage(cgImage: cgImage, scale: 1, orientation: orientation)
        let size = upright.size
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let normalised: UIImage
        if size.height >= size.width {
            normalised = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                upright.draw(in: CGRect(origin: .zero, size: size))
            }
        } else {
            // The connection's rotation did not reach the still: the sensor's
            // native landscape frame needs 90° clockwise to stand upright.
            let rotatedSize = CGSize(width: size.height, height: size.width)
            normalised = UIGraphicsImageRenderer(size: rotatedSize, format: format).image { context in
                context.cgContext.translateBy(x: rotatedSize.width, y: 0)
                context.cgContext.rotate(by: .pi / 2)
                upright.draw(in: CGRect(origin: .zero, size: size))
            }
        }
        return normalised.jpegData(compressionQuality: 0.95) ?? data
    }

    private func configureZoomStops(for device: AVCaptureDevice) {
        let switchable: Set<AVCaptureDevice.DeviceType> = [
            .builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera,
        ]
        let hasUltraWide = device.deviceType == .builtInTripleCamera
            || device.deviceType == .builtInDualWideCamera
        zoomScale = hasUltraWide ? 0.5 : 1
        var raw: [CGFloat] = [1.0]
        let canSwitch = switchable.contains(device.deviceType)
        if canSwitch {
            raw += device.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat(truncating: $0) }
        }
        // De-duplicate and sort; the array is already ascending in practice.
        raw = Array(Set(raw)).sorted()
        lensStops = raw.map { factor in
            LensStop(id: String(format: "%.2f", factor),
                     zoom: factor,
                     label: Self.zoomLabel(factor * zoomScale))
        }
        // Open on the 1× wide lens when the array has one; otherwise on the
        // only (or widest) stop. The device zoom is applied after the session
        // configuration commits, in applyDefaultZoom().
        let preferred = lensStops.first(where: { $0.label == "1×" }) ?? lensStops.first
        if let preferred {
            activeLensID = preferred.id
            zoomDisplay = preferred.zoom * zoomScale
        } else {
            activeLensID = ""
            zoomDisplay = 1
        }
    }

    /// Apply the lens picked during configuration (kept separate so the zoom
    /// lock happens after `commitConfiguration`, when the device is ready).
    private func applyDefaultZoom() {
        guard let device, let stop = lensStops.first(where: { $0.id == activeLensID }) else { return }
        applyRawZoom(stop.zoom, on: device)
        activeLensID = stop.id
        zoomDisplay = stop.zoom * zoomScale
    }

    private static func zoomLabel(_ value: CGFloat) -> String {
        if abs(value - value.rounded()) < 0.05 {
            return String(format: "%.0f×", value)
        }
        return String(format: "%.1f×", value)
    }

    // MARK: - viewfinder look

    /// Pick the film the viewfinder previews. The analytic table is baked
    /// here (a few milliseconds) so the viewfinder changes immediately; the
    /// screen replaces it with the engine-baked cube as soon as it is ready.
    func setPreviewFilm(_ stock: Stock?) {
        guard let stock else {
            renderer.updateLUT(cube: nil, size: FilmLookTable.dimension)
            return
        }
        renderer.updateLUT(cube: FilmLookTable.cube(for: stock), size: FilmLookTable.dimension)
    }

    /// Replace the viewfinder LUT with a cube baked by the real engine
    /// (`PreviewLUTBaker`), so the preview matches the darkroom's print.
    func setBakedPreview(cube: [Float16], dimension: Int) {
        renderer.updateLUT(cube: cube, size: dimension)
    }

    func togglePreviewLUT() {
        previewLUTEnabled.toggle()
        renderer.setLUTEnabled(previewLUTEnabled)
    }

    /// Toggle the original-vs-film split compare divider.
    func toggleSplitCompare() {
        splitCompare.toggle()
        renderer.setSplitCompare(splitCompare)
    }

    /// Move the split-compare divider, 0...1 across the viewfinder.
    func setSplitFraction(_ value: CGFloat) {
        renderer.setSplitFraction(Float(value))
    }

    /// Toggle the bright-line viewfinder guide (24–85 mm style frame).
    func toggleBrightLine() {
        brightLineEnabled.toggle()
    }

    /// Toggle double exposure. Turning it off drops a pending first frame.
    func toggleDoubleExposure() {
        doubleExposureEnabled.toggle()
        if !doubleExposureEnabled {
            clearPendingExposure()
        }
    }

    /// Cycle the five optical blend modes.
    func cycleDoubleExposureMode() {
        doubleExposureMode = doubleExposureMode.next
    }

    /// Throw away the first exposure and start the pair over.
    func clearPendingExposure() {
        pendingExposure = nil
        pendingExposureImage = nil
    }

    /// The colour temperature and tint dials. The gains follow the Planckian
    /// locus, neutral at 6500 K (higher Kelvin = warmer, like a develop
    /// temperature dial), and are applied the same way to the viewfinder
    /// (shader) and to captures (Core Image).
    func setWhiteBalance(kelvin: Double, tint: Double) {
        let k = min(max(kelvin, 2500), 8500)
        let t = min(max(tint, -100), 100)
        self.kelvin = k
        self.tintTone = t
        let gains = Self.wbGains(kelvin: k, tint: t)
        self.whiteBalanceGains = gains
        renderer.setWhiteBalanceGains(gains)
    }

    static func wbGains(kelvin: Double, tint: Double) -> SIMD3<Float> {
        func planck(_ kelvin: Double) -> (Double, Double, Double) {
            let t = kelvin / 100
            var r = 0.0, g = 0.0, b = 0.0
            if t <= 66 {
                r = 255
                g = 99.4708025861 * log(t) - 161.1195681661
                if t <= 19 {
                    b = 0
                } else {
                    b = 138.5177312231 * log(t - 10) - 305.0447927307
                }
            } else {
                r = 329.698727446 * pow(t - 60, -0.1332047592)
                g = 288.1221695283 * pow(t - 60, -0.0755148492)
                b = 255
            }
            return (min(max(r, 0), 255) / 255, min(max(g, 0), 255) / 255, min(max(b, 0), 255) / 255)
        }
        let base = planck(6500)
        let cur = planck(kelvin)
        // Greater Kelvin = warmer: divide the neutral by the dialed locus.
        var gr = base.0 / max(cur.0, 0.02)
        var gg = base.1 / max(cur.1, 0.02)
        var gb = base.2 / max(cur.2, 0.02)
        let tt = tint / 100
        if tt != 0 {
            gr *= 1 + 0.12 * tt
            gb *= 1 + 0.12 * tt
            gg *= 1 - 0.12 * tt
        }
        return SIMD3(Float(max(gr, 0.05)), Float(max(gg, 0.05)), Float(max(gb, 0.05)))
    }

    // MARK: - controls

    func cycleFlash() {
        guard hasFlash else { return }
        flash = flash.next
    }

    func cycleTimer() {
        switch timerSeconds {
        case 0: timerSeconds = 3
        case 3: timerSeconds = 5
        case 5: timerSeconds = 10
        default: timerSeconds = 0
        }
    }

    func flip() {
        guard configured, !isCapturing, countdown == 0 else { return }
        guard configure(position: facing == .back ? .front : .back) else { return }
        applyDefaultZoom()
    }

    /// Autofocus and meter at a point tapped in the viewfinder.
    func focus(atViewPoint point: CGPoint, viewSize: CGSize) {
        guard let device, let devicePoint = devicePoint(fromViewPoint: point, viewSize: viewSize) else { return }
        do {
            try device.lockForConfiguration()
            if device.isFocusPointOfInterestSupported,
               device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusPointOfInterest = devicePoint
                device.focusMode = .continuousAutoFocus
            }
            if device.isExposurePointOfInterestSupported,
               device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposurePointOfInterest = devicePoint
                device.exposureMode = .continuousAutoExposure
            }
            device.unlockForConfiguration()
            focusLocked = false
        } catch {
            return
        }
    }

    /// AE/AF lock at the middle of the viewfinder (the lock button's action).
    func lockFocusAndExposure() {
        guard let device else { return }
        let center = devicePoint(fromViewPoint: CGPoint(x: 0.5, y: 0.5),
                                 viewSize: CGSize(width: 1, height: 1)) ?? CGPoint(x: 0.5, y: 0.5)
        do {
            try device.lockForConfiguration()
            if device.isFocusPointOfInterestSupported,
               device.isFocusModeSupported(.locked) {
                device.focusPointOfInterest = center
                device.focusMode = .locked
            }
            if device.isExposurePointOfInterestSupported,
               device.isExposureModeSupported(.locked) {
                device.exposurePointOfInterest = center
                device.exposureMode = .locked
            }
            if device.isWhiteBalanceModeSupported(.locked) {
                device.whiteBalanceMode = .locked
            }
            device.unlockForConfiguration()
            focusLocked = true
        } catch {
            return
        }
    }

    func unlockFocusAndExposure() {
        guard let device, focusLocked else { return }
        do {
            try device.lockForConfiguration()
            if device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusPointOfInterest = CGPoint(x: 0.5, y: 0.5)
                device.focusMode = .continuousAutoFocus
            }
            if device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposurePointOfInterest = CGPoint(x: 0.5, y: 0.5)
                device.exposureMode = .continuousAutoExposure
            }
            if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                device.whiteBalanceMode = .continuousAutoWhiteBalance
            }
            device.unlockForConfiguration()
            focusLocked = false
        } catch {
            return
        }
    }

    func selectLens(_ id: String) {
        guard let stop = lensStops.first(where: { $0.id == id }), let device else { return }
        applyRawZoom(stop.zoom, on: device)
        activeLensID = stop.id
    }

    /// Pinch zoom. `displayFactor` is in the UI's units (1 = wide lens).
    func setZoom(displayFactor: CGFloat) {
        guard let device else { return }
        applyRawZoom(displayFactor / max(zoomScale, 0.01), on: device)
        if let exact = lensStops.first(where: { abs($0.zoom * zoomScale - zoomDisplay) < 0.02 }) {
            activeLensID = exact.id
        } else {
            activeLensID = ""
        }
    }

    /// Maps a point in the full-screen preview to the capture device's
    /// normalized point. Mirrors the preview shader's aspect-fill crop, front
    /// mirror and the 90° landscape→portrait relation.
    private func devicePoint(fromViewPoint point: CGPoint, viewSize: CGSize) -> CGPoint? {
        guard viewSize.width > 0, viewSize.height > 0 else { return nil }
        let frameAspect = max(renderer.videoAspect, 0.01)
        let viewAspect = viewSize.width / viewSize.height
        let uvScale: CGPoint
        if frameAspect > viewAspect {
            uvScale = CGPoint(x: viewAspect / frameAspect, y: 1)
        } else {
            uvScale = CGPoint(x: 1, y: frameAspect / viewAspect)
        }
        let sx = min(max(point.x / viewSize.width, 0), 1)
        let sy = min(max(point.y / viewSize.height, 0), 1)
        let rx = facing == .front ? 1 - sx : sx
        let u = 0.5 + (rx - 0.5) * uvScale.x
        let v = 0.5 + (sy - 0.5) * uvScale.y
        // The video connection delivers the sensor's landscape frame; the
        // shader rotates it 90° clockwise for portrait. Undo that to land on
        // the device's own axes.
        return CGPoint(x: min(max(v, 0), 1), y: min(max(1 - u, 0), 1))
    }

    private func applyRawZoom(_ raw: CGFloat, on device: AVCaptureDevice) {
        let maxRaw = min(device.maxAvailableVideoZoomFactor, 12 / max(zoomScale, 0.01))
        let clamped = max(device.minAvailableVideoZoomFactor, min(raw, maxRaw))
        do {
            try device.lockForConfiguration()
            device.videoZoomFactor = clamped
            device.unlockForConfiguration()
        } catch {
            return
        }
        zoomDisplay = clamped * zoomScale
    }

    // MARK: - shutter

    func shutterPressed() {
        guard isReady, !isCapturing, countdown == 0, errorMessage == nil else { return }
        if timerSeconds > 0 {
            beginCountdown(from: timerSeconds)
        } else {
            capture()
        }
    }

    func cancelCountdown() {
        countdownTask?.cancel()
        countdownTask = nil
        countdown = 0
    }

    private func beginCountdown(from seconds: Int) {
        cancelCountdown()
        countdown = seconds
        countdownTask = Task { [weak self] in
            var left = seconds
            while left > 0 {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
                left -= 1
                self?.countdown = left
            }
            guard !Task.isCancelled else { return }
            self?.countdownTask = nil
            self?.capture()
        }
    }

    private func capture() {
        guard !isCapturing else { return }
        isCapturing = true
        // Mechanical shutter click (the system camera sound).
        AudioServicesPlaySystemSound(1108)
        let settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
        if hasFlash {
            let mode: AVCaptureDevice.FlashMode
            switch flash {
            case .off: mode = .off
            case .auto: mode = .auto
            case .on: mode = .on
            }
            if photoOutput.supportedFlashModes.contains(mode) {
                settings.flashMode = mode
            }
        }
        settings.photoQualityPrioritization = .quality
        photoOutput.capturePhoto(with: settings, delegate: self)
    }
}

// MARK: - AVCapturePhotoCaptureDelegate

extension FilmCameraController: AVCapturePhotoCaptureDelegate {
    nonisolated func photoOutput(_ output: AVCapturePhotoOutput,
                                 didFinishProcessingPhoto photo: AVCapturePhoto,
                                 error: Error?) {
        if let error {
            let message = error.localizedDescription
            Task { @MainActor [weak self] in
                self?.isCapturing = false
                self?.errorMessage = "拍摄失败：\(message)"
            }
            return
        }
        guard let data = photo.fileDataRepresentation() else {
            Task { @MainActor [weak self] in
                self?.isCapturing = false
                self?.errorMessage = "拍摄失败：没有照片数据"
            }
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let upright = Self.uprightJPEG(from: data)
            let exposed = Self.applyingWhiteBalance(upright, gains: self.whiteBalanceGains)
            self.isCapturing = false
            if self.doubleExposureEnabled {
                if let first = self.pendingExposure {
                    let blended = Self.blend(first: first, second: exposed,
                                             mode: self.doubleExposureMode)
                    self.pendingExposure = nil
                    self.pendingExposureImage = nil
                    self.shot = FilmShot(data: blended ?? exposed)
                } else {
                    self.pendingExposure = exposed
                    self.pendingExposureImage = UIImage(data: exposed)
                }
            } else {
                self.shot = FilmShot(data: exposed)
            }
        }
    }

    /// Bake the colour temperature / tint gains into the capture, so the
    /// print carries the same white balance as the viewfinder.
    private static func applyingWhiteBalance(_ data: Data, gains: SIMD3<Float>) -> Data {
        if abs(gains.x - 1) < 0.001, abs(gains.y - 1) < 0.001, abs(gains.z - 1) < 0.001 {
            return data
        }
        guard let image = CIImage(data: data),
              let filter = CIFilter(name: "CIColorMatrix") else { return data }
        filter.setValue(image, forKey: kCIInputImageKey)
        filter.setValue(CIVector(x: CGFloat(gains.x), y: 0, z: 0, w: 0), forKey: "inputRVector")
        filter.setValue(CIVector(x: 0, y: CGFloat(gains.y), z: 0, w: 0), forKey: "inputGVector")
        filter.setValue(CIVector(x: 0, y: 0, z: CGFloat(gains.z), w: 0), forKey: "inputBVector")
        filter.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputAVector")
        guard let output = filter.outputImage,
              let cgImage = CIContext().createCGImage(output, from: output.extent) else { return data }
        return UIImage(cgImage: cgImage).jpegData(compressionQuality: 0.95) ?? data
    }

    /// The second exposure blended over the first in light (胶片加光 / 剪影滤色 /
    /// 高光透叠 / 暗影压叠 / 梦境融合).
    private static func blend(first: Data, second: Data, mode: DoubleExposureMode) -> Data? {
        guard let background = CIImage(data: first),
              let foreground = CIImage(data: second),
              let filter = CIFilter(name: mode.filterName) else { return nil }
        filter.setValue(foreground, forKey: kCIInputImageKey)
        filter.setValue(background, forKey: kCIInputBackgroundImageKey)
        guard let output = filter.outputImage,
              let cgImage = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cgImage).jpegData(compressionQuality: 0.95)
    }
}

// MARK: - AVCaptureVideoDataOutputSampleBufferDelegate

extension FilmCameraController: AVCaptureVideoDataOutputSampleBufferDelegate {
    nonisolated func captureOutput(_ output: AVCaptureOutput,
                                   didOutput sampleBuffer: CMSampleBuffer,
                                   from connection: AVCaptureConnection) {
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        renderer.submit(pixelBuffer: buffer)
    }
}
