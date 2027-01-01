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
import UniformTypeIdentifiers

/// One frame taken by the in-app camera, ready to be filed on the wall.
struct FilmShot: Identifiable, Equatable {
    let id = UUID()
    let data: Data
    /// The style LUT picked in the camera, passed to the darkroom as a recipe
    /// (a single shot is graded there, not baked into its pixels).
    var styleID: String? = nil
    /// An OpenDRT direct-digital profile picked in the camera. The single
    /// shot is developed with `OpenDrtEngine.process` before it is filed.
    var drtID: String? = nil
    /// The rest of the camera look — white balance and tilt-shift — carried
    /// to the darkroom as a recipe so a single shot is developed and graded in
    /// the same order the viewfinder showed it.
    var grade: GradeRecipe? = nil
    /// JPEG for photos, DNG for RAW.
    var typeHint: UTType = .jpeg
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

/// The six shutter signatures of TRED's mechanical shutter.
enum ShutterSoundProfile: String, CaseIterable, Identifiable, Sendable {
    case leicaM, slrFm2, mediumFormat, compactGR, retroCCD, silent

    var id: String { rawValue }

    var title: String {
        switch self {
        case .leicaM: return "旁轴布帘"
        case .slrFm2: return "经典单反"
        case .mediumFormat: return "中画幅镜间"
        case .compactGR: return "口袋街拍"
        case .retroCCD: return "复古卡片"
        case .silent: return "静音"
        }
    }

    /// System sound id played for this profile; nil means silent.
    var soundID: SystemSoundID? {
        switch self {
        case .leicaM: return 1108
        case .slrFm2: return 1107
        case .mediumFormat: return 1106
        case .compactGR: return 1105
        case .retroCCD: return 1103
        case .silent: return nil
        }
    }
}

/// Photo / Live Photo / video capture.
enum CameraCaptureMode: String, CaseIterable, Identifiable, Sendable {
    case photo, live, video

    var id: String { rawValue }

    var title: String {
        switch self {
        case .photo: return "照片"
        case .live: return "实况"
        case .video: return "视频"
        }
    }
}

/// Video resolutions offered in video mode.
enum VideoResolution: String, CaseIterable, Identifiable, Sendable {
    case uhd4K, fullHD, hd720

    var id: String { rawValue }

    var title: String {
        switch self {
        case .uhd4K: return "4K"
        case .fullHD: return "1080p"
        case .hd720: return "720p"
        }
    }

    var width: Int32 {
        switch self {
        case .uhd4K: return 3840
        case .fullHD: return 1920
        case .hd720: return 1280
        }
    }

    var height: Int32 {
        switch self {
        case .uhd4K: return 2160
        case .fullHD: return 1080
        case .hd720: return 720
        }
    }

    var preset: AVCaptureSession.Preset {
        switch self {
        case .uhd4K: return .hd4K3840x2160
        case .fullHD: return .hd1920x1080
        case .hd720: return .hd1280x720
        }
    }
}

/// Frame rates offered in video mode.
enum VideoFrameRate: Int, CaseIterable, Identifiable, Sendable {
    case fps24 = 24, fps30 = 30, fps60 = 60

    var id: Int { rawValue }

    var title: String { "\(rawValue)fps" }

    var value: Double { Double(rawValue) }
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
    /// Shutter sound profile (six signatures).
    @Published var shutterSound: ShutterSoundProfile = .leicaM
    /// Still / Live Photo / video capture.
    @Published private(set) var captureMode: CameraCaptureMode = .photo
    @Published private(set) var livePhotoSupported = false
    @Published private(set) var rawSupported = false
    @Published private(set) var rawEnabled = false
    @Published private(set) var isRecording = false
    @Published private(set) var recordingSeconds = 0
    /// Video recording format: resolution and frame rate.
    @Published private(set) var videoResolution: VideoResolution = .uhd4K
    @Published private(set) var videoFrameRate: VideoFrameRate = .fps60
    /// The custom LUT style overriding the film preview, when set.
    @Published private(set) var selectedStyleID: String?
    /// The OpenDRT direct-digital profile overriding the film preview, when set.
    @Published private(set) var selectedDrtID: String?
    /// Tilt-shift blur strength (0 = off, 0...1).
    @Published private(set) var tiltShift: Double = 0
    /// Exposure compensation in EV, dialled after tapping the viewfinder.
    @Published private(set) var exposureBias: Float = 0
    /// Burst capture: five frames filed straight on the wall.
    @Published private(set) var burstEnabled = false
    /// Finished burst, consumed and cleared by the camera screen.
    @Published var burstShots: [FilmShot]?
    /// Transient status line shown by the camera screen.
    @Published var notice: String?

    /// The first frame of a double exposure, waiting for the second.
    private var pendingExposure: Data?
    /// White balance gains currently applied to the viewfinder and captures.
    private var whiteBalanceGains = SIMD3<Float>(1, 1, 1)
    /// The look cube the viewfinder is currently showing (film preview or a
    /// custom style LUT), kept so live photos, bursts and movies can be baked
    /// with the same look the shooter saw. nil = 无效果 (plain original).
    private var previewCube: [Float16]?
    private var previewCubeSize = FilmLookTable.dimension
    /// The same film response resampled onto a uniform sRGB grid, for the
    /// Core Image bakes (Live Photo stills, bursts, video).
    private var previewCubeSRGB: (data: [Float16], size: Int)?

    private let movieOutput = AVCaptureMovieFileOutput()
    private var movieAttached = false
    private var audioInput: AVCaptureDeviceInput?
    private var audioAttached = false
    private var burstRemaining = 0
    private var burstCollector: [FilmShot] = []
    private static let burstFrames = 5
    private var recordTimer: Task<Void, Never>?
    private var noticeTask: Task<Void, Never>?
    private var livePhotoData: Data?
    private var liveMovieURL: URL?
    private var liveCaptureActive = false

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
        exposureBias = 0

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

        if photoOutput.isLivePhotoCaptureSupported {
            photoOutput.isLivePhotoCaptureEnabled = true
            livePhotoSupported = true
        } else {
            livePhotoSupported = false
        }
        rawSupported = !photoOutput.availableRawPhotoPixelFormatTypes.isEmpty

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
        applyPreviewFrameRate()
        return true
    }

    /// Ask the capture device for its fastest preview cadence, capped at
    /// 60 fps, so the 60 fps viewfinder really receives 60 new frames a
    /// second. The current format decides the ceiling: a format that only
    /// offers 30 fps stays there.
    private func applyPreviewFrameRate() {
        guard captureMode != .video, let device else { return }
        let ranges = device.activeFormat.videoSupportedFrameRateRanges
        guard let range = ranges.max(by: { $0.maxFrameRate < $1.maxFrameRate }),
              range.minFrameRate <= 60.0 else { return }
        let rate = min(60.0, range.maxFrameRate)
        guard rate >= 24 else { return }
        let timescale: Int32 = 600
        let duration = CMTime(value: Int64((Double(timescale) / rate).rounded()),
                              timescale: timescale)
        do {
            try device.lockForConfiguration()
            device.activeVideoMinFrameDuration = duration
            device.activeVideoMaxFrameDuration = duration
            device.unlockForConfiguration()
        } catch {
            // Keeping the format's default cadence is fine.
        }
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
        selectedDrtID = nil
        renderer.setFilmFx(grain: 1, halation: 1, glare: 1)
        guard selectedStyleID == nil else { return }
        guard let stock else {
            previewCube = nil
            previewCubeSRGB = nil
            renderer.updateFilmLUT(cube: nil, size: FilmLookTable.dimension)
            return
        }
        let cube = FilmLookTable.cube(for: stock)
        previewCube = cube
        previewCubeSize = FilmLookTable.dimension
        previewCubeSRGB = (PreviewLUTBaker.srgbGridCube(fromLinearCube: cube,
                                                        size: FilmLookTable.dimension),
                           FilmLookTable.dimension)
        renderer.updateFilmLUT(cube: cube, size: FilmLookTable.dimension)
    }

    /// Replace the viewfinder LUT with a cube baked by the real engine
    /// (`PreviewLUTBaker`), so the preview matches the darkroom's print.
    func setBakedPreview(cube: [Float16], dimension: Int) {
        previewCube = cube
        previewCubeSize = dimension
        previewCubeSRGB = (PreviewLUTBaker.srgbGridCube(fromLinearCube: cube, size: dimension),
                           dimension)
        guard selectedStyleID == nil, selectedDrtID == nil else { return }
        renderer.updateFilmLUT(cube: cube, size: dimension)
    }

    /// The cube the viewfinder is looking through right now: a custom style
    /// wins over the film strip; nil when "无效果" is selected.
    private var lookCube: (data: [Float16], size: Int)? {
        if let styleID = selectedStyleID, let cube = StyleLUTLibrary.shared.halfCubeRGBA(for: styleID) {
            return (cube.data, cube.size)
        }
        if let previewCubeSRGB { return previewCubeSRGB }
        return nil
    }

    /// The full look (white balance + cube + tilt-shift) for baking into
    /// images and movies.
    private func currentMovieLook() -> MovieGrade.Look {
        let cube = lookCube
        return MovieGrade.Look(gains: whiteBalanceGains,
                               cube: cube?.data,
                               cubeSize: cube?.size ?? 17,
                               tilt: tiltShift)
    }

    // MARK: - custom LUT style

    /// Point the viewfinder at one of the 22 custom looks (nil clears the
    /// style cube and returns to the selected film; the screen re-applies its
    /// preview LUT afterwards).
    func setStyleLUT(_ id: String?) {
        selectedStyleID = id
        if id != nil { selectedDrtID = nil }
        guard let id, let cube = StyleLUTLibrary.shared.halfCubeRGBA(for: id) else {
            renderer.updateStyleLUT(cube: nil, size: 17)
            renderer.setFilmFx(grain: 1, halation: 1, glare: 1)
            return
        }
        renderer.updateStyleLUT(cube: cube.data, size: cube.size)
        if !previewLUTEnabled {
            previewLUTEnabled = true
            renderer.setLUTEnabled(true)
        }
    }

    // MARK: - OpenDRT direct-digital look

    /// Point the viewfinder at one of the 33 OpenDRT direct looks (nil clears
    /// it). The profile is baked into a 32³ linear-light cube for the 60 fps
    /// viewfinder and an sRGB cube for stills / bursts / movies; the lens
    /// grain and bloom strengths follow the profile.
    func setOpenDrtLook(_ id: String?) {
        selectedDrtID = id
        guard let id, let profile = OpenDrtEngine.profile(id) else {
            renderer.setFilmFx(grain: 1, halation: 1, glare: 1)
            renderer.updateFilmLUT(cube: nil, size: PreviewLUTBaker.dimension)
            previewCube = nil
            previewCubeSRGB = nil
            return
        }
        selectedStyleID = nil
        renderer.updateStyleLUT(cube: nil, size: 17)
        let cubes = OpenDrtEngine.cubes(for: id)
        previewCube = cubes.linear
        previewCubeSize = OpenDrtEngine.dimension
        previewCubeSRGB = (cubes.srgb, OpenDrtEngine.dimension)
        renderer.updateFilmLUT(cube: cubes.linear, size: OpenDrtEngine.dimension)
        if !previewLUTEnabled {
            previewLUTEnabled = true
            renderer.setLUTEnabled(true)
        }
        let fx = OpenDrtEngine.previewFx(profile)
        renderer.setFilmFx(grain: fx.grain, halation: fx.halation, glare: fx.glare)
    }

    // MARK: - tilt-shift, burst

    /// Cycle tilt-shift: off → 45% → 80% → off.
    func cycleTiltShift() {
        if tiltShift < 0.01 {
            tiltShift = 0.45
        } else if tiltShift < 0.6 {
            tiltShift = 0.8
        } else {
            tiltShift = 0
        }
        renderer.setTiltShift(Float(tiltShift))
        flashNotice(tiltShift < 0.01 ? "移轴虚化已关闭" : "移轴虚化 \(Int((tiltShift * 100).rounded()))%")
    }

    func toggleBurst() {
        burstEnabled.toggle()
        flashNotice(burstEnabled ? "连拍 \(Self.burstFrames) 张已开启" : "连拍已关闭")
    }

    // MARK: - capture modes, shutter sound, RAW

    func cycleShutterSound() {
        let all = ShutterSoundProfile.allCases
        let index = all.firstIndex(of: shutterSound) ?? 0
        shutterSound = all[(index + 1) % all.count]
    }

    func setCaptureMode(_ mode: CameraCaptureMode) {
        guard mode != captureMode, !isCapturing, !isRecording, countdown == 0 else { return }
        if mode == .live {
            // While the 4K video session (movie output attached) is up,
            // AVFoundation reports `isLivePhotoCaptureSupported == false`, so
            // the capability has to be probed with the video session torn
            // down — otherwise 视频 → 实况 was silently refused.
            if captureMode == .video { disableVideoSession() }
            if !photoOutput.isLivePhotoCaptureSupported {
                flashNotice("这台设备不支持实况照片")
                if captureMode == .video { enableVideoSession() }
                return
            }
            captureMode = .live
            return
        }
        captureMode = mode
        if mode == .video {
            enableVideoSession()
        } else {
            disableVideoSession()
        }
    }

    /// Pick the video resolution (4K / 1080p / 720p) in video mode.
    func setVideoResolution(_ resolution: VideoResolution) {
        guard captureMode == .video, !isRecording, !isCapturing else { return }
        guard resolution != videoResolution else { return }
        guard applyVideoFormat(resolution: resolution, frameRate: videoFrameRate) else {
            flashNotice("当前镜头不支持 \(resolution.title) \(videoFrameRate.title)")
            return
        }
        videoResolution = resolution
        flashNotice("视频规格 \(videoResolution.title) \(videoFrameRate.title)")
    }

    /// Pick the frame rate (24 / 30 / 60 fps) in video mode.
    func setVideoFrameRate(_ frameRate: VideoFrameRate) {
        guard captureMode == .video, !isRecording, !isCapturing else { return }
        guard frameRate != videoFrameRate else { return }
        guard applyVideoFormat(resolution: videoResolution, frameRate: frameRate) else {
            flashNotice("当前镜头不支持 \(videoResolution.title) \(frameRate.title)")
            return
        }
        videoFrameRate = frameRate
        flashNotice("视频规格 \(videoResolution.title) \(videoFrameRate.title)")
    }

    func toggleRAW() {
        guard rawSupported else {
            flashNotice("这台设备不支持 RAW 拍摄")
            return
        }
        rawEnabled.toggle()
        flashNotice(rawEnabled ? "RAW（DNG）已开启" : "RAW 已关闭")
    }

    private func enableVideoSession() {
        session.beginConfiguration()
        if photoOutput.isLivePhotoCaptureSupported {
            photoOutput.isLivePhotoCaptureEnabled = false
        }
        if !movieAttached, session.canAddOutput(movieOutput) {
            session.addOutput(movieOutput)
            movieAttached = true
        }
        if !audioAttached,
           AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
           let audio = AVCaptureDevice.default(for: .audio),
           let input = try? AVCaptureDeviceInput(device: audio),
           session.canAddInput(input) {
            session.addInput(input)
            audioInput = input
            audioAttached = true
        }
        session.commitConfiguration()
        configureVideoFormatBestEffort()
        applyConnectionOrientation()
        applyMovieOrientation()
    }

    private func disableVideoSession() {
        if movieOutput.isRecording { movieOutput.stopRecording() }
        session.beginConfiguration()
        if movieAttached {
            session.removeOutput(movieOutput)
            movieAttached = false
        }
        if audioAttached, let audioInput {
            session.removeInput(audioInput)
            self.audioInput = nil
            audioAttached = false
        }
        if session.canSetSessionPreset(.photo) { session.sessionPreset = .photo }
        session.commitConfiguration()
        // Live Photo capture only reports supported again once the movie
        // output is gone and the .photo preset is back — enable it in a
        // second pass so the feature really is live when the switcher checks.
        if photoOutput.isLivePhotoCaptureSupported, !photoOutput.isLivePhotoCaptureEnabled {
            session.beginConfiguration()
            photoOutput.isLivePhotoCaptureEnabled = true
            session.commitConfiguration()
        }
        livePhotoSupported = photoOutput.isLivePhotoCaptureSupported
        if let device {
            try? device.lockForConfiguration()
            device.activeVideoMinFrameDuration = .invalid
            device.activeVideoMaxFrameDuration = .invalid
            device.unlockForConfiguration()
        }
        applyConnectionOrientation()
        applyPreviewFrameRate()
    }

    /// Configure the device and session for one exact video format. Returns
    /// false (leaving the session untouched) when the current lens cannot
    /// shoot that resolution at that frame rate.
    private func applyVideoFormat(resolution: VideoResolution, frameRate: VideoFrameRate) -> Bool {
        guard let device else { return false }
        guard session.canSetSessionPreset(resolution.preset) else { return false }
        let dims = (width: resolution.width, height: resolution.height)
        let fps = frameRate.value
        let candidates = device.formats.filter { format in
            let d = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return d.width == dims.width && d.height == dims.height
        }
        guard !candidates.isEmpty else { return false }
        let format = candidates.first(where: { candidate in
            candidate.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= fps && $0.maxFrameRate >= fps }
        }) ?? candidates.first(where: { candidate in
            candidate.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= fps }
        })
        guard let format else { return false }

        session.beginConfiguration()
        session.sessionPreset = resolution.preset
        session.commitConfiguration()

        do {
            try device.lockForConfiguration()
        } catch {
            return false
        }
        device.activeFormat = format
        let duration = CMTime(value: 1, timescale: CMTimeScale(frameRate.rawValue))
        device.activeVideoMinFrameDuration = duration
        device.activeVideoMaxFrameDuration = duration
        device.unlockForConfiguration()
        return true
    }

    /// Apply the selected video format, or — when the active lens does not
    /// offer it (front camera after a flip, etc.) — the closest supported one
    /// and update the published selection to match.
    private func configureVideoFormatBestEffort() {
        let resolutions: [VideoResolution] = [videoResolution, .uhd4K, .fullHD, .hd720]
        let rates: [VideoFrameRate] = [videoFrameRate, .fps60, .fps30, .fps24]
        var tried = Set<String>()
        for resolution in resolutions {
            for rate in rates {
                let key = "\(resolution.rawValue)-\(rate.rawValue)"
                if !tried.insert(key).inserted { continue }
                if applyVideoFormat(resolution: resolution, frameRate: rate) {
                    videoResolution = resolution
                    videoFrameRate = rate
                    return
                }
            }
        }
        session.beginConfiguration()
        if session.canSetSessionPreset(.high) { session.sessionPreset = .high }
        session.commitConfiguration()
    }

    private func applyMovieOrientation() {
        guard let connection = movieOutput.connection(with: .video) else { return }
        if connection.isVideoRotationAngleSupported(90) {
            connection.videoRotationAngle = 90
        }
        if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = facing == .front
        }
    }

    /// Attach the microphone once the system has granted audio access.
    private func ensureAudioInput() {
        guard !audioAttached,
              AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
              let audio = AVCaptureDevice.default(for: .audio),
              let input = try? AVCaptureDeviceInput(device: audio) else { return }
        session.beginConfiguration()
        if session.canAddInput(input) {
            session.addInput(input)
            audioInput = input
            audioAttached = true
        }
        session.commitConfiguration()
        applyMovieOrientation()
    }

    func toggleRecording() {
        guard captureMode == .video else { return }
        if movieOutput.isRecording {
            movieOutput.stopRecording()
            return
        }
        let audioStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        if audioStatus == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                Task { @MainActor [weak self] in
                    if granted { self?.ensureAudioInput() }
                }
            }
        } else if audioStatus == .authorized {
            ensureAudioInput()
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("OnePhoto-\(UUID().uuidString).mov")
        movieOutput.startRecording(to: url, recordingDelegate: self)
        isRecording = true
        recordingSeconds = 0
        recordTimer?.cancel()
        recordTimer = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                self?.recordingSeconds += 1
            }
        }
        if let sound = shutterSound.soundID { AudioServicesPlaySystemSound(sound) }
    }

    var recordingTimeLabel: String {
        String(format: "%02d:%02d", recordingSeconds / 60, recordingSeconds % 60)
    }

    /// Auto-dismissing status line for the camera screen.
    private func flashNotice(_ text: String) {
        notice = text
        noticeTask?.cancel()
        noticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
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
        guard configured, !isCapturing, !isRecording, countdown == 0 else { return }
        guard configure(position: facing == .back ? .front : .back) else { return }
        applyDefaultZoom()
        // `configure` resets the session to `.photo` and drops the audio
        // input, so a switch made in video mode has to put the video preset,
        // the microphone and the frame rate back before recording resumes.
        if captureMode == .video {
            reapplyVideoSession()
        }
    }

    /// Restore the 4K video configuration after `configure()` switched the
    /// camera while the video mode is active.
    private func reapplyVideoSession() {
        session.beginConfiguration()
        if photoOutput.isLivePhotoCaptureSupported {
            // Live Photo capture and the movie file output do not coexist.
            photoOutput.isLivePhotoCaptureEnabled = false
        }
        // configure() removed every input, audio included.
        audioInput = nil
        audioAttached = false
        if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
           let audio = AVCaptureDevice.default(for: .audio),
           let input = try? AVCaptureDeviceInput(device: audio),
           session.canAddInput(input) {
            session.addInput(input)
            audioInput = input
            audioAttached = true
        }
        session.commitConfiguration()
        configureVideoFormatBestEffort()
        applyConnectionOrientation()
        applyMovieOrientation()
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
        // A new tap re-meters the scene, so the exposure dial returns to 0 EV.
        setExposureBias(0)
    }

    /// The EV range the current camera accepts; the UI dials within ±2 EV.
    var exposureBiasRange: ClosedRange<Float> {
        let lo = max(device?.minExposureTargetBias ?? -2, -2)
        let hi = min(device?.maxExposureTargetBias ?? 2, 2)
        return lo <= hi ? lo...hi : -2...2
    }

    /// Dial exposure compensation (EV) for stills, Live Photos and video alike
    /// — the bias is applied by the capture device itself.
    func setExposureBias(_ value: Float) {
        guard let device else { return }
        let range = exposureBiasRange
        let clamped = min(max(value, range.lowerBound), range.upperBound)
        do {
            try device.lockForConfiguration()
            device.setExposureTargetBias(clamped, completionHandler: nil)
            device.unlockForConfiguration()
            exposureBias = clamped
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
        if captureMode == .video {
            guard isReady, errorMessage == nil, countdown == 0 else { return }
            toggleRecording()
            return
        }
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
        // Shutter signature (TRED's six profiles; silent skips playback).
        if let sound = shutterSound.soundID {
            AudioServicesPlaySystemSound(sound)
        }

        // Burst: five frames in a row, filed straight on the wall.
        if burstEnabled, captureMode == .photo, !rawEnabled {
            isCapturing = true
            burstCollector = []
            burstRemaining = Self.burstFrames
            captureOnePhoto()
            return
        }

        isCapturing = true

        // RAW (DNG) path: filed in the system library and handed to the
        // darkroom so it is developed, not only stored.
        if rawEnabled, captureMode == .photo,
           let rawFormat = photoOutput.availableRawPhotoPixelFormatTypes.first.map({ ($0 as NSNumber).uint32Value }) {
            let settings = AVCapturePhotoSettings(rawPixelFormatType: rawFormat)
            applyFlash(to: settings)
            settings.photoQualityPrioritization = .quality
            photoOutput.capturePhoto(with: settings, delegate: self)
            return
        }

        liveCaptureActive = false
        if captureMode == .live && photoOutput.isLivePhotoCaptureSupported {
            let movieURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("Live-\(UUID().uuidString).mov")
            livePhotoData = nil
            liveMovieURL = nil
            liveCaptureActive = true
            captureOnePhoto(liveMovieURL: movieURL)
            return
        }
        captureOnePhoto()
    }

    private func applyFlash(to settings: AVCapturePhotoSettings) {
        guard hasFlash else { return }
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

    private func captureOnePhoto(liveMovieURL: URL? = nil) {
        let settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
        if liveMovieURL != nil {
            // Live Photos cannot be taken with the flash, and the .balanced
            // prioritisation keeps the movie attached; a flash or .quality
            // request makes AVFoundation drop the paired movie.
            settings.photoQualityPrioritization = .balanced
        } else {
            applyFlash(to: settings)
            settings.photoQualityPrioritization = .quality
        }
        if let liveMovieURL {
            settings.livePhotoMovieFileURL = liveMovieURL
        }
        photoOutput.capturePhoto(with: settings, delegate: self)
    }

    // MARK: - Live Photo pairing

    private func handleLivePhoto(data: Data) {
        livePhotoData = data
        finishLivePhotoIfReady()
    }

    private func finishLivePhotoIfReady(forceFail: Bool = false) {
        guard liveCaptureActive else { return }
        if forceFail {
            liveCaptureActive = false
            livePhotoData = nil
            liveMovieURL = nil
            isCapturing = false
            flashNotice("实况照片拍摄失败")
            return
        }
        guard let photo = livePhotoData, let movie = liveMovieURL else { return }
        liveCaptureActive = false
        livePhotoData = nil
        liveMovieURL = nil
        isCapturing = false
        // Snapshot the look now; the bake runs concurrently with the movie
        // grade below, both off the main actor.
        let look = currentMovieLook()
        let bake = currentStillBake
        flashNotice("正在保存实况…")
        Task { @MainActor [weak self] in
            guard let self else { return }
            // The paired movie is graded with the same look, but its camera
            // metadata (asset identifier + still-image-time track) has to
            // survive, so `MovieGrade` copies those tracks across. If grading
            // is skipped or fails the original movie is filed, keeping the
            // Live Photo valid.
            async let stillData: Data = Task.detached(priority: .userInitiated) {
                Self.bakedLookStill(photo, bake: bake)
            }.value
            async let gradedURL: URL? = MovieGrade.grade(source: movie, look: look)
            let still = await stillData
            let video = (await gradedURL) ?? movie
            do {
                try await PhotoLibrary.saveLivePhoto(photo: still, video: video)
                self.flashNotice("实况照片已保存到相册")
            } catch {
                self.flashNotice("实况保存失败：\(error.localizedDescription)")
            }
        }
    }

    /// Immutable snapshot of the viewfinder look for the still bake.
    private struct StillBake: Sendable {
        var gains: SIMD3<Float>
        var tilt: Double
        var cubeData: [Float16]?
        var cubeSize: Int
    }

    private var currentStillBake: StillBake {
        let cube = lookCube
        return StillBake(gains: whiteBalanceGains,
                         tilt: tiltShift,
                         cubeData: cube?.data,
                         cubeSize: cube?.size ?? 17)
    }

    fileprivate func finishRecording(url: URL, errorMessage: String?) {
        isRecording = false
        recordTimer?.cancel()
        recordTimer = nil
        if let errorMessage {
            flashNotice("录像失败：\(errorMessage)")
            return
        }
        flashNotice("正在保存视频…")
        Task { @MainActor [weak self] in
            guard let self else { return }
            // Bake the viewfinder look (white balance, film / style cube,
            // tilt-shift) into the clip before it goes to the library, so the
            // recorded movie matches what was on screen while recording.
            var target = url
            let look = self.currentMovieLook()
            if !look.isIdentity, let graded = await MovieGrade.gradeVideo(source: url, look: look) {
                target = graded
            }
            do {
                try await PhotoLibrary.saveVideo(at: target)
                self.flashNotice("视频已保存到相册")
            } catch {
                self.flashNotice("视频保存失败：\(error.localizedDescription)")
            }
        }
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
                self?.burstRemaining = 0
                self?.burstCollector = []
                self?.isCapturing = false
                self?.liveCaptureActive = false
                self?.errorMessage = "拍摄失败：\(message)"
            }
            return
        }
        if photo.isRawPhoto {
            let raw = photo.fileDataRepresentation()
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isCapturing = false
                guard let raw else {
                    self.flashNotice("RAW 拍摄失败")
                    return
                }
                do {
                    try await PhotoLibrary.saveData(raw, uti: "com.adobe.raw-image")
                } catch {
                    self.flashNotice("RAW 保存到相册失败：\(error.localizedDescription)")
                }
                // Hand the DNG to the darkroom so it is developed, not only filed.
                // `UTType.dng` itself is iOS 18+, so resolve the raw type by identifier.
                let rawType = UTType("com.adobe.raw-image") ?? .data
                self.shot = FilmShot(data: raw, styleID: self.selectedStyleID,
                                     drtID: self.selectedDrtID,
                                     grade: self.currentStillGrade(), typeHint: rawType)
            }
            return
        }
        guard let data = photo.fileDataRepresentation() else {
            Task { @MainActor [weak self] in
                self?.burstRemaining = 0
                self?.burstCollector = []
                self?.isCapturing = false
                self?.errorMessage = "拍摄失败：没有照片数据"
            }
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            if self.liveCaptureActive {
                // Live Photo saves straight to Photos, so the look is baked in
                // — without throwing away the MakerApple asset identifier
                // that pairs the still with its movie. The bake itself runs
                // in `finishLivePhotoIfReady`, concurrently with the movie
                // grade and off the main actor.
                self.handleLivePhoto(data: data)
                return
            }
            // Burst frames are filed without the editor, so the look is baked.
            if self.burstRemaining > 0 {
                let frame = FilmShot(data: Self.bakedLookStill(data, bake: self.currentStillBake))
                self.burstCollector.append(frame)
                self.burstRemaining -= 1
                if self.burstRemaining > 0 {
                    self.captureOnePhoto()
                } else {
                    self.burstShots = self.burstCollector
                    self.burstCollector = []
                    self.isCapturing = false
                }
                return
            }
            // A single frame is handed to the darkroom as the upright
            // original with the whole camera look attached as a recipe
            // (style, white balance, tilt-shift), so the darkroom develops and
            // grades it in the same order the viewfinder showed and every
            // control stays adjustable afterwards.
            let processed = Self.uprightJPEG(from: data)
            let grade = self.currentStillGrade()
            self.isCapturing = false
            if self.doubleExposureEnabled {
                if let first = self.pendingExposure {
                    let blended = Self.blend(first: first, second: processed,
                                             mode: self.doubleExposureMode)
                    self.pendingExposure = nil
                    self.pendingExposureImage = nil
                    self.shot = FilmShot(data: blended ?? processed,
                                         styleID: self.selectedStyleID,
                                         drtID: self.selectedDrtID,
                                         grade: grade,
                                         typeHint: .jpeg)
                } else {
                    self.pendingExposure = processed
                    self.pendingExposureImage = UIImage(data: processed)
                }
            } else {
                self.shot = FilmShot(data: processed,
                                     styleID: self.selectedStyleID,
                                     drtID: self.selectedDrtID,
                                     grade: grade,
                                     typeHint: .jpeg)
            }
        }
    }

    /// The pixel look the camera currently shows, as a darkroom recipe:
    /// white balance and tilt-shift sit in `GradeRecipe`, and the style (if
    /// any) rides along so the darkroom applies it on the developed print.
    private func currentStillGrade() -> GradeRecipe {
        var grade = GradeRecipe.identity
        if let styleID = selectedStyleID {
            grade.styleID = styleID
        }
        if abs(kelvin - 6500) > 0.5 {
            grade.kelvin = kelvin
        }
        if abs(tintTone) > 0.5 {
            grade.tint = tintTone
        }
        if tiltShift > 0.001 {
            grade.tiltShift = tiltShift
        }
        return grade
    }

    /// Bake the current viewfinder look (white balance → tilt-shift → film /
    /// style cube) into a captured JPEG destined for the system library
    /// (Live Photos, burst frames) while **keeping the photo's metadata** —
    /// Live Photos are paired with their movie through the MakerApple asset
    /// identifier carried in the JPEG properties; a plain re-encode would
    /// strip it and the pair would stop being a Live Photo.
    ///
    /// `nonisolated` so the Live Photo path can run it on a background task,
    /// side by side with the movie grade.
    nonisolated private static func bakedLookStill(_ data: Data, bake: StillBake) -> Data {
        let gains = bake.gains
        let wbActive = abs(gains.x - 1) > 0.001 || abs(gains.y - 1) > 0.001 || abs(gains.z - 1) > 0.001
        let tilt = bake.tilt
        guard wbActive || tilt > 0.001 || bake.cubeData != nil else { return data }
        guard let ci = CIImage(data: data, options: [.applyOrientationProperty: true]) else { return data }
        var image = ci
        if wbActive, let filter = CIFilter(name: "CIColorMatrix") {
            filter.setValue(image, forKey: kCIInputImageKey)
            filter.setValue(CIVector(x: CGFloat(gains.x), y: 0, z: 0, w: 0), forKey: "inputRVector")
            filter.setValue(CIVector(x: 0, y: CGFloat(gains.y), z: 0, w: 0), forKey: "inputGVector")
            filter.setValue(CIVector(x: 0, y: 0, z: CGFloat(gains.z), w: 0), forKey: "inputBVector")
            filter.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputAVector")
            if let out = filter.outputImage { image = out }
        }
        if tilt > 0.001 {
            image = PostGrade.tiltShift(image, strength: tilt)
        }
        if let cube = bake.cubeData,
           let cubeData = rgbaCubeData(cube, size: bake.cubeSize),
           let filter = CIFilter(name: "CIColorCube") {
            filter.setValue(image, forKey: kCIInputImageKey)
            filter.setValue(bake.cubeSize, forKey: "inputCubeDimension")
            filter.setValue(cubeData, forKey: "inputCubeData")
            if let out = filter.outputImage { image = out }
        }
        guard let cg = PostGrade.context.createCGImage(image, from: image.extent) else { return data }
        return jpegged(cg, like: data) ?? data
    }

    /// Half-float RGBA cube → the float32 RGBA data `CIColorCube` expects.
    nonisolated static func rgbaCubeData(_ half: [Float16], size: Int) -> Data? {
        let count = size * size * size * 4
        guard size > 0, half.count >= count else { return nil }
        var rgba = [Float32](repeating: 1, count: count)
        for i in 0..<count { rgba[i] = Float32(half[i]) }
        return rgba.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    /// Re-encode a rendered image as JPEG while copying the source's metadata
    /// dictionary (EXIF, TIFF, MakerApple…), so identifiers survive.
    nonisolated private static func jpegged(_ image: CGImage, like source: Data) -> Data? {
        guard let src = CGImageSourceCreateWithData(source as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else {
            return UIImage(cgImage: image).jpegData(compressionQuality: 0.95)
        }
        var out = props
        out[kCGImagePropertyOrientation] = 1
        let buffer = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(buffer as CFMutableData,
                                                          UTType.jpeg.identifier as CFString, 1, nil) else {
            return UIImage(cgImage: image).jpegData(compressionQuality: 0.95)
        }
        CGImageDestinationAddImage(dest, image, out as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            return UIImage(cgImage: image).jpegData(compressionQuality: 0.95)
        }
        return buffer as Data
    }

    private static func applyingTiltShift(_ data: Data, strength: Double) -> Data {
        guard let image = CIImage(data: data) else { return data }
        let tilted = PostGrade.tiltShift(image, strength: strength)
        guard let cg = PostGrade.context.createCGImage(tilted, from: image.extent) else { return data }
        return UIImage(cgImage: cg).jpegData(compressionQuality: 0.95) ?? data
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

// MARK: - Live Photo movie pairing

extension FilmCameraController {
    nonisolated func photoOutput(_ output: AVCapturePhotoOutput,
                                 didFinishProcessingLivePhotoToMovieFileAt outputFileURL: URL,
                                 duration: CMTime,
                                 photoDisplayTime: CMTime,
                                 resolvedSettings: AVCaptureResolvedPhotoSettings,
                                 error: Error?) {
        let failed = error != nil
        Task { @MainActor [weak self] in
            guard let self else { return }
            if failed {
                self.liveMovieURL = nil
                self.finishLivePhotoIfReady(forceFail: true)
            } else {
                self.liveMovieURL = outputFileURL
                self.finishLivePhotoIfReady()
            }
        }
    }
}

// MARK: - 4K video recording

extension FilmCameraController: AVCaptureFileOutputRecordingDelegate {
    nonisolated func fileOutput(_ output: AVCaptureFileOutput,
                                didFinishRecordingTo outputFileURL: URL,
                                from connections: [AVCaptureConnection],
                                error: Error?) {
        let message = error?.localizedDescription
        Task { @MainActor [weak self] in
            self?.finishRecording(url: outputFileURL, errorMessage: message)
        }
    }
}
