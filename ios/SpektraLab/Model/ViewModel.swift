//  ViewModel.swift — the app's state, and the loop that drives the engine.
//
//  One `ObservableObject` holds the whole app: the frame, the stocks, the
//  parameters, the rendered texture, and the errors. SwiftUI reads it; the
//  engine is driven from it.
//
//  **The render loop is the interesting part.** A slider drag must not queue
//  a hundred renders: the engine would work through them all after the finger
//  is already up, and the user would watch the preview lag behind their own
//  hand. So a change marks the render *stale*, and a render runs only when
//  the user stops moving — with one render in flight at a time, and a newer
//  request replacing an older one rather than queueing behind it.

import Foundation
import SwiftUI
import Metal
import Photos
import PhotosUI
import UIKit
import UniformTypeIdentifiers
import ImageIO

@MainActor
final class ViewModel: ObservableObject {

    // MARK: - what the app shows

    /// The app's state.
    ///
    /// Named `AppState` rather than `State`: inside a SwiftUI view, `State`
    /// is SwiftUI's own property-wrapper type, and a nested type of the same
    /// name makes every `.failed` in the file ambiguous -- the compiler
    /// resolves it to some other `State` in scope and reports a type error
    /// about a gesture phase, which is nowhere near the problem.
    enum AppState: Equatable {
        case empty
        case importing
        case rendering
        case ready
        case failed(String)
    }

    @Published private(set) var state: AppState = .empty
    @Published private(set) var statusText = ""
    @Published private(set) var renderedTexture: MTLTexture?

    /// What identifies the current render.
    ///
    /// The engine gives every render a progress id, and it is a new string
    /// each time -- so it is what tells SwiftUI that the picture changed.
    /// The texture itself cannot: `MTLTexture` is not `Hashable`, and its
    /// `hashValue` does not exist.
    @Published private(set) var renderIdentity: String = ""
    @Published private(set) var lastRenderMs: Double = 0
    @Published private(set) var sourceSize: CGSize = .zero

    /// The parameters, as the sliders hold them.
    @Published var params: [String: Double] = [:]
    /// The chosen film and paper.
    @Published var filmStock: String = StockCatalog.defaultFilm
    @Published var printStock: String = StockCatalog.defaultPaper

    /// The film's physical edge. These are engine parameters, not a drawn
    /// border: the rebate, holes and edge print are developed on the negative.
    @Published private(set) var filmBorderEnabled = false
    @Published private(set) var overscanFormat = FilmGateCatalog.automaticID
    @Published private(set) var stripOrientation: FilmStripOrientation = .automatic

    /// The camera's date back, printed through the film base.
    @Published private(set) var dateBackEnabled = false
    @Published private(set) var dateBackStyle: DateBackStyle = .lcd
    @Published private(set) var dateBackPlacement: DateBackPlacement = .frame
    @Published private(set) var dateBackCorner: DateBackCorner = .br
    @Published private(set) var dateStampDate = Date()
    @Published private(set) var shootingDataText = "1/125  F2.8  ISO 400  50mm"

    /// The post-process frame style (TRED's 13 rebate looks) and its two
    /// companions: the gallery white frame and the EXIF plaque under it.
    @Published private(set) var filmRebateStyle: FilmRebateStyle = .off
    @Published private(set) var galleryWhiteBorder = false
    @Published private(set) var exifPlaqueEnabled = false

    /// The finishing grade outside the engine: style LUT, white balance,
    /// crop/rotate, tilt-shift, HSL mixer and tone curve.
    @Published private(set) var styleID: String?
    @Published private(set) var kelvin: Double = 6500
    @Published private(set) var tintTone: Double = 0
    @Published private(set) var cropAspectPreset: CropAspectPreset = .original
    @Published private(set) var quarterTurns: Int = 0
    @Published private(set) var flipH = false
    @Published private(set) var flipV = false
    @Published private(set) var tiltShift: Double = 0
    @Published private(set) var hsl: [String: Double] = [:]
    @Published private(set) var curve: [Double] = ToneCurve.neutral
    @Published private(set) var histogram: PostGrade.Histogram = .empty

    /// The catalogue, read at launch.
    @Published private(set) var catalog = StockCatalog(films: [], papers: [], slides: [])

    // MARK: - the photo wall

    /// Every imported photograph, newest first. The originals and thumbnails
    /// live on disk; this array is the UI's index into them.
    @Published private(set) var library: [LibraryPhoto] = []
    /// Non-nil while the wall is showing and a photograph should be open in
    /// the editor. `ContentView` switches the whole screen on this.
    @Published private(set) var editingPhotoID: UUID?
    /// A modal, wall-level operation: importing, opening, or applying a recipe
    /// across a selection. It is separate from `state`, which belongs to the
    /// editor's engine session.
    @Published private(set) var libraryBusy: String?
    @Published private(set) var libraryMessage: String?
    /// The last copied look. Kept in UserDefaults as well as memory, so
    /// closing the app does not lose a recipe the person just copied.
    @Published private(set) var clipboardRecipe: PhotoRecipe?
    /// The photograph the clipboard recipe came from. It is deliberately not a
    /// valid paste target: a recipe is copied *from* this frame, not back onto
    /// it, and the wall dims it while the recipe is on the clipboard.
    @Published private(set) var recipeSourcePhotoID: UUID?

    var editingPhoto: LibraryPhoto? {
        guard let id = editingPhotoID else { return nil }
        return library.first { $0.id == id }
    }

    /// The stocks, in the order the scrolling strip shows them.
    var films: [Stock] { catalog.films + catalog.slides }
    var papers: [Stock] { catalog.papers }

    var isNoEffect: Bool { filmStock == StockCatalog.noEffectID }

    var currentFilmName: String {
        if filmStock == StockCatalog.noEffectID { return StockCatalog.noEffectStock.name }
        return films.first { $0.id == filmStock }?.name ?? filmStock
    }

    var currentPaperName: String {
        if filmStock == StockCatalog.noEffectID { return "原始照片" }
        return papers.first { $0.id == printStock }?.name ?? printStock
    }

    var selectedGate: FilmGate {
        FilmGateCatalog.resolve(selection: overscanFormat, imageAspect: naturalAspect)
    }

    /// The crop shape handed to the engine. The engine reads the strip's
    /// direction from this shape, so changing it here changes the real
    /// perforations and rebate, not just the SwiftUI frame.
    var filmCropAspect: CGFloat {
        stripOrientation.targetAspect(for: selectedGate, sourceAspect: naturalAspect)
    }

    var gateDisplayName: String {
        overscanFormat == FilmGateCatalog.automaticID
            ? "自动 · \(selectedGate.title)"
            : selectedGate.title
    }

    var filmEdgeDisplayName: String {
        guard filmBorderEnabled else { return "关闭" }
        return stripOrientation == .automatic
            ? gateDisplayName
            : "\(gateDisplayName) · \(stripOrientation.title)"
    }

    var stripOrientationAvailable: Bool { !selectedGate.isSquare }

    var dateBackAvailable: Bool { selectedGate.supportsDateBack }

    var dateStampText: String {
        let parts = Calendar(identifier: .gregorian).dateComponents(
            [.year, .month, .day], from: dateStampDate)
        return String(format: "'%02d %02d %02d",
                      (parts.year ?? 2000) % 100,
                      parts.month ?? 1,
                      parts.day ?? 1)
    }

    /// A rebate date needs the film edge around the gate. Without it the
    /// engine prints the date in the picture instead.
    var effectiveDateBackPlacement: DateBackPlacement {
        filmBorderEnabled ? dateBackPlacement : .frame
    }

    /// Enough state to diagnose an engine failure without a debugger.
    var diagnostics: String {
        let root = engine?.resources.path ?? SpektraEngine.defaultResources().path
        return [
            "state: \(state)",
            "profiles: \(catalog.films.count) films / \(catalog.slides.count) slides / \(catalog.papers.count) papers",
            "resources: \(root)",
            "engine: \(engine == nil ? "not started" : "ready")",
            "film edge: \(filmBorderEnabled ? "on" : "off") · \(gateDisplayName) · \(stripOrientation.detail) · crop \(String(format: "%.4f", filmCropAspect))",
            "status: \(statusText)"
        ].joined(separator: "\n")
    }

    /// The picked photo, kept so it can be re-decoded at full size for export.
    private var pickedItem: PhotosPickerItem?
    private var originalTypeHint: UTType?
    /// Whether the open source is a camera RAW (DNG/NEF/ARW…) rather than a
    /// camera-processed JPEG/HEIC. Only RAW keeps the engine's meter.
    private var sourceIsRAW: Bool {
        if let typeHint = originalTypeHint, typeHint.conforms(to: .rawImage) { return true }
        guard let data = originalData,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        return ImageDecoder.isRAW(source: source, typeHint: originalTypeHint)
    }
    /// Original bytes for the full-resolution export; a preview-only
    /// transferable must never replace them.
    private var originalData: Data?

    /// The decoded frame in the engine's input space.
    private var frame: DecodedFrame?
    /// The photograph's own long/short ratio, before a film gate crops it.
    private var naturalAspect: CGFloat = 3.0 / 2.0
    /// Gate and orientation changes re-decode the photograph. Coalesce them so
    /// a slow, older decode can never finish last and restore the previous
    /// direction after the user has picked a new one.
    private var effectReloadNeeded = false
    private var effectReloadRunning = false
    private var sourceGeneration = 0

    // MARK: - the engine

    private var engine: SpektraEngine?
    /// The canvas renderer. The view needs it to draw the texture.
    private(set) var renderer: CanvasRenderer? = nil
    private var device: MTLDevice?

    /// The render loop's state.
    private var renderTask: Task<Void, Never>?
    private var renderInFlight = false
    private var needsRender = false
    private var paramsDirty = false
    /// Preview texture for the "无效果" choice, bypassing the engine.
    private var noEffectTexture: MTLTexture?
    /// Viewfinder cubes baked by the real engine, keyed by film and paper.
    private var previewLUTCache: [String: [Float16]] = [:]
    /// The recipe the editor opened with. `closeEditor` compares against it so
    /// merely viewing a photo does not mark it as edited.
    private var editingBaseRecipe: PhotoRecipe?

    // MARK: - life cycle

    init() {
        guard let device = MTLCreateSystemDefaultDevice() else {
            state = .failed("这台设备没有可用的 Metal 设备")
            return
        }
        self.device = device

        // The catalogue and the defaults, before the engine: a stock list that
        // depends on the engine's resources is a stock list that is empty when
        // the resources are missing, and an empty list is harder to diagnose
        // than an error.
        let resources = SpektraEngine.defaultResources()
        catalog = StockCatalog.load(resources: resources)
        loadLibrary()
        loadClipboardRecipe()

        for control in ParamCatalog.all {
            params[control.key] = control.defaultValue
        }

        do {
            let engine = try SpektraEngine(device: device, resources: resources)
            self.engine = engine
            self.renderer = CanvasRenderer(device: device)
            state = .empty
            statusText = "就绪 · \(catalog.films.count) 款胶片 · \(catalog.papers.count) 款相纸"
        } catch {
            // The CI build does not ship the resource archive inside the .app:
            // a 15 MB payload makes the side-loading installer fail when it
            // copies the unpacked IPA to its fixed `App.app`, and it reports
            // only "Failed to get bundle ID". The six-entry test bundle
            // installed fine, so the archive is fetched here once instead.
            state = .importing
            statusText = "首次启动：正在准备引擎资源…"
            Task { @MainActor in
                await self.prepareResourcesAndStart(device: device)
            }
        }
    }

    /// First-launch path: download the resources, unpack them, start the
    /// engine. Every launch after that finds the unpacked copy in Caches and
    /// never reaches the network.
    private func prepareResourcesAndStart(device: MTLDevice) async {
        do {
            let resources = try await SpektraEngine.fetchResourcesRemotely()
            catalog = StockCatalog.load(resources: resources)
            let engine = try SpektraEngine(device: device, resources: resources)
            self.engine = engine
            self.renderer = CanvasRenderer(device: device)
            state = .empty
            statusText = "就绪 · \(catalog.films.count) 款胶片 · \(catalog.papers.count) 款相纸"
        } catch {
            state = .failed(error.localizedDescription)
            statusText = "资源准备失败"
        }
    }

    /// Puts the previous run's crash on screen, so it does not take another
    /// cycle of "it just closes" to find out what happened.
    private func reportPreviousCrash() {
        guard let crash = CrashLog.take() else { return }
        state = .failed("上次异常退出：\(crash)")
        statusText = "上次异常退出 · \(crash)"
        // Send the note to the server as a diagnostic row, the way the
        // Android build files its crash trail, so "it just closes" leaves a
        // trace outside the phone.
        DebugSink.note("crash", crash)
        let body = "One Photo iOS \(OwnServer.versionText)\n"
            + "device=\(DeviceReport.machineModel()) · \(UIDevice.current.systemName) \(UIDevice.current.systemVersion)\n"
            + "ref=\(DebugSink.ref)\n\(crash)"
        Task.detached {
            _ = await DebugSink.send(tag: "crash", name: "crash.txt", body: body)
        }
    }

    // MARK: - importing

    /// Load original bytes, preferring a RAW representation when the picker
    /// exposes one. Plain `Data.self` is re-encoded by Photos for RAW assets.
    private static func loadData(from item: PhotosPickerItem) async throws -> Data {
        if let raw = try? await item.loadTransferable(type: PickedImageData.self)?.data,
           !raw.isEmpty {
            return raw
        }
        return try await item.loadTransferable(type: Data.self) ?? Data()
    }

    /// Import several photographs from Photos. Importing only fills the wall;
    /// it does not steal the screen by opening the first one.
    func importPickedItems(_ items: [PhotosPickerItem]) async {
        guard !items.isEmpty else { return }
        libraryBusy = "正在导入 0/\(items.count)"
        var imported = 0
        var failed = 0
        for (index, item) in items.enumerated() {
            libraryBusy = "正在导入 \(index + 1)/\(items.count)"
            do {
                let data = try await Self.loadData(from: item)
                guard !data.isEmpty else { throw DecodeError.unreadable("照片没有返回数据") }
                let hint = item.supportedContentTypes.first { $0.conforms(to: .rawImage) }
                    ?? item.supportedContentTypes.first
                    ?? ImageDecoder.inferredRAWTypeHint(for: data)
                let name = String(format: "照片 %02d", library.count + 1)
                try await addPhoto(data: data, name: name, typeHint: hint)
                imported += 1
            } catch {
                failed += 1
            }
            await Task.yield()
        }
        libraryBusy = nil
        libraryMessage = failed == 0
            ? "已导入 \(imported) 张照片"
            : "已导入 \(imported) 张，\(failed) 张无法读取"
    }

    /// Import one or more files, including the RAW containers Photos may only
    /// expose as a rendered preview.
    func importFiles(from urls: [URL]) async {
        guard !urls.isEmpty else { return }
        libraryBusy = "正在导入 0/\(urls.count)"
        var imported = 0
        var failed = 0
        for (index, url) in urls.enumerated() {
            libraryBusy = "正在导入 \(index + 1)/\(urls.count)"
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url, options: [.mappedIfSafe])
                guard !data.isEmpty else { throw DecodeError.unreadable("文件为空") }
                let hint = UTType(filenameExtension: url.pathExtension)
                try await addPhoto(data: data,
                                   name: url.deletingPathExtension().lastPathComponent,
                                   typeHint: hint)
                imported += 1
            } catch {
                failed += 1
            }
            await Task.yield()
        }
        libraryBusy = nil
        libraryMessage = failed == 0
            ? "已导入 \(imported) 张照片"
            : "已导入 \(imported) 张，\(failed) 张无法读取"
    }

    /// Single-file compatibility entry point for the DEBUG probe.
    func importFile(from url: URL) async {
        await importFiles(from: [url])
    }

    /// File a camera capture and go straight back to the editor (the wash),
    /// with the film picked in the camera as the default. The editor's first
    /// render is the only development pass for the shot.
    ///
    /// `grade` carries the rest of the camera look (white balance, tilt-shift,
    /// style) as a recipe so it is applied after the engine's print in the
    /// darkroom's own order, and stays editable instead of being baked in.
    func importCapturedPhoto(data: Data, filmStock stock: String,
                             styleID: String? = nil,
                             typeHint: UTType? = .jpeg,
                             grade: GradeRecipe? = nil,
                             openEditor: Bool = true) async {
        guard libraryBusy == nil else { return }
        guard engine != nil else {
            libraryMessage = "引擎还在准备，请稍后再试"
            return
        }
        guard !data.isEmpty else { return }
        libraryBusy = "正在保存拍摄的照片…"
        do {
            let name = String(format: "拍摄 %02d", library.count + 1)
            let id = try await addPhoto(data: data, name: name, typeHint: typeHint)
            if let index = library.firstIndex(where: { $0.id == id }) {
                library[index].recipe.filmStock = stock
                if let paired = StockCatalog.pairedPaper(forFilm: stock,
                                                         in: engine?.resources ?? SpektraEngine.defaultResources()) {
                    library[index].recipe.printStock = paired
                }
                if let grade {
                    var applied = grade
                    if applied.styleID == nil { applied.styleID = styleID }
                    library[index].recipe.grade = applied
                } else if let styleID {
                    library[index].recipe.grade = Self.styleGrade(styleID)
                }
                library[index].isEdited = true
            }
            saveLibraryManifest()
            libraryBusy = nil
            if openEditor {
                await openLibraryPhoto(id)
            } else if let recipe = library.first(where: { $0.id == id })?.recipe {
                // The camera stays on the viewfinder, so the wall thumbnail
                // still needs the film look rendered into it.
                await refreshThumbnail(for: id, recipe: recipe)
            }
        } catch {
            libraryBusy = nil
            libraryMessage = "拍摄的照片保存失败：\(error.localizedDescription)"
        }
    }

    /// A grade carrying just a style LUT (used for camera captures that hand
    /// the look to the darkroom instead of baking it).
    private static func styleGrade(_ styleID: String) -> GradeRecipe {
        var g = GradeRecipe.identity
        g.styleID = styleID
        return g
    }

    /// Burst frames: filed on the wall straight away, no editor takeover.
    func importBurstPhotos(_ items: [Data], filmStock stock: String, styleID: String?) async {
        guard !items.isEmpty else { return }
        guard engine != nil else {
            libraryMessage = "引擎还在准备，请稍后再试"
            return
        }
        libraryBusy = "正在保存连拍 0/\(items.count)"
        var saved = 0
        for (offset, data) in items.enumerated() {
            libraryBusy = "正在保存连拍 \(offset + 1)/\(items.count)"
            do {
                let name = String(format: "连拍 %02d", library.count + 1)
                let id = try await addPhoto(data: data, name: name, typeHint: .jpeg)
                if let index = library.firstIndex(where: { $0.id == id }) {
                    library[index].recipe.filmStock = stock
                    if let paired = StockCatalog.pairedPaper(forFilm: stock,
                                                             in: engine?.resources ?? SpektraEngine.defaultResources()) {
                        library[index].recipe.printStock = paired
                    }
                    if let styleID {
                        library[index].recipe.grade = Self.styleGrade(styleID)
                    }
                    library[index].isEdited = true
                }
                saved += 1
            } catch {
                // Skip a frame that failed to file.
            }
            await Task.yield()
        }
        saveLibraryManifest()
        libraryBusy = nil
        libraryMessage = "已保存 \(saved) 张连拍"
    }

    /// The viewfinder's film response, baked by the real engine.
    ///
    /// `PreviewLUTBaker` lays out a 17³ colour cube as a patch chart and
    /// develops it through the same open → solve → render path a photograph
    /// takes, with this film and the paper `importCapturedPhoto` pairs with
    /// it — so the viewfinder shows the engine's own film-and-paper tones, not
    /// an approximation. Grain, halation and glare are switched off for the
    /// bake so the patch centres stay clean: a 3D LUT maps single-pixel
    /// colours only. Results are cached in memory and in Caches, keyed by
    /// film and paper. Returns nil when the engine is unavailable or refuses
    /// the stock; the camera then keeps its analytic fallback table.
    func bakedPreviewLUT(for stock: Stock) async -> [Float16]? {
        guard stock.id != StockCatalog.noEffectID else { return nil }
        let resources = engine?.resources ?? SpektraEngine.defaultResources()
        let paper = StockCatalog.pairedPaper(forFilm: stock.id, in: resources)
            ?? StockCatalog.defaultPaper
        let key = "\(stock.id)|\(paper)"
        if let cached = previewLUTCache[key] { return cached }
        if let disk = PreviewLUTBaker.loadCachedCube(film: stock.id, paper: paper) {
            previewLUTCache[key] = disk
            return disk
        }
        guard let engine else { return nil }
        do {
            let cube = try await engine.perform { () -> [Float16]? in
                let chart = PreviewLUTBaker.chartPixels()
                var delta = ParamDefaults.delta(film: stock.id, paper: paper)
                // TRED's open delta does not switch on product_defaults: the
                // enlarger keeps its mid-grey compensation so the print is
                // exposed like the reference app instead of running hot.
                delta[FilmParam.grainActive.key] = .bool(false)
                delta[FilmParam.halationActive.key] = .bool(false)
                delta[FilmParam.glareActive.key] = .bool(false)
                delta["overscan_active"] = .bool(false)
                delta["date_imprint_active"] = .bool(false)
                _ = try chart.data.withUnsafeBufferPointer { buffer in
                    guard let base = buffer.baseAddress else {
                        throw EngineError.failed(status: -1, message: "色卡为空")
                    }
                    return try engine.open(pixels: EnginePixels(data: base,
                                                               width: chart.width,
                                                               height: chart.height),
                                           params: delta)
                }
                try engine.solve(target: "both")
                let bitmap = try engine.renderBitmap(tier: "live", reprint: false)
                return PreviewLUTBaker.extractCube(from: bitmap.cgImage)
            }
            guard let cube else { return nil }
            previewLUTCache[key] = cube
            PreviewLUTBaker.storeCachedCube(cube, film: stock.id, paper: paper)
            return cube
        } catch {
            return nil
        }
    }

    /// Put the bytes on disk, make the wall's thumbnail, and append the photo.
    @discardableResult
    private func addPhoto(data: Data, name: String, typeHint: UTType?) async throws -> UUID {
        let root = libraryRoot
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let id = UUID()
        let ext = typeHint?.preferredFilenameExtension ?? "img"
        let fileName = "\(id.uuidString).\(ext)"
        let originalURL = root.appendingPathComponent(fileName)
        try data.write(to: originalURL, options: .atomic)

        let made = LibraryThumbnail.from(data: data)
        let thumbnail = made?.0 ?? LibraryThumbnail.placeholder()
        let width = made?.1 ?? thumbnail.cgImage?.width ?? 0
        let height = made?.2 ?? thumbnail.cgImage?.height ?? 0
        try LibraryThumbnail.saveJPEG(thumbnail, to: thumbnailURL(for: id))

        let photo = LibraryPhoto(id: id,
                                 name: name,
                                 fileName: fileName,
                                 typeIdentifier: typeHint?.identifier,
                                 pixelWidth: width,
                                 pixelHeight: height,
                                 sourceAspect: Double(thumbnail.size.width / max(thumbnail.size.height, 1)),
                                 createdAt: Date(),
                                 recipe: PhotoRecipe.standard,
                                 isEdited: false,
                                 thumbnail: thumbnail)
        library.insert(photo, at: 0)
        saveLibraryManifest()
        return id
    }

    /// Decode and open one photograph in the editor's engine session. This is
    /// the old import path minus the library write: the photo already exists
    /// on the wall.
    private func loadPhoto(data: Data, typeHint: UTType?, name: String) async throws {
        sourceGeneration &+= 1
        effectReloadNeeded = false
        noEffectTexture = nil
        originalData = data
        originalTypeHint = typeHint
        let grade = currentGrade
        let decoded = try ImageDecoder.decode(data: data,
                                              maxLongEdge: ImageDecoder.previewLongEdge,
                                              typeHint: typeHint,
                                              rotationQuarterTurns: grade.quarterTurnsNormalized,
                                              flipH: grade.flipH,
                                              flipV: grade.flipV,
                                              userCropAspect: grade.cropPreset.longShort)
        naturalAspect = CGFloat(decoded.width) / CGFloat(max(decoded.height, 1))
        let framed = filmBorderEnabled
            ? decoded.centerCropped(toTargetAspect: filmCropAspect)
            : decoded
        try await loadFrame(framed)
        statusText = "已载入 \(name) · \(decoded.width)×\(decoded.height) · \(String(format: "%.1f", decoded.megapixels)) MP"
    }

    /// The look currently on the canvas, ready to be stored on a photo or
    /// copied to the wall's recipe clipboard.
    var currentRecipe: PhotoRecipe {
        PhotoRecipe(filmStock: filmStock,
                    printStock: printStock,
                    params: params,
                    filmBorderEnabled: filmBorderEnabled,
                    overscanFormat: overscanFormat,
                    stripOrientation: stripOrientation.rawValue,
                    dateBackEnabled: dateBackEnabled,
                    dateBackStyle: dateBackStyle.rawValue,
                    dateBackPlacement: dateBackPlacement.rawValue,
                    dateBackCorner: dateBackCorner.rawValue,
                    grade: currentGrade)
    }

    /// The finishing grade as a canonical value (nil-valued when neutral).
    var currentGrade: GradeRecipe {
        let hslActive = hsl.filter { abs($0.value) > 0.0005 }
        return GradeRecipe(styleID: styleID,
                           kelvin: abs(kelvin - 6500) > 0.5 ? kelvin : nil,
                           tint: abs(tintTone) > 0.5 ? tintTone : nil,
                           quarterTurns: ((quarterTurns % 4) + 4) % 4,
                           flipH: flipH,
                           flipV: flipV,
                           cropAspect: cropAspectPreset == .original ? nil : cropAspectPreset.rawValue,
                           tiltShift: tiltShift,
                           hsl: hslActive,
                           curve: curve.contains(where: { abs($0) > 0.0005 }) ? curve : nil)
    }

    /// Apply the current finishing grade to a rendered image.
    func grade(_ cgImage: CGImage) -> CGImage {
        PostGrade.apply(cgImage: cgImage, grade: currentGrade)
    }

    /// Every path that opens a session uses the same complete delta. The
    /// stocks are not enough: the film edge and date back are exposure on the
    /// negative, so leaving them out here would make the preview and export
    /// disagree with the controls.
    private func currentEngineDelta() -> [String: ParamValue] {
        currentRecipe.engineDelta(filmName: currentFilmName,
                                  imageAspect: naturalAspect,
                                  stamp: dateStampDate,
                                  shootingData: shootingDataText,
                                  isRAW: sourceIsRAW)
    }

    /// The delta for `spk_open`. TRED's open delta is exactly the recipe
    /// delta: it does not switch on `product_defaults`, so the enlarger keeps
    /// its mid-grey exposure compensation and imported photographs print at
    /// the file's own exposure instead of running bright.
    private func currentOpenDelta() -> [String: ParamValue] {
        currentEngineDelta()
    }

    // MARK: - the photo wall

    private static let clipboardRecipeKey = "SpektraLab.clipboardRecipe"
    private static let clipboardRecipeSourceKey = "SpektraLab.clipboardRecipeSource"

    private var libraryRoot: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                            in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("OnePhotoLibrary", isDirectory: true)
    }

    private func thumbnailURL(for id: UUID) -> URL {
        libraryRoot.appendingPathComponent("\(id.uuidString)-thumb.jpg")
    }

    private func originalURL(for photo: LibraryPhoto) -> URL {
        libraryRoot.appendingPathComponent(photo.fileName)
    }

    func filmName(for stock: String) -> String {
        films.first { $0.id == stock }?.name ?? stock
    }

    private func prepareLibraryRoot() {
        let root = libraryRoot
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = root
        try? mutable.setResourceValues(values)
    }

    private func loadLibrary() {
        prepareLibraryRoot()
        guard let data = try? Data(contentsOf: libraryRoot.appendingPathComponent("library.json")),
              let entries = try? JSONDecoder().decode([LibraryManifestEntry].self, from: data)
        else { return }
        library = entries.compactMap { entry in
            let thumbURL = thumbnailURL(for: entry.id)
            guard let thumbnail = UIImage(contentsOfFile: thumbURL.path) else { return nil }
            return LibraryPhoto(id: entry.id,
                                name: entry.name,
                                fileName: entry.fileName,
                                typeIdentifier: entry.typeIdentifier,
                                pixelWidth: entry.pixelWidth,
                                pixelHeight: entry.pixelHeight,
                                sourceAspect: entry.sourceAspect,
                                createdAt: entry.createdAt,
                                recipe: entry.recipe,
                                isEdited: entry.isEdited,
                                thumbnail: thumbnail)
        }.sorted { $0.createdAt > $1.createdAt }
    }

    private func saveLibraryManifest() {
        prepareLibraryRoot()
        let entries = library.map { photo in
            LibraryManifestEntry(id: photo.id,
                                 name: photo.name,
                                 fileName: photo.fileName,
                                 typeIdentifier: photo.typeIdentifier,
                                 pixelWidth: photo.pixelWidth,
                                 pixelHeight: photo.pixelHeight,
                                 sourceAspect: photo.sourceAspect,
                                 createdAt: photo.createdAt,
                                 recipe: photo.recipe,
                                 isEdited: photo.isEdited)
        }
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: libraryRoot.appendingPathComponent("library.json"), options: .atomic)
    }

    private func loadClipboardRecipe() {
        guard let data = UserDefaults.standard.data(forKey: Self.clipboardRecipeKey),
              let recipe = try? JSONDecoder().decode(PhotoRecipe.self, from: data)
        else { return }
        clipboardRecipe = recipe
        if let raw = UserDefaults.standard.string(forKey: Self.clipboardRecipeSourceKey),
           let id = UUID(uuidString: raw),
           library.contains(where: { $0.id == id }) {
            recipeSourcePhotoID = id
        }
    }

    private func saveClipboardRecipe(_ recipe: PhotoRecipe) {
        UserDefaults.standard.set(try? JSONEncoder().encode(recipe),
                                  forKey: Self.clipboardRecipeKey)
        if let recipeSourcePhotoID {
            UserDefaults.standard.set(recipeSourcePhotoID.uuidString,
                                      forKey: Self.clipboardRecipeSourceKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.clipboardRecipeSourceKey)
        }
    }

    /// Switch the editor's controls to a stored look. Missing parameter keys
    /// are filled from the catalogue by `normalizedParams`.
    private func apply(_ recipe: PhotoRecipe) {
        params = recipe.normalizedParams
        filmStock = recipe.filmStock == StockCatalog.noEffectID
            || films.contains { $0.id == recipe.filmStock }
            ? recipe.filmStock : StockCatalog.defaultFilm
        printStock = papers.contains { $0.id == recipe.printStock }
            ? recipe.printStock : StockCatalog.defaultPaper
        filmBorderEnabled = recipe.filmBorderEnabled
        overscanFormat = recipe.overscanFormat == FilmGateCatalog.automaticID
            || FilmGateCatalog.gate(id: recipe.overscanFormat) != nil
            ? recipe.overscanFormat : FilmGateCatalog.automaticID
        stripOrientation = FilmStripOrientation(rawValue: recipe.stripOrientation) ?? .automatic
        dateBackEnabled = recipe.dateBackEnabled
        dateBackStyle = DateBackStyle(rawValue: recipe.dateBackStyle) ?? .lcd
        dateBackPlacement = DateBackPlacement(rawValue: recipe.dateBackPlacement) ?? .frame
        dateBackCorner = DateBackCorner(rawValue: recipe.dateBackCorner) ?? .br
        let grade = recipe.grade ?? GradeRecipe.identity
        styleID = grade.styleID
        kelvin = grade.kelvin ?? 6500
        tintTone = grade.tint ?? 0
        quarterTurns = grade.quarterTurnsNormalized
        flipH = grade.flipH
        flipV = grade.flipV
        cropAspectPreset = grade.cropPreset
        tiltShift = grade.tiltShift
        hsl = grade.hsl
        curve = (grade.curve?.count == ToneCurve.pointCount) ? (grade.curve ?? ToneCurve.neutral) : ToneCurve.neutral
    }

    /// Open a wall photo in the editor. The wall stays on screen with a small
    /// progress label until the engine has the first preview, so the editor
    /// never appears as an empty "add a photo" screen.
    func openLibraryPhoto(_ id: UUID) async {
        guard libraryBusy == nil,
              let photo = library.first(where: { $0.id == id }) else { return }
        guard engine != nil else {
            libraryMessage = "引擎还在准备，请稍后再试"
            return
        }
        libraryBusy = "正在打开 \(photo.name)…"
        apply(photo.recipe)
        dateStampDate = photo.createdAt
        shootingDataText = "1/125  F2.8  ISO 400  50mm"
        editingBaseRecipe = photo.recipe
        do {
            let data = try Data(contentsOf: originalURL(for: photo), options: [.mappedIfSafe])
            let hint = photo.typeIdentifier.flatMap(UTType.init)
            try await loadPhoto(data: data, typeHint: hint, name: photo.name)
            editingPhotoID = id
            libraryBusy = nil
            libraryMessage = nil
        } catch {
            libraryBusy = nil
            libraryMessage = "无法打开 \(photo.name)：\(error.localizedDescription)"
            state = .failed(error.localizedDescription)
        }
    }

    /// Leave the editor and put the current look back on the wall. The recipe
    /// is saved synchronously; the thumbnail is refreshed right after, so
    /// returning never waits for a second render.
    func closeEditor() {
        guard let id = editingPhotoID else { return }
        let recipe = currentRecipe
        let changed = recipe != editingBaseRecipe
        if let index = library.firstIndex(where: { $0.id == id }) {
            library[index].recipe = recipe
            library[index].isEdited = library[index].isEdited || changed
        }
        saveLibraryManifest()
        renderTask?.cancel()
        editingPhotoID = nil
        editingBaseRecipe = nil
        libraryMessage = nil
        Task { @MainActor [weak self] in
            await self?.refreshThumbnail(for: id, recipe: recipe)
        }
    }

    /// Copy one photo's look for the paste action. The recipe is also written
    /// to the app's own clipboard (and the system pasteboard as JSON), so it
    /// survives a relaunch without reading the user's pasteboard unasked.
    func copyRecipe(from id: UUID) {
        guard let photo = library.first(where: { $0.id == id }) else { return }
        clipboardRecipe = photo.recipe
        recipeSourcePhotoID = id
        saveClipboardRecipe(photo.recipe)
        libraryMessage = "已复制 \(filmName(for: photo.recipe.filmStock)) 配方"
        if let data = try? JSONEncoder().encode(photo.recipe) {
            UIPasteboard.general.string = "spektralab-recipe:v1:" + data.base64EncodedString()
        }
    }

    /// Apply the copied look to every selected photo and refresh each wall
    /// thumbnail. This is serial on purpose: one engine session is reused, so
    /// a hundred selected photos do not become a hundred GPU sessions.
    func pasteRecipe(to ids: Set<UUID>) async {
        guard let recipe = clipboardRecipe else {
            libraryMessage = "先在一张照片上复制配方"
            return
        }
        let targets = library.filter {
            ids.contains($0.id) && $0.id != recipeSourcePhotoID
        }
        guard !targets.isEmpty else { return }
        libraryBusy = "正在粘贴配方 0/\(targets.count)"
        var failed = 0
        for (offset, target) in targets.enumerated() {
            libraryBusy = "正在粘贴配方 \(offset + 1)/\(targets.count)"
            guard let index = library.firstIndex(where: { $0.id == target.id }) else { continue }
            library[index].recipe = recipe
            library[index].isEdited = true
            do {
                let image = try await renderThumbnail(for: library[index], recipe: recipe)
                library[index].thumbnail = image
                try LibraryThumbnail.saveJPEG(image, to: thumbnailURL(for: target.id))
            } catch {
                failed += 1
            }
            await Task.yield()
        }
        saveLibraryManifest()
        libraryBusy = nil
        libraryMessage = failed == 0
            ? "已把配方粘贴到 \(targets.count) 张照片"
            : "已粘贴 \(targets.count - failed) 张，\(failed) 张缩略图未更新"
    }

    /// Delete photos and their on-disk originals. The manifest is rewritten
    /// after the files are gone, so a crash mid-delete leaves either an entry
    /// with a missing file (skipped on next launch) or no entry at all.
    func deletePhotos(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        for id in ids {
            if let photo = library.first(where: { $0.id == id }) {
                try? FileManager.default.removeItem(at: originalURL(for: photo))
            }
            try? FileManager.default.removeItem(at: thumbnailURL(for: id))
        }
        if let editing = editingPhotoID, ids.contains(editing) {
            editingPhotoID = nil
            editingBaseRecipe = nil
        }
        if let source = recipeSourcePhotoID, ids.contains(source) {
            recipeSourcePhotoID = nil
            UserDefaults.standard.removeObject(forKey: Self.clipboardRecipeSourceKey)
        }
        library.removeAll { ids.contains($0.id) }
        saveLibraryManifest()
        libraryMessage = "已删除 \(ids.count) 张照片"
    }

    func clearLibraryMessage() {
        libraryMessage = nil
    }

    private func refreshThumbnail(for id: UUID, recipe: PhotoRecipe) async {
        guard let index = library.firstIndex(where: { $0.id == id }) else { return }
        let previousBusy = libraryBusy
        libraryBusy = "正在更新缩略图…"
        defer { libraryBusy = previousBusy }
        guard let image = try? await renderThumbnail(for: library[index], recipe: recipe) else { return }
        guard let current = library.firstIndex(where: { $0.id == id }) else { return }
        library[current].thumbnail = image
        try? LibraryThumbnail.saveJPEG(image, to: thumbnailURL(for: id))
        saveLibraryManifest()
    }

    /// Render one wall-sized print through the real engine. `preview_long_edge`
    /// is set to the thumbnail size, so this is a lookup-sized render rather
    /// than a full live-tier one per photo.
    private func renderThumbnail(for photo: LibraryPhoto, recipe: PhotoRecipe) async throws -> UIImage {
        let data = try Data(contentsOf: originalURL(for: photo), options: [.mappedIfSafe])
        let grade = recipe.grade ?? GradeRecipe.identity
        if recipe.filmStock == StockCatalog.noEffectID {
            let boxed: CGImageBox = await Task.detached(priority: .userInitiated) {
                guard let cg = Self.originalCGImage(data: data, maxLongEdge: 1400) else {
                    return CGImageBox(image: nil)
                }
                let geometry = PostGrade.geometry(cgImage: cg, grade: grade)
                let graded = PostGrade.apply(cgImage: geometry, grade: grade)
                return CGImageBox(image: graded)
            }.value
            guard let cg = boxed.image else {
                throw EngineError.failed(status: -1, message: "解码结果为空")
            }
            return LibraryThumbnail.downscale(cg)
        }
        guard let engine else { throw EngineError.failed(status: -1, message: "引擎没有启动") }
        let hintID = photo.typeIdentifier
        let decoded = try await Task.detached(priority: .userInitiated) {
            try ImageDecoder.decode(data: data,
                                    maxLongEdge: 1400,
                                    typeHint: hintID.flatMap(UTType.init),
                                    rotationQuarterTurns: grade.quarterTurnsNormalized,
                                    flipH: grade.flipH,
                                    flipV: grade.flipV,
                                    userCropAspect: grade.cropPreset.longShort)
        }.value
        // The catalogued aspect describes the untouched source; after a
        // rotation or a user crop the decoded frame is the truth.
        let sourceAspect = CGFloat(photo.sourceAspect)
        let decodedAspect = CGFloat(decoded.width) / CGFloat(max(decoded.height, 1))
        let gate = FilmGateCatalog.resolve(selection: recipe.overscanFormat,
                                           imageAspect: decodedAspect)
        let orientation = FilmStripOrientation(rawValue: recipe.stripOrientation) ?? .automatic
        let framed = recipe.filmBorderEnabled
            ? decoded.centerCropped(toTargetAspect: orientation.targetAspect(for: gate,
                                                                            sourceAspect: decodedAspect))
            : decoded
        let thumbnailIsRAW = hintID.flatMap(UTType.init)?.conforms(to: .rawImage) ?? false
        var delta = recipe.engineDelta(filmName: filmName(for: recipe.filmStock),
                                       imageAspect: sourceAspect,
                                       stamp: photo.createdAt,
                                       shootingData: "1/125  F2.8  ISO 400  50mm",
                                       isRAW: thumbnailIsRAW)
        delta["preview_long_edge"] = .number(900)
        let openDelta = delta
        let bitmap = try await engine.perform {
            try framed.pixels.withUnsafeBufferPointer { buffer in
                guard let base = buffer.baseAddress else {
                    throw EngineError.failed(status: -1, message: "解码结果为空")
                }
                _ = try engine.open(pixels: EnginePixels(data: base,
                                                         width: framed.width,
                                                         height: framed.height),
                                    params: openDelta)
            }
            try engine.solve(target: "both")
            return try engine.renderBitmap(tier: "live", reprint: false)
        }
        let graded = PostGrade.apply(cgImage: bitmap.cgImage, grade: grade)
        return LibraryThumbnail.downscale(graded)
    }

    /// Load an already-decoded frame: open a session and render the first
    /// preview.
    private func loadFrame(_ decoded: DecodedFrame) async throws {
        guard let engine else { throw EngineError.failed(status: -1, message: "引擎没有启动") }
        frame = decoded
        sourceSize = CGSize(width: decoded.width, height: decoded.height)

        // "无效果" never opens an engine session: the canvas shows the
        // photograph itself, untouched by any film profile.
        if filmStock == StockCatalog.noEffectID {
            await renderNow()
            return
        }

        // Open with the current stocks and parameters, so the first preview
        // already shows what the user chose.
        let openDelta = currentOpenDelta()

        // The pointer has to stay alive across the `open` call: the engine
        // borrows the pixels for the duration of that call and copies what it
        // keeps, so the buffer must not go out of scope before it returns.
        // Taking the address inside a closure and using it outside would
        // leave it dangling -- which reads as a frame of noise rather than
        // as a crash, and is much harder to find.
        let reply = try await engine.perform {
            try decoded.pixels.withUnsafeBufferPointer { buffer in
                guard let base = buffer.baseAddress else {
                    throw EngineError.failed(status: -1, message: "解码结果为空")
                }
                return try engine.open(pixels: EnginePixels(
                    data: base,
                    width: decoded.width,
                    height: decoded.height), params: openDelta)
            }
        }

        if let meta = reply.meta, let w = meta.width, let h = meta.height {
            sourceSize = CGSize(width: w, height: h)
        }

        // The solve must happen before the first render, or the print uses
        // default exposure and the highlights blow out — which looks like a
        // rendering bug and is not one.
        try await engine.perform { try engine.solve(target: "both") }

        await renderNow()
    }

    // MARK: - parameters

    /// Dismiss an error notice without losing the picture already on screen.
    func dismissFailure() {
        if case .failed = state {
            state = renderedTexture == nil ? .empty : .ready
        }
    }

    /// A parameter changed. Mark the render stale and schedule one.
    func parameterChanged(_ key: String, _ value: Double) {
        params[key] = value
        paramsDirty = true
        scheduleRender()
    }

    /// Turn the physical film edge on or off. The picture has to be re-opened
    /// with the gate's aspect ratio: the engine refuses a crop that is not the
    /// selected format's shape, and stretching an edge around the old frame
    /// would not be the same negative.
    func setFilmBorderEnabled(_ enabled: Bool) {
        guard filmBorderEnabled != enabled else { return }
        filmBorderEnabled = enabled
        if !enabled && dateBackPlacement == .rebate {
            dateBackPlacement = .frame
        }
        reloadPreviewForFilmEffect()
    }

    /// Pick an explicit gate, or automatic matching against the photograph.
    func setOverscanFormat(_ id: String) {
        guard id == FilmGateCatalog.automaticID || FilmGateCatalog.gate(id: id) != nil else { return }
        overscanFormat = id
        if selectedGate.isSquare && stripOrientation != .automatic {
            stripOrientation = .automatic
        }
        if !selectedGate.supportsDateBack {
            dateBackEnabled = false
            dateBackPlacement = .frame
        }
        if filmBorderEnabled { reloadPreviewForFilmEffect() }
    }

    /// Choose which way the strip runs. The frame is re-cropped to the chosen
    /// orientation, so a horizontal choice on a portrait source selects a
    /// horizontal slice of the photograph and the engine builds a horizontal
    /// strip around it. It never rotates the picture or fakes the rebate.
    func setStripOrientation(_ orientation: FilmStripOrientation) {
        guard stripOrientation != orientation else { return }
        guard !selectedGate.isSquare || orientation == .automatic else { return }
        stripOrientation = orientation
        if filmBorderEnabled { reloadPreviewForFilmEffect() }
    }

    func setDateBackEnabled(_ enabled: Bool) {
        guard enabled == false || selectedGate.supportsDateBack else { return }
        dateBackEnabled = enabled
        if enabled && !filmBorderEnabled { dateBackPlacement = .frame }
        scheduleEffectRender()
    }

    func setDateBackStyle(_ style: DateBackStyle) {
        dateBackStyle = style
        scheduleEffectRender()
    }

    func setDateBackPlacement(_ placement: DateBackPlacement) {
        dateBackPlacement = (placement == .rebate && filmBorderEnabled) ? .rebate : .frame
        scheduleEffectRender()
    }

    func setDateBackCorner(_ corner: DateBackCorner) {
        dateBackCorner = corner
        scheduleEffectRender()
    }

    func setDateStampDate(_ date: Date) {
        guard date != dateStampDate else { return }
        dateStampDate = date
        scheduleEffectRender()
    }

    func setShootingDataText(_ text: String) {
        guard text != shootingDataText else { return }
        shootingDataText = text
        scheduleEffectRender()
    }

    // MARK: - finishing grade (style LUT / white balance / HSL / curve / crop / tilt-shift)

    /// Pick one of the 22 TRED style LUTs (nil = none).
    func setStyleID(_ id: String?) {
        let value = (id?.isEmpty ?? true) ? nil : id
        guard value != styleID else { return }
        styleID = value
        scheduleEffectRender()
    }

    func setWhiteBalance(kelvin: Double, tint: Double) {
        let k = min(max(kelvin, 2500), 8500)
        let t = min(max(tint, -100), 100)
        guard abs(k - self.kelvin) > 0.01 || abs(t - tintTone) > 0.01 else { return }
        self.kelvin = k
        self.tintTone = t
        scheduleEffectRender()
    }

    func resetWhiteBalance() {
        setWhiteBalance(kelvin: 6500, tint: 0)
    }

    /// Rotate the frame 90° clockwise. The decoder re-runs, because the crop
    /// and the film gate both depend on the frame's orientation.
    func rotateClockwise() {
        quarterTurns = (quarterTurns + 1) % 4
        reloadPreviewForFilmEffect()
    }

    func toggleFlipH() {
        flipH.toggle()
        reloadPreviewForFilmEffect()
    }

    func toggleFlipV() {
        flipV.toggle()
        reloadPreviewForFilmEffect()
    }

    func setCropAspectPreset(_ preset: CropAspectPreset) {
        guard cropAspectPreset != preset else { return }
        cropAspectPreset = preset
        reloadPreviewForFilmEffect()
    }

    func resetGeometry() {
        guard quarterTurns != 0 || flipH || flipV || cropAspectPreset != .original else { return }
        quarterTurns = 0
        flipH = false
        flipV = false
        cropAspectPreset = .original
        reloadPreviewForFilmEffect()
    }

    func setTiltShift(_ value: Double) {
        let v = min(max(value, 0), 1)
        guard abs(v - tiltShift) > 0.0005 else { return }
        tiltShift = v
        scheduleEffectRender()
    }

    func hslValue(_ band: HSLBand, channel: String) -> Double {
        hsl[band.key(channel)] ?? 0
    }

    func setHSL(_ band: HSLBand, channel: String, value: Double) {
        let key = band.key(channel)
        let v = min(max(value, -1), 1)
        if abs(v) < 0.0005 {
            hsl.removeValue(forKey: key)
        } else {
            hsl[key] = v
        }
        scheduleEffectRender()
    }

    func setCurvePoint(_ index: Int, value: Double) {
        guard curve.indices.contains(index) else { return }
        var next = curve
        next[index] = min(max(value, -0.5), 0.5)
        curve = next
        scheduleEffectRender()
    }

    func resetColorGrade() {
        hsl = [:]
        curve = ToneCurve.neutral
        scheduleEffectRender()
    }

    /// Drop every finishing control: style, white balance, HSL/curve,
    /// tilt-shift and the crop/rotate geometry.
    func clearGrade() {
        styleID = nil
        kelvin = 6500
        tintTone = 0
        tiltShift = 0
        hsl = [:]
        curve = ToneCurve.neutral
        quarterTurns = 0
        flipH = false
        flipV = false
        cropAspectPreset = .original
        reloadPreviewForFilmEffect()
    }

    // MARK: - frame finish (rebate / white frame / EXIF plaque)

    func setFilmRebateStyle(_ style: FilmRebateStyle) {
        guard filmRebateStyle != style else { return }
        filmRebateStyle = style
    }

    func setGalleryWhiteBorder(_ enabled: Bool) {
        guard galleryWhiteBorder != enabled else { return }
        galleryWhiteBorder = enabled
    }

    func setExifPlaqueEnabled(_ enabled: Bool) {
        guard exifPlaqueEnabled != enabled else { return }
        exifPlaqueEnabled = enabled
    }

    /// Whether the export should composite a frame finish around the print.
    var hasFrameFinish: Bool {
        filmRebateStyle != .off || galleryWhiteBorder || exifPlaqueEnabled
    }

    private func scheduleEffectRender() {
        guard frame != nil else { return }
        paramsDirty = true
        scheduleRender()
    }

    /// A gate change has to reload the preview because the crop is applied
    /// before the engine sees the frame. A toggle-off reloads the full frame,
    /// restoring the part the rebate had cropped away.
    private func reloadPreviewForFilmEffect() {
        guard originalData != nil else {
            scheduleEffectRender()
            return
        }
        effectReloadNeeded = true
        guard !effectReloadRunning else { return }
        effectReloadRunning = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            while self.effectReloadNeeded {
                self.effectReloadNeeded = false
                self.state = .importing
                self.statusText = self.filmBorderEnabled
                    ? "正在裁切到 \(self.gateDisplayName)…"
                    : "正在重新构图…"
                do {
                    guard let data = self.originalData else { break }
                    let sourceGeneration = self.sourceGeneration
                    let hint = self.originalTypeHint
                    let grade = self.currentGrade
                    let decoded = try await Task.detached(priority: .userInitiated) {
                        try ImageDecoder.decode(data: data,
                                                maxLongEdge: ImageDecoder.previewLongEdge,
                                                typeHint: hint,
                                                rotationQuarterTurns: grade.quarterTurnsNormalized,
                                                flipH: grade.flipH,
                                                flipV: grade.flipV,
                                                userCropAspect: grade.cropPreset.longShort)
                    }.value
                    guard sourceGeneration == self.sourceGeneration else { continue }
                    self.naturalAspect = CGFloat(decoded.width) / CGFloat(max(decoded.height, 1))
                    let gate = self.selectedGate
                    if !gate.supportsDateBack {
                        self.dateBackEnabled = false
                        self.dateBackPlacement = .frame
                    }
                    let framed = self.filmBorderEnabled
                        ? decoded.centerCropped(toTargetAspect: self.filmCropAspect)
                        : decoded
                    try await self.loadFrame(framed)
                } catch {
                    self.state = .failed(error.localizedDescription)
                    self.statusText = "片边载入失败"
                }
            }
            self.effectReloadRunning = false
            if self.effectReloadNeeded { self.reloadPreviewForFilmEffect() }
        }
    }

    /// The film changed: reopen, because the stock is a session-level choice.
    func filmChanged(_ stock: String) {
        filmStock = stock
        if stock == StockCatalog.noEffectID {
            paramsDirty = false
            scheduleRender()
            return
        }
        // Offer the paper that goes with this film, if the engine has a
        // preview table paired with it.
        if let paired = StockCatalog.pairedPaper(forFilm: stock, in: engine?.resources ?? SpektraEngine.defaultResources()) {
            printStock = paired
        }
        reopenAndRender()
    }

    /// The paper changed: reopen, for the same reason.
    func paperChanged(_ stock: String) {
        printStock = stock
        reopenAndRender()
    }

    /// Reopen the session with the current stocks and parameters.
    private func reopenAndRender() {
        guard let frame, let engine else { return }
        let openDelta = currentOpenDelta()
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await engine.perform {
                    // The pointer has to outlive the call: the engine borrows
                    // the pixels for the duration of `open` and copies what
                    // it keeps.
                    try frame.pixels.withUnsafeBufferPointer { buffer in
                        guard let base = buffer.baseAddress else {
                            throw EngineError.failed(status: -1, message: "解码结果为空")
                        }
                        _ = try engine.open(pixels: EnginePixels(
                            data: base,
                            width: frame.width,
                            height: frame.height), params: openDelta)
                    }
                    try engine.solve(target: "both")
                }
                self.paramsDirty = false
                self.scheduleRender()
            } catch {
                self.state = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: - batch export, contact sheet, recipe poster, recipe code

    /// Render one library photo at full resolution with its stored recipe,
    /// including the finishing grade.
    private func renderFullPrint(photo: LibraryPhoto, recipe: PhotoRecipe) async throws -> CGImage {
        let data = try Data(contentsOf: originalURL(for: photo), options: [.mappedIfSafe])
        let hintID = photo.typeIdentifier
        let hint = hintID.flatMap(UTType.init)
        let g = recipe.grade ?? GradeRecipe.identity
        if recipe.filmStock == StockCatalog.noEffectID {
            let boxed: CGImageBox = await Task.detached(priority: .userInitiated) {
                guard let cg = Self.originalCGImage(data: data, maxLongEdge: nil) else {
                    return CGImageBox(image: nil)
                }
                let geometry = PostGrade.geometry(cgImage: cg, grade: g)
                return CGImageBox(image: PostGrade.apply(cgImage: geometry, grade: g))
            }.value
            guard let image = boxed.image else {
                throw EngineError.failed(status: -1, message: "解码结果为空")
            }
            return image
        }
        guard let engine else { throw EngineError.failed(status: -1, message: "引擎没有启动") }
        let sourceAspect = CGFloat(photo.sourceAspect)
        let gate = FilmGateCatalog.resolve(selection: recipe.overscanFormat, imageAspect: sourceAspect)
        let orientation = FilmStripOrientation(rawValue: recipe.stripOrientation) ?? .automatic
        let cropAspect = recipe.filmBorderEnabled
            ? orientation.targetAspect(for: gate, sourceAspect: sourceAspect)
            : nil
        let decoded = try await Task.detached(priority: .userInitiated) {
            try ImageDecoder.decode(data: data,
                                    maxLongEdge: ImageDecoder.exportLongEdge,
                                    typeHint: hint,
                                    targetAspect: cropAspect,
                                    rotationQuarterTurns: g.quarterTurnsNormalized,
                                    flipH: g.flipH,
                                    flipV: g.flipV,
                                    userCropAspect: g.cropPreset.longShort)
        }.value
        let isRAW = hint?.conforms(to: .rawImage) ?? false
        let delta = recipe.engineDelta(filmName: filmName(for: recipe.filmStock),
                                       imageAspect: sourceAspect,
                                       stamp: photo.createdAt,
                                       shootingData: "1/125  F2.8  ISO 400  50mm",
                                       isRAW: isRAW)
        let bitmap = try await engine.perform {
            try decoded.pixels.withUnsafeBufferPointer { buffer in
                guard let base = buffer.baseAddress else {
                    throw EngineError.failed(status: -1, message: "解码结果为空")
                }
                _ = try engine.open(pixels: EnginePixels(data: base,
                                                         width: decoded.width,
                                                         height: decoded.height),
                                    params: delta)
            }
            try engine.solve(target: "both")
            return try engine.renderBitmap(tier: "full", reprint: false)
        }
        return PostGrade.apply(cgImage: bitmap.cgImage, grade: g)
    }

    /// Export every selected photo at full size with its own recipe.
    func batchExport(ids: Set<UUID>) async {
        let targets = library.filter { ids.contains($0.id) }
        guard !targets.isEmpty else { return }
        libraryBusy = "正在批量导出 0/\(targets.count)"
        var done = 0
        var failed = 0
        for (offset, photo) in targets.enumerated() {
            libraryBusy = "正在批量导出 \(offset + 1)/\(targets.count)"
            do {
                let cg = try await renderFullPrint(photo: photo, recipe: photo.recipe)
                let name = filmName(for: photo.recipe.filmStock)
                let paperName = photo.recipe.filmStock == StockCatalog.noEffectID
                    ? "原始照片"
                    : (papers.first { $0.id == photo.recipe.printStock }?.name ?? photo.recipe.printStock)
                let shotDate = photo.createdAt
                let url = try await Task.detached(priority: .userInitiated) {
                    let framed = FilmRebateRenderer.compose(image: cg, style: .off,
                                                            whiteBorder: false, exifPlaque: false,
                                                            filmName: name, paperName: paperName,
                                                            shootingData: "1/125  F2.8  ISO 400  50mm",
                                                            date: shotDate)
                    return try Self.writeJPEG(from: framed)
                }.value
                try await PhotoLibrary.saveJPEG(at: url)
                done += 1
            } catch {
                failed += 1
            }
            await Task.yield()
        }
        libraryBusy = nil
        libraryMessage = failed == 0
            ? "已导出 \(done) 张到相册（原始尺寸）"
            : "已导出 \(done) 张，\(failed) 张失败"
    }

    /// Re-roll the selected photos onto one film (and its paired paper).
    func batchChangeFilm(ids: Set<UUID>, film: String) async {
        let targets = library.filter { ids.contains($0.id) }
        guard !targets.isEmpty else { return }
        guard film == StockCatalog.noEffectID || films.contains(where: { $0.id == film }) else { return }
        libraryBusy = "正在批量换卷 0/\(targets.count)"
        var failed = 0
        for (offset, target) in targets.enumerated() {
            libraryBusy = "正在换卷 \(offset + 1)/\(targets.count)"
            guard let index = library.firstIndex(where: { $0.id == target.id }) else { continue }
            library[index].recipe.filmStock = film
            if let paired = StockCatalog.pairedPaper(forFilm: film,
                                                     in: engine?.resources ?? SpektraEngine.defaultResources()) {
                library[index].recipe.printStock = paired
            }
            library[index].isEdited = true
            do {
                let image = try await renderThumbnail(for: library[index], recipe: library[index].recipe)
                library[index].thumbnail = image
                try LibraryThumbnail.saveJPEG(image, to: thumbnailURL(for: target.id))
            } catch {
                failed += 1
            }
            await Task.yield()
        }
        saveLibraryManifest()
        libraryBusy = nil
        let name = film == StockCatalog.noEffectID ? StockCatalog.noEffectStock.name : filmName(for: film)
        libraryMessage = failed == 0
            ? "已把 \(targets.count) 张换成 \(name)"
            : "已换卷 \(targets.count - failed) 张，\(failed) 张缩略图未更新"
    }

    /// Make a 35mm contact sheet from the selected photos and save it.
    func makeContactSheet(ids: Set<UUID>) async {
        let targets = library.filter { ids.contains($0.id) }
            .sorted { $0.createdAt < $1.createdAt }
        guard !targets.isEmpty else { return }
        libraryBusy = "正在制作接触印样…"
        let images = targets.map { $0.thumbnail }
        let names = targets.map { photo -> String in
            let styleTag = photo.recipe.grade?.styleID.flatMap { id in
                StyleLUTLibrary.shared.styles.first { $0.id == id }?.shortTag
            }
            return styleTag ?? (photo.recipe.filmStock == StockCatalog.noEffectID
                                ? "原片" : filmName(for: photo.recipe.filmStock))
        }
        let title = "ONE PHOTO — CONTACT PRINT"
        let sheet = PrintStudio.contactSheet(photos: images, films: names, title: title)
        do {
            try await PhotoLibrary.saveImage(sheet)
            libraryMessage = "接触印样已保存到相册（\(targets.count) 张）"
        } catch {
            libraryMessage = "接触印样保存失败：\(error.localizedDescription)"
        }
        libraryBusy = nil
    }

    /// Make the 4:5 recipe poster for one photo and save it.
    func makeRecipePoster(for id: UUID) async {
        guard let photo = library.first(where: { $0.id == id }) else { return }
        libraryBusy = "正在生成配方海报…"
        let recipe = photo.recipe
        let styleName = recipe.grade?.styleID.flatMap { sid -> String? in
            StyleLUTLibrary.shared.styles.first { $0.id == sid }?.name
        }
        var lines: [(String, String)] = []
        lines.append(("胶片 FILM", recipe.filmStock == StockCatalog.noEffectID
                      ? "无效果（原片）" : filmName(for: recipe.filmStock)))
        lines.append(("相纸 PAPER", recipe.filmStock == StockCatalog.noEffectID
                      ? "原始照片" : (papers.first { $0.id == recipe.printStock }?.name ?? recipe.printStock)))
        for control in ParamCatalog.all {
            let value = recipe.params[control.key] ?? control.defaultValue
            lines.append((control.title, String(format: "%+.2f", value)))
        }
        if let styleName { lines.append(("特调 LUT", styleName)) }
        let g = recipe.grade ?? GradeRecipe.identity
        if g.hasWhiteBalance {
            lines.append(("色温 / 色调", String(format: "%.0fK / %+.0f", g.kelvin ?? 6500, g.tint ?? 0)))
        }
        if g.hasTiltShift {
            lines.append(("移轴虚化", String(format: "%.0f%%", g.tiltShift * 100)))
        }
        if g.hasGeometry {
            lines.append(("构图", "\(g.quarterTurnsNormalized * 90)° · \(g.cropPreset.title)"))
        }
        let poster = PrintStudio.recipePoster(photo: photo.thumbnail,
                                              filmName: recipe.filmStock == StockCatalog.noEffectID
                                                  ? "原片直出" : filmName(for: recipe.filmStock),
                                              paperName: recipe.filmStock == StockCatalog.noEffectID
                                                  ? "原始照片" : (papers.first { $0.id == recipe.printStock }?.name ?? recipe.printStock),
                                              styleName: styleName,
                                              lines: lines,
                                              date: photo.createdAt)
        do {
            try await PhotoLibrary.saveImage(poster)
            libraryMessage = "配方海报已保存到相册"
        } catch {
            libraryMessage = "配方海报保存失败：\(error.localizedDescription)"
        }
        libraryBusy = nil
    }

    // MARK: - bindery studio

    /// Full-quality prints for the bindery studio: every selected photograph
    /// rendered with its look, capped at 2400 px on the long edge so a whole
    /// selection can sit in memory while the studio composes. A photograph
    /// whose engine render fails falls back to its wall thumbnail.
    @MainActor
    func loadBinderySources(ids: [UUID]) async -> [BinderySource] {
        let targets = ids.compactMap { id in library.first { $0.id == id } }
        var out: [BinderySource] = []
        for (offset, photo) in targets.enumerated() {
            libraryBusy = "正在准备照片 \(offset + 1)/\(targets.count)"
            let film = photo.recipe.filmStock == StockCatalog.noEffectID
                ? "原片 ORIGINAL"
                : filmName(for: photo.recipe.filmStock)
            let paper = photo.recipe.filmStock == StockCatalog.noEffectID
                ? "原始照片"
                : (papers.first { $0.id == photo.recipe.printStock }?.name ?? photo.recipe.printStock)
            var image = photo.thumbnail
            do {
                let cg = try await renderFullPrint(photo: photo, recipe: photo.recipe)
                let capped = await Task.detached(priority: .userInitiated) {
                    BinderyArt.downscale(cg, maxLongEdge: 2400)
                }.value
                image = UIImage(cgImage: capped, scale: 1, orientation: .up)
            } catch {
                // keep the wall thumbnail; the studio still composes
            }
            out.append(BinderySource(id: photo.id, image: image,
                                     film: film, paper: paper, date: photo.createdAt))
            await Task.yield()
        }
        libraryBusy = nil
        return out
    }

    /// A short shareable code carrying the look currently on the canvas.
    var recipeCode: String? {
        guard let data = try? JSONEncoder().encode(currentRecipe) else { return nil }
        return "onephoto-recipe:v1:" + data.base64EncodedString()
    }

    /// Adopt a recipe code from the clipboard as the wall's clipboard recipe.
    @discardableResult
    func importRecipeCode(_ raw: String?) -> Bool {
        guard let raw, let range = raw.range(of: ":v1:") else {
            libraryMessage = "剪贴板里没有配方口令"
            return false
        }
        let b64 = String(raw[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = Data(base64Encoded: b64),
              let recipe = try? JSONDecoder().decode(PhotoRecipe.self, from: data) else {
            libraryMessage = "配方口令无法识别"
            return false
        }
        clipboardRecipe = recipe
        recipeSourcePhotoID = nil
        saveClipboardRecipe(recipe)
        libraryMessage = "已导入配方 · \(filmName(for: recipe.filmStock))，选中照片后点「粘贴配方」"
        return true
    }

    // MARK: - the render loop

    /// Ask for a render. It runs when the current one is done and the user
    /// has stopped moving.
    func scheduleRender() {
        needsRender = true
        guard !renderInFlight else { return }
        // `@MainActor` on the closure: `Task { ... }` is `@Sendable` by
        // default, and a closure that captures a `MainActor`-isolated
        // `ViewModel` is not Sendable unless the closure says where it
        // runs. Without this, Swift 6's strict concurrency rejects it.
        renderTask = Task { @MainActor [weak self] in
            // A short settle, so a drag does not render on every frame. The
            // preview is a reprint of a cached negative — fast — but not free.
            try? await Task.sleep(nanoseconds: 90_000_000)
            guard !Task.isCancelled else { return }
            await self?.renderNow()
        }
    }

    /// Render now, one at a time.
    private func renderNow() async {
        guard renderInFlight == false else { return }
        guard let engine, let renderer else { return }
        guard frame != nil else { return }

        // This render is consuming the request that is currently pending.
        // A change made while it is awaiting the engine sets the flag again.
        needsRender = false
        renderInFlight = true
        defer {
            renderInFlight = false
            // A request that arrived while this render was running runs now.
            if needsRender {
                scheduleRender()
            }
        }

        state = .rendering

        if filmStock == StockCatalog.noEffectID {
            renderNoEffect(device: engine.device, renderer: renderer)
            return
        }

        do {
            let dirty = paramsDirty
            let changed = currentEngineDelta()
            let grade = currentGrade
            // Bitmap tier: the engine's rows come back as a CGImage so the
            // finishing grade (style LUT, white balance, HSL, curve, tilt-shift)
            // can run on top of the print, and the histogram can be counted
            // from the finished frame.
            let bitmap = try await engine.perform { () -> RenderedBitmap in
                if dirty {
                    _ = try engine.setParams(changed)
                    // The exposure has to be recomputed when the
                    // compensation changed, or the print keeps the old EV.
                    try engine.solve(target: "both")
                }
                return try engine.renderBitmap(tier: "live", reprint: true)
            }
            if dirty { paramsDirty = false }
            let graded = PostGrade.apply(cgImage: bitmap.cgImage, grade: grade)
            guard let texture = Self.makeTexture(device: engine.device, cgImage: graded) else {
                throw EngineError.failed(status: -1, message: "无法创建预览纹理")
            }
            renderer.setTexture(texture)
            renderedTexture = texture
            renderIdentity = UUID().uuidString
            lastRenderMs = bitmap.elapsedMs
            histogram = PostGrade.histogram(of: graded)
            state = .ready
            statusText = String(format: "渲染完成 · %.0f ms · %d×%d",
                                bitmap.elapsedMs, bitmap.width, bitmap.height)
        } catch {
            // The state stays `.failed`. It used to be forced back to `.ready`
            // right here, which is the worst possible outcome: no error shown,
            // `renderedTexture` nil, and every slider disabled with no
            // explanation.
            state = .failed(error.localizedDescription)
            statusText = "渲染失败：\(error.localizedDescription)"
        }
    }

    // MARK: - exporting

    /// Export the print to the photo library.
    ///
    /// Decode the source at its original resolution and render in strips.
    func exportToPhotos() async {
        guard let engine, let originalData else {
            statusText = "还没有可导出的照片"
            return
        }
        if filmStock == StockCatalog.noEffectID {
            await exportOriginal()
            return
        }
        state = .importing
        statusText = "正在导出高质量 JPEG…"

        do {
            let data = originalData
            let hint = originalTypeHint
            let cropAspect = filmBorderEnabled ? filmCropAspect : nil
            let exportGrade = currentGrade
            // Decoding a RAW container is CPU-heavy. Do it off the main actor
            // so the export sheet keeps moving and the UI never freezes.
            let full = try await Task.detached(priority: .userInitiated) {
                try ImageDecoder.decode(data: data,
                                        maxLongEdge: ImageDecoder.exportLongEdge,
                                        typeHint: hint,
                                        targetAspect: cropAspect,
                                        rotationQuarterTurns: exportGrade.quarterTurnsNormalized,
                                        flipH: exportGrade.flipH,
                                        flipV: exportGrade.flipV,
                                        userCropAspect: exportGrade.cropPreset.longShort)
            }.value

            let exportDelta = currentOpenDelta()

            // Open, solve and render are one unit on the engine's serial
            // queue. `full` stays alive only until `open` copies it; the
            // exported image then owns the engine's 16-bit rows directly.
            let bitmap = try await engine.perform {
                try full.pixels.withUnsafeBufferPointer { buffer in
                    guard let base = buffer.baseAddress else {
                        throw EngineError.failed(status: -1, message: "解码结果为空")
                    }
                    _ = try engine.open(pixels: EnginePixels(
                        data: base,
                        width: full.width,
                        height: full.height), params: exportDelta)
                }
                try engine.solve(target: "both")
                return try engine.renderBitmap(tier: "full", reprint: false)
            }

            // Encode on a background task as well: JPEG compression is the
            // second-long part after a 24 MP render and does not need the main
            // actor. No UIImage and no full-size JPEG Data are created.
            let cgImage = bitmap.cgImage
            let finish = frameFinishSnapshot()
            let jpegURL = try await Task.detached(priority: .userInitiated) {
                let graded = PostGrade.apply(cgImage: cgImage, grade: exportGrade)
                let framed = FilmRebateRenderer.compose(
                    image: graded, style: finish.style,
                    whiteBorder: finish.white, exifPlaque: finish.plaque,
                    filmName: finish.film, paperName: finish.paper,
                    shootingData: finish.data, date: finish.date)
                return try Self.writeJPEG(from: framed)
            }.value
            try await PhotoLibrary.saveJPEG(at: jpegURL)

            statusText = String(format: "已导出 %d×%d 到相册", bitmap.width, bitmap.height)
            state = .ready
        } catch {
            state = .failed(error.localizedDescription)
            statusText = "导出失败"
        }
    }

    /// Snapshot of the frame-finish settings, taken on the main actor so the
    /// detached JPEG task can composite without touching the model.
    private func frameFinishSnapshot() -> (style: FilmRebateStyle, white: Bool, plaque: Bool,
                                          film: String, paper: String, data: String, date: Date) {
        (filmRebateStyle, galleryWhiteBorder, exifPlaqueEnabled,
         currentFilmName, currentPaperName, shootingDataText, dateStampDate)
    }

    // MARK: - no-effect (raw photograph) preview & export

    /// Draw the photograph itself on the canvas, skipping the film engine.
    private func renderNoEffect(device: MTLDevice, renderer: CanvasRenderer) {
        let grade = currentGrade
        var texture: MTLTexture?
        if !grade.isIdentity {
            if let data = originalData,
               let cg = Self.originalCGImage(data: data, maxLongEdge: ImageDecoder.previewLongEdge) {
                let geometry = PostGrade.geometry(cgImage: cg, grade: grade)
                let graded = PostGrade.apply(cgImage: geometry, grade: grade)
                texture = Self.makeTexture(device: device, cgImage: graded)
                histogram = PostGrade.histogram(of: graded)
            }
        } else {
            if noEffectTexture == nil, let data = originalData {
                noEffectTexture = Self.makeOriginalTexture(device: device, data: data,
                                                           maxLongEdge: ImageDecoder.previewLongEdge)
            }
            texture = noEffectTexture
            histogram = .empty
        }
        guard let texture else {
            state = .failed("无法读取原始照片")
            statusText = "无法读取原始照片"
            return
        }
        renderer.setTexture(texture)
        renderedTexture = texture
        renderIdentity = UUID().uuidString
        lastRenderMs = 0
        state = .ready
        statusText = "无效果 · 原始照片"
    }

    /// Export the photograph untouched when "无效果" is selected.
    private func exportOriginal() async {
        guard let data = originalData else {
            statusText = "还没有可导出的照片"
            return
        }
        state = .importing
        statusText = "正在导出原始照片…"
        do {
            let boxed: CGImageBox = try await Task.detached(priority: .userInitiated) {
                CGImageBox(image: Self.originalCGImage(data: data, maxLongEdge: nil))
            }.value
            guard let cgImage = boxed.image else { throw ExportError.encodingFailed }
            let finish = frameFinishSnapshot()
            let exportGrade = currentGrade
            let jpegURL = try await Task.detached(priority: .userInitiated) {
                let geometry = PostGrade.geometry(cgImage: cgImage, grade: exportGrade)
                let graded = PostGrade.apply(cgImage: geometry, grade: exportGrade)
                let framed = FilmRebateRenderer.compose(
                    image: graded, style: finish.style,
                    whiteBorder: finish.white, exifPlaque: finish.plaque,
                    filmName: finish.film, paperName: finish.paper,
                    shootingData: finish.data, date: finish.date)
                return try Self.writeJPEG(from: framed)
            }.value
            try await PhotoLibrary.saveJPEG(at: jpegURL)
            statusText = String(format: "已导出原始照片 %d×%d 到相册", cgImage.width, cgImage.height)
            state = .ready
        } catch {
            state = .failed(error.localizedDescription)
            statusText = "导出失败"
        }
    }

    /// Decode the photograph at `maxLongEdge` (or full size when nil), with
    /// its EXIF orientation baked in. CoreGraphics does the colour management
    /// to sRGB; no film engine is involved.
    private nonisolated static func originalCGImage(data: Data, maxLongEdge: Int?) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        var maxPixel = maxLongEdge ?? 0
        if maxPixel == 0,
           let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
            let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
            maxPixel = max(w, h)
        }
        var options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        if maxPixel > 0 { options[kCGImageSourceThumbnailMaxPixelSize] = maxPixel }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// Turn the original photograph into a BGRA texture the canvas can draw:
    /// sRGB encoded, aspect fit, zoomable like any other preview.
    private nonisolated static func makeOriginalTexture(device: MTLDevice, data: Data,
                                                        maxLongEdge: Int) -> MTLTexture? {
        guard let cg = originalCGImage(data: data, maxLongEdge: maxLongEdge) else { return nil }
        return makeTexture(device: device, cgImage: cg)
    }

    /// Upload any CGImage as a BGRA8 texture the canvas can draw.
    private nonisolated static func makeTexture(device: MTLDevice, cgImage cg: CGImage) -> MTLTexture? {
        let width = cg.width
        let height = cg.height
        guard width > 0, height > 0 else { return nil }
        let bytesPerRow = width * 4
        var buffer = [UInt8](repeating: 0, count: bytesPerRow * height)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let info = CGImageAlphaInfo.noneSkipFirst.rawValue
            | CGBitmapInfo.byteOrder32Little.rawValue
        guard let context = CGContext(data: &buffer, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                                      space: colorSpace, bitmapInfo: info) else { return nil }
        context.interpolationQuality = .high
        context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                                                                  width: width, height: height,
                                                                  mipmapped: false)
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        buffer.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                texture.replace(region: MTLRegionMake2D(0, 0, width, height),
                                mipmapLevel: 0, withBytes: base, bytesPerRow: bytesPerRow)
            }
        }
        return texture
    }

    /// Write the engine's 16-bit sRGB image as a JPEG.
    ///
    /// `cgImage` already owns the engine rows through its data provider, so
    /// ImageIO can encode straight from those pixels. The previous path read
    /// the Metal texture into a CPU array and converted every pixel to RGBA8;
    /// that array, plus the 8-bit Data buffer, was roughly 500 MB at 24 MP and
    /// was the cause of the export-time jetsam kills.
    private nonisolated static func writeJPEG(from cgImage: CGImage) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("OnePhoto-\(UUID().uuidString).jpg")
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL,
                                                                 UTType.jpeg.identifier as CFString,
                                                                 1, nil) else {
            throw ExportError.encodingFailed
        }
        let properties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.92
        ]
        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: url)
            throw ExportError.encodingFailed
        }
        return url
    }

}

/// RAW 原始文件字节（ARW/CR3/DNG…）。优先按 `rawImage` 取原始数据；普通照片
/// 回退到 `image`。`PhotosPickerItem.loadTransferable(type: Data.self)` 对于
/// RAW 只能拿到渲染后的位图，拿不到原始字节，所以这里用自定义 Transferable。
///
/// The `importedContentType:` label is the one this SDK expects; the older
/// `importedAs:` is not a parameter of `DataRepresentation` any more, and
/// writing it is a compile error rather than a deprecation.
/// Carries a decoded CGImage out of a detached task under Swift 6's
/// sendability checks.
private struct CGImageBox: @unchecked Sendable {
    let image: CGImage?
}

struct PickedImageData: Transferable {
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(importedContentType: .rawImage) { Self(data: $0) }
        DataRepresentation(importedContentType: .image) { Self(data: $0) }
    }
}

/// Saving to the photo library, with the permission the app needs.
enum PhotoLibrary {
    /// Ask for permission and save.
    static func saveJPEG(at url: URL) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw ExportError.permissionDenied
        }
        defer { try? FileManager.default.removeItem(at: url) }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.forAsset()
                .addResource(with: .photo, fileURL: url, options: nil)
        }
    }
}

enum ExportError: Error, CustomStringConvertible {
    case permissionDenied
    case encodingFailed
    var description: String {
        switch self {
        case .permissionDenied: "没有相册写入权限，请在系统设置里允许"
        case .encodingFailed: "照片编码失败，无法导出 JPEG"
        }
    }
}
