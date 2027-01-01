//  FolioStudio.swift — the photo-book studio: the Folio home (featured edition
//  + 44-edition library), the draft screen (pick an edition first, then add
//  photos / try samples / swap template, then create), the shelf of saved
//  books, and the 3D reader/editor with its panels.

import SwiftUI
import UIKit

// MARK: - theme

enum FolioTheme {
    static let bg = Color(red: 0.055, green: 0.055, blue: 0.063)
    static let panel = Color(red: 0.098, green: 0.098, blue: 0.110)
    static let card = Color(red: 0.137, green: 0.137, blue: 0.153)
    static let line = Color.white.opacity(0.09)
    static let text = Color.white.opacity(0.94)
    static let dim = Color.white.opacity(0.52)
    static let accent = Color(red: 0.87, green: 0.72, blue: 0.47)
}

/// Light "paper on a cutting mat" theme for the Folio home and shelf pages —
/// the 3D book covers stand on a gridded sheet with soft daylight shadows.
enum FolioPaperTheme {
    static let background = Color(red: 0.968, green: 0.964, blue: 0.953)
    static let ink = Color(red: 0.105, green: 0.105, blue: 0.115)
    static let dim = Color(red: 0.105, green: 0.105, blue: 0.115).opacity(0.46)
}

/// Slightly tilted graph-paper sheet behind the 3D books.
struct FolioGridPaper: View {
    var body: some View {
        Canvas { context, size in
            var path = Path()
            let step: CGFloat = 26
            var x: CGFloat = 0
            while x <= size.width + step {
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: size.height))
                x += step
            }
            var y: CGFloat = 0
            while y <= size.height + step {
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: size.width, y: y))
                y += step
            }
            context.stroke(path, with: .color(Color.black.opacity(0.042)), lineWidth: 0.55)
        }
        .background(FolioPaperTheme.background)
    }
}

private func folioShade(_ rgb: UInt32, _ k: CGFloat) -> Color {
    let r = min(1, max(0, CGFloat((rgb >> 16) & 0xff) / 255 * k))
    let g = min(1, max(0, CGFloat((rgb >> 8) & 0xff) / 255 * k))
    let b = min(1, max(0, CGFloat(rgb & 0xff) / 255 * k))
    return Color(red: Double(r), green: Double(g), blue: Double(b))
}

/// A hardback photo book standing up in perspective: page block behind the
/// cover, a spine on the left and a soft contact shadow on the paper.
private struct Folio3DBook: View {
    let book: PhotoBook
    var width: CGFloat = 138

    var body: some View {
        let w = width
        let h = w / 0.75
        let spineW = max(5, w * 0.062)
        let paperColor = book.coverPaper
        let dark = folioShade(paperColor, 0.70)
        let mid = folioShade(paperColor, 0.94)
        let light = folioShade(paperColor, 1.08)
        let angle: Double = -13
        ZStack {
            // Contact shadow under the standing book.
            Ellipse()
                .fill(Color.black.opacity(0.20))
                .frame(width: w * 1.04, height: h * 0.105)
                .blur(radius: 9)
                .offset(x: w * 0.04, y: h * 0.50)

            // Page block: the thick cream slab behind the cover.
            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .fill(LinearGradient(colors: [Color(white: 0.995), Color(white: 0.86),
                                               Color(white: 0.965), Color(white: 0.82)],
                                     startPoint: .top, endPoint: .bottom))
                .frame(width: w * 0.985, height: h * 0.99)
                .overlay(alignment: .trailing) {
                    VStack(spacing: 1.4) {
                        ForEach(0..<20, id: \.self) { _ in
                            Rectangle().fill(Color.black.opacity(0.055)).frame(height: 0.5)
                        }
                    }
                    .padding(.vertical, 4)
                    .padding(.trailing, 1.2)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .stroke(Color.black.opacity(0.10), lineWidth: 0.5)
                }
                .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), perspective: 0.55)
                .offset(x: w * 0.048, y: h * 0.018)

            // Spine along the left edge.
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(LinearGradient(colors: [dark, mid, dark.opacity(0.92)],
                                     startPoint: .leading, endPoint: .trailing))
                .frame(width: spineW, height: h * 0.992)
                .overlay {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .stroke(Color.black.opacity(0.16), lineWidth: 0.4)
                }
                .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), perspective: 0.55)
                .offset(x: -(w / 2) - spineW * 0.20, y: h * 0.010)

            // Front cover artwork.
            FolioThumb(book: book, index: 0, width: w * 1.9)
                .frame(width: w, height: h)
                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                .overlay {
                    LinearGradient(stops: [
                        .init(color: .black.opacity(0.20), location: 0.00),
                        .init(color: .black.opacity(0.03), location: 0.08),
                        .init(color: .clear, location: 0.55),
                        .init(color: .white.opacity(0.10), location: 1.00),
                    ], startPoint: .leading, endPoint: .trailing)
                    .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .stroke(Color.black.opacity(0.12), lineWidth: 0.5)
                }
                .shadow(color: .black.opacity(0.30), radius: 11, x: w * 0.055, y: h * 0.055)
                .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), perspective: 0.55)
        }
        .frame(width: w + spineW + w * 0.08, height: h + h * 0.16)
    }
}

enum FolioRoute: Equatable {
    case home, shelf, draft, editor
}

// MARK: - planner

enum FolioPlanner {
    /// Chunks photos into pages following the edition's leaf rhythm.
    static func pages(photos: [BookPhoto], edition: FolioEdition?, startPage: Int = 0) -> [BookPage] {
        guard !photos.isEmpty else { return [] }
        var out: [BookPage] = []
        var idx = 0
        var no = startPage
        while idx < photos.count {
            let recipe = edition?.leaf(no) ?? "window"
            let cap = max(1, LeafRecipe.capacity(recipe))
            let take = min(cap, photos.count - idx)
            out.append(BookPage(layout: .edition, photos: Array(photos[idx..<(idx + take)]), id: UUID().uuidString))
            idx += take
            no += 1
        }
        return out
    }
}

// MARK: - studio model

@MainActor
final class FolioStudioModel: ObservableObject {
    @Published var route: FolioRoute = .home
    @Published var books: [PhotoBook] = []
    @Published var book: PhotoBook? = nil
    @Published var sample = false
    @Published var spread: Int = 0
    @Published var turningBusy = false
    @Published var busy = false
    @Published var toast: String? = nil
    @Published var exportProgress: Double? = nil

    // draft (pick edition -> add photos -> create)
    @Published var draftEdition: FolioEdition? = nil
    @Published var draftPhotos: [BookPhoto] = []
    @Published var draftBinding: BookBinding = .cloth
    @Published var showPicker = false
    @Published var pickerTarget: PickerTarget = .draft
    @Published var showName = false
    @Published var favorites: Set<String> = []
    @Published var filter: String? = nil

    enum PickerTarget { case draft, editor }

    let stage = FolioStage()

    private var turnTask: Task<Void, Never>?
    private var prewarmTask: Task<Void, Never>?

    init() {
        books = FolioStore.shared.books
    }

    // MARK: navigation

    func goHome() {
        route = .home
    }

    func goShelf() {
        reload()
        route = .shelf
    }

    func reload() {
        books = FolioStore.shared.books
    }

    /// Kept for call-site compatibility: page bitmaps are cached by the book's
    /// content signature (FolioRenderCache), so nothing needs clearing here.
    func invalidate() {}

    /// Renders the spread around `index` (plus the next spread) off the main
    /// thread so turning pages never has to rasterise on the main thread.
    func prewarm(_ b: PhotoBook, around index: Int, width: CGFloat = 560) {
        let list = FolioReadingPages.spreads(Array(0...max(0, b.pages.count)))
        guard !list.isEmpty else { return }
        var want: Set<Int> = [0]
        for off in 0...2 {
            let i = index + off
            if i >= 0, i < list.count {
                let p = list[i]
                if let l = p.left { want.insert(l) }
                if let r = p.right { want.insert(r) }
            }
        }
        let ids = want.filter { $0 >= 0 && $0 <= b.pages.count }.sorted()
        let book = b
        prewarmTask?.cancel()
        prewarmTask = Task.detached(priority: .utility) {
            FolioRenderCache.shared.prewarm(book: book, indexes: ids, width: width)
        }
    }

    // MARK: draft

    var draftBook: PhotoBook {
        guard let ed = draftEdition else { return PhotoBook() }
        var b = ed.specimen()
        b.binding = draftBinding
        b.coverMaterial = draftBinding == .cloth ? .cloth : .paper
        if !draftPhotos.isEmpty {
            var rest = draftPhotos
            b.cover = rest.removeFirst()
            b.pages = FolioPlanner.pages(photos: rest, edition: ed)
        }
        return b
    }

    var draftHasPhotos: Bool { !draftPhotos.isEmpty }

    func openDraft(_ ed: FolioEdition, pickNow: Bool = false) {
        draftEdition = ed
        draftPhotos = []
        draftBinding = ed.binding
        invalidate()
        route = .draft
        presentDraft()
        if pickNow {
            pickerTarget = .draft
            showPicker = true
        }
    }

    func draftSwapEdition(_ ed: FolioEdition) {
        draftEdition = ed
        invalidate()
        presentDraft()
    }

    func addDraftPhotos(_ images: [UIImage]) {
        var photos: [BookPhoto] = []
        for img in images {
            if let p = FolioStore.shared.importImage(img) { photos.append(p) }
        }
        guard !photos.isEmpty else {
            toast = "没有可用图片"
            return
        }
        draftPhotos = photos
        invalidate()
        presentDraft()
    }

    func draftUseSamples() {
        let names = FolioSamples.names
        var list: [String] = []
        if let img = draftEdition?.image, names.contains(img) { list.append(img) }
        for n in names where !list.contains(n) { list.append(n) }
        var photos: [BookPhoto] = []
        for n in list.prefix(9) {
            photos.append(FolioStore.shared.sample(n))
        }
        draftPhotos = photos
        invalidate()
        presentDraft()
    }

    func createFromDraft(title: String, subtitle: String, binding: BookBinding, empty: Bool) {
        guard let ed = draftEdition else { return }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var b: PhotoBook
        if empty || draftPhotos.isEmpty {
            b = PhotoBook(title: name.isEmpty ? ed.title : name, subtitle: subtitle)
            b.installEdition(ed)
            b.binding = binding
            b.coverMaterial = binding == .cloth ? .cloth : .paper
            b.cover = nil
            b.pages = (0..<6).map { i in
                BookPage(layout: .edition, photos: [], id: "p\(i)_\(UUID().uuidString)")
            }
        } else {
            var rest = draftPhotos
            let cover = rest.removeFirst()
            b = PhotoBook(title: name.isEmpty ? ed.title : name, subtitle: subtitle, cover: cover)
            b.installEdition(ed)
            b.binding = binding
            b.coverMaterial = binding == .cloth ? .cloth : .paper
            b.pages = FolioPlanner.pages(photos: rest, edition: ed)
        }
        FolioStore.shared.save(b)
        books = FolioStore.shared.books
        open(b)
    }

    // MARK: editor

    var spreads: [FolioReadingPages] {
        guard let b = book else { return [] }
        return FolioReadingPages.spreads(Array(0...max(0, b.pages.count)))
    }

    var spreadLabel: String {
        let list = spreads
        guard spread >= 0, spread < list.count else { return "" }
        let p = list[spread]
        if p.closed { return "封面" }
        switch (p.left, p.right) {
        case let (l?, r?): return "第 \(l)–\(r) 页"
        case let (nil, r?): return "第 \(r) 页"
        case let (l?, nil): return "第 \(l) 页"
        default: return ""
        }
    }

    func open(_ b: PhotoBook, sample: Bool = false) {
        turnTask?.cancel()
        book = b
        self.sample = sample
        spread = 0
        turningBusy = false
        invalidate()
        route = .editor
        _ = cg(0, of: b)
        if b.pages.count >= 1 { _ = cg(1, of: b) }
        present()
        prewarm(b, around: 0)
    }

    func closeEditor() {
        turnTask?.cancel()
        book = nil
        sample = false
        invalidate()
        reload()
        route = .shelf
    }

    func mutate(_ f: (inout PhotoBook) -> Void) {
        guard var b = book else { return }
        f(&b)
        book = b
        invalidate()
        if !sample {
            FolioStore.shared.save(b)
            books = FolioStore.shared.books
        }
        if spread >= spreads.count { spread = max(0, spreads.count - 1) }
        _ = cg(0, of: b)
        present()
        prewarm(b, around: spread)
    }

    func appendPhotosToBook(_ images: [UIImage]) {
        guard var b = book else { return }
        var photos: [BookPhoto] = []
        for img in images {
            if let p = FolioStore.shared.importImage(img) { photos.append(p) }
        }
        guard !photos.isEmpty else {
            toast = "没有可用图片"
            return
        }
        let start = b.pages.count
        b.pages.append(contentsOf: FolioPlanner.pages(photos: photos, edition: b.edition, startPage: start))
        book = b
        invalidate()
        if !sample {
            FolioStore.shared.save(b)
            books = FolioStore.shared.books
        }
        _ = cg(0, of: b)
        present()
        prewarm(b, around: spread)
        toast = "已添加 \(photos.count) 张照片"
    }

    func delete(_ b: PhotoBook) {
        FolioStore.shared.remove(b.id)
        books = FolioStore.shared.books
        if book?.id == b.id { closeEditor() }
    }

    // MARK: picker

    func handlePick(ids: [UUID], model: ViewModel) {
        guard !ids.isEmpty, !busy else { return }
        busy = true
        let target = pickerTarget
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            let images = await model.loadPrintImages(ids: ids)
            if target == .draft {
                self.addDraftPhotos(images)
            } else {
                self.appendPhotosToBook(images)
            }
            self.busy = false
        }
    }

    // MARK: page bitmaps

    private func cg(_ index: Int, of b: PhotoBook, width: CGFloat = 560) -> CGImage? {
        FolioRenderCache.shared.image(book: b, index: index, width: width).cgImage
    }

    private func page(_ i: Int?, of b: PhotoBook) -> CGImage? {
        guard let i = i else { return nil }
        return cg(i, of: b)
    }

    // MARK: rendering state

    func presentDraft() {
        let b = draftBook
        render(b, spreadIndex: 0, turning: false, to: nil, progress: 0, direction: 1,
               insetTop: 64, insetBottom: 318)
        prewarm(b, around: 0)
    }

    func present(turning: Bool = false, to: FolioReadingPages? = nil, progress: Float = 0, direction: Int = 1) {
        guard let b = book else { return }
        render(b, spreadIndex: spread, turning: turning, to: to, progress: progress, direction: direction,
               insetTop: 52, insetBottom: 150)
    }

    private func render(_ b: PhotoBook, spreadIndex: Int, turning: Bool, to: FolioReadingPages?,
                        progress: Float, direction: Int, insetTop: Float, insetBottom: Float) {
        let list = FolioReadingPages.spreads(Array(0...max(0, b.pages.count)))
        guard !list.isEmpty else { return }
        let from = list[min(max(spreadIndex, 0), list.count - 1)]

        let st = FolioRenderState()
        st.surface = b.surface
        st.deskColor = b.deskColor
        st.binding = b.binding
        st.coverMaterial = b.coverMaterial
        let sampleIndex = (from.right ?? 1) - 1
        let samplePage: BookPage? = (sampleIndex >= 0 && sampleIndex < b.pages.count) ? b.pages[sampleIndex] : nil
        st.paperMaterial = samplePage.map { b.material($0) } ?? b.material
        st.coverColor = b.coverPaper
        st.paperColor = samplePage.map { b.paper($0) } ?? b.style.paper
        st.insetTop = insetTop
        st.insetBottom = insetBottom
        st.single = false
        st.totalSheets = max(1, (b.pages.count + 1) / 2)
        st.coverBitmap = cg(0, of: b)
        st.fromLeft = page(from.left, of: b)
        st.fromRight = page(from.right, of: b)
        st.fromClosed = from.closed
        st.fromLeftSheets = from.leftSheets
        st.fromRightSheets = from.rightSheets
        st.turning = turning
        if let to = to {
            st.toLeft = page(to.left, of: b)
            st.toRight = page(to.right, of: b)
            st.toClosed = to.closed
            st.toLeftSheets = to.leftSheets
            st.toRightSheets = to.rightSheets
        }
        st.progress = progress
        st.direction = direction
        st.flat = 0
        stage.present(st)
    }

    // MARK: page turns

    func turn(_ delta: Int) {
        go(spread + delta)
    }

    func go(_ target: Int) {
        guard let b = book, !turningBusy else { return }
        let list = spreads
        guard target >= 0, target < list.count, target != spread else { return }
        let from = list[spread]
        let to = list[target]
        let dir = target > spread ? 1 : -1
        _ = cg(0, of: b)
        _ = page(from.left, of: b); _ = page(from.right, of: b)
        _ = page(to.left, of: b); _ = page(to.right, of: b)
        prewarm(b, around: target)

        turningBusy = true
        let duration = 0.22 + Double(b.binding.settleTime) * 0.9
        turnTask?.cancel()
        turnTask = Task { @MainActor [weak self] in
            guard let self = self else { return }
            let start = Date()
            while !Task.isCancelled {
                let t = min(1, Date().timeIntervalSince(start) / duration)
                self.present(turning: true, to: to, progress: Float(Self.ease(t)), direction: dir)
                if t >= 1 { break }
                try? await Task.sleep(for: .milliseconds(16))
            }
            if Task.isCancelled { return }
            self.spread = target
            self.turningBusy = false
            self.present()
        }
    }

    /// cubic-bezier(0.28, 0, 0.16, 1) — the settle curve of the original pager.
    static func ease(_ t: Double) -> Double {
        let x1 = 0.28, y1 = 0.0, x2 = 0.16, y2 = 1.0
        var lo = 0.0, hi = 1.0, u = t
        for _ in 0..<18 {
            u = (lo + hi) * 0.5
            if bez(u, x1, x2) < t { lo = u } else { hi = u }
        }
        return bez(u, y1, y2)
    }

    private static func bez(_ t: Double, _ a: Double, _ b: Double) -> Double {
        let mt = 1 - t
        return 3 * mt * mt * t * a + 3 * mt * t * t * b + t * t * t
    }

    // MARK: export

    func exportAll() async {
        guard let b = book, exportProgress == nil else { return }
        exportProgress = 0
        let total = b.pages.count + 1
        let art = FolioArt(book: b)
        var saved = 0
        for i in 0..<total {
            let img = art.render(index: i, width: 1400)
            do {
                try await PhotoLibrary.saveImage(img)
                saved += 1
            } catch {
                break
            }
            exportProgress = Double(i + 1) / Double(total)
            await Task.yield()
        }
        exportProgress = nil
        toast = "已导出 \(saved)/\(total) 页到相册"
    }

    func showToast(_ s: String) {
        toast = s
    }
}

// MARK: - root screen

struct FolioStudioScreen: View {
    @EnvironmentObject private var appModel: ViewModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var studio = FolioStudioModel()

    var body: some View {
        ZStack {
            if studio.route == .home || studio.route == .shelf {
                FolioGridPaper().ignoresSafeArea()
            } else {
                FolioTheme.bg.ignoresSafeArea()
            }

            if showsCanvas {
                FolioBookCanvas(stage: studio.stage)
                    .ignoresSafeArea()
                if let err = studio.stage.errorText {
                    VStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(FolioTheme.accent)
                        Text("3D 渲染不可用")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(FolioTheme.text)
                        Text(err)
                            .font(.system(size: 10))
                            .foregroundStyle(FolioTheme.dim)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 30)
                    }
                }
            }

            switch studio.route {
            case .home:
                FolioHomeView(studio: studio, dismiss: { dismiss() })
            case .shelf:
                FolioShelfView(studio: studio, dismiss: { dismiss() })
            case .draft:
                FolioDraftView(studio: studio)
            case .editor:
                FolioEditorView(studio: studio)
            }

            if studio.busy {
                ZStack {
                    Color.black.opacity(0.35).ignoresSafeArea()
                    VStack(spacing: 10) {
                        ProgressView().tint(FolioTheme.accent)
                        Text("正在整理照片…")
                            .font(.system(size: 12))
                            .foregroundStyle(FolioTheme.text)
                    }
                    .padding(22)
                    .background(FolioTheme.panel, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }

            if let t = studio.toast {
                VStack {
                    Spacer()
                    Text(t)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(Color.black.opacity(0.72), in: Capsule())
                        .padding(.bottom, 96)
                }
                .allowsHitTesting(false)
                .task(id: t) {
                    try? await Task.sleep(for: .seconds(2))
                    if studio.toast == t { studio.toast = nil }
                }
            }
        }
        .preferredColorScheme(studio.route == .home || studio.route == .shelf ? .light : .dark)
        .onAppear { studio.reload() }
        .sheet(isPresented: $studio.showPicker) {
            FolioLibraryPicker(photos: appModel.library) { ids in
                studio.handlePick(ids: ids, model: appModel)
            }
            .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $studio.showName) {
            FolioNameSheet(studio: studio)
                .presentationDetents([.height(430)])
                .presentationDragIndicator(.visible)
                .presentationBackground(FolioTheme.panel)
                .presentationCornerRadius(22)
                .preferredColorScheme(.dark)
        }
    }

    private var showsCanvas: Bool {
        studio.route == .draft || studio.route == .editor
    }
}

// MARK: - thumbnail

@MainActor
struct FolioThumb: View {
    let book: PhotoBook
    let index: Int
    let width: CGFloat
    @State private var image: UIImage?
    @State private var loadedKey: String = ""

    private var key: String {
        var k = "\(book.id)#\(index)#\(Int(width))#\(book.editionID ?? "")#\(book.coverLayout.rawValue)#"
        k += "\(book.templateKind)#\(book.coverPaper)#\(book.paperColor ?? 0)#\(book.coverMaterial.rawValue)#"
        k += "\(book.material.rawValue)#\(book.title)#\(book.subtitle)#\(book.cover?.image ?? "")#\(book.binding.rawValue)#"
        if index > 0, index - 1 < book.pages.count {
            let p = book.pages[index - 1]
            k += "#\(p.photos.map { $0.image }.joined(separator: ","))#\(p.caption)#\(p.layout.rawValue)#\(p.autoLeaf ?? "")"
        }
        return k
    }

    var body: some View {
        ZStack {
            if let image = image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(FolioTheme.card)
            }
        }
        .onAppear { load() }
        .onChange(of: key) { _, _ in load() }
    }

    private func load() {
        guard loadedKey != key else { return }
        loadedKey = key
        let b = book, idx = index, w = width
        if let hit = FolioRenderCache.shared.cached(book: b, index: idx, width: w) {
            image = hit
            return
        }
        if image != nil { image = nil }
        let k = key
        Task.detached(priority: .userInitiated) {
            let box = FolioBox(FolioRenderCache.shared.image(book: b, index: idx, width: w))
            await MainActor.run {
                if loadedKey == k { image = box.value }
            }
        }
    }
}

// MARK: - home (Folio)

private struct FolioHomeView: View {
    @ObservedObject var studio: FolioStudioModel
    let dismiss: () -> Void

    private var featured: FolioEdition? {
        FolioCatalog.items.first(where: { studio.favorites.contains($0.id) }) ?? FolioCatalog.items.first
    }

    private var shown: [FolioEdition] {
        let all = FolioCatalog.items
        guard let f = studio.filter else { return all }
        if f == "star" { return all.filter { studio.favorites.contains($0.id) } }
        return all.filter { $0.section == f }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 8)
            filterRail
                .padding(.bottom, 2)
            if shown.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "star")
                        .font(.system(size: 24, weight: .light))
                        .foregroundStyle(FolioPaperTheme.dim)
                    Text("还没有收藏的版式")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(FolioPaperTheme.dim)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 14),
                                        GridItem(.flexible(), spacing: 14)],
                              spacing: 20) {
                        ForEach(shown) { ed in
                            editionCell(ed)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 40)
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(FolioPaperTheme.ink)
                    .frame(width: 38, height: 38)
                    .background(Color.white, in: Circle())
                    .shadow(color: .black.opacity(0.14), radius: 8, x: 0, y: 3)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("返回工具箱")

            Text("Folio")
                .font(.system(size: 31, weight: .bold, design: .serif))
                .foregroundStyle(FolioPaperTheme.ink)

            Spacer(minLength: 6)

            HStack(spacing: 0) {
                Button {
                    autoCompose()
                } label: {
                    Text("自动成册")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(FolioPaperTheme.ink)
                        .padding(.horizontal, 13)
                        .frame(height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Rectangle()
                    .fill(FolioPaperTheme.ink.opacity(0.14))
                    .frame(width: 1, height: 18)

                Button {
                    studio.goShelf()
                } label: {
                    Text(studio.books.isEmpty ? "书架" : "书架 · \(studio.books.count)")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(FolioPaperTheme.ink)
                        .padding(.horizontal, 13)
                        .frame(height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .background(Color.white, in: Capsule())
            .shadow(color: .black.opacity(0.12), radius: 10, x: 0, y: 4)
        }
    }

    private func autoCompose() {
        guard let ed = featured else { return }
        studio.openDraft(ed, pickNow: true)
    }

    private var filterRail: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                filterChip("全部", nil)
                filterChip("收藏", "star")
                ForEach(FolioCatalog.sections, id: \.id) { s in
                    filterChip(s.title, s.id)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func filterChip(_ title: String, _ key: String?) -> some View {
        let on = studio.filter == key
        return Button {
            studio.filter = key
        } label: {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(on ? Color.white : FolioPaperTheme.ink.opacity(0.72))
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(on ? FolioPaperTheme.ink : Color.white.opacity(0.86), in: Capsule())
                .overlay {
                    Capsule().stroke(FolioPaperTheme.ink.opacity(on ? 0 : 0.10), lineWidth: 1)
                }
        }
        .buttonStyle(.plain)
    }

    private func editionCell(_ ed: FolioEdition) -> some View {
        let fav = studio.favorites.contains(ed.id)
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                studio.openDraft(ed)
            } label: {
                Folio3DBook(book: ed.specimen(), width: 138)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.plain)

            HStack(alignment: .top, spacing: 6) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(ed.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(FolioPaperTheme.ink)
                        .lineLimit(1)
                    Text("\(FolioCatalog.sectionTitle(ed.section)) · \(ed.binding.title)")
                        .font(.system(size: 11))
                        .foregroundStyle(FolioPaperTheme.dim)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Menu {
                    Button {
                        studio.openDraft(ed)
                    } label: {
                        Label("用此版式成册", systemImage: "book.closed")
                    }
                    Button {
                        studio.open(ed.specimen(), sample: true)
                    } label: {
                        Label("翻看样书", systemImage: "book.pages")
                    }
                    Button {
                        toggleStar(ed.id)
                    } label: {
                        Label(fav ? "取消收藏" : "收藏", systemImage: fav ? "star.slash" : "star")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(FolioPaperTheme.dim)
                        .frame(width: 28, height: 28)
                        .background(Color.white.opacity(0.92), in: Circle())
                        .shadow(color: .black.opacity(0.10), radius: 4, x: 0, y: 2)
                }
            }
        }
    }

    private func toggleStar(_ id: String) {
        if studio.favorites.contains(id) { studio.favorites.remove(id) } else { studio.favorites.insert(id) }
    }
}

private func paletteDots(_ colors: [UInt32]) -> some View {
    HStack(spacing: 4) {
        ForEach(Array(colors.prefix(3).enumerated()), id: \.offset) { _, c in
            Circle()
                .fill(Color(uiColor: folioColor(c)))
                .frame(width: 8, height: 8)
                .overlay(Circle().stroke(Color.white.opacity(0.25), lineWidth: 0.5))
        }
    }
}

// MARK: - draft (pick edition first, then add photos)

private struct FolioDraftView: View {
    @ObservedObject var studio: FolioStudioModel
    @State private var showTemplates = false

    private var ed: FolioEdition? { studio.draftEdition }

    var body: some View {
        VStack(spacing: 0) {
            header
            Spacer(minLength: 0)
            infoRow
            strip
            dock
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button {
                studio.goHome()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(FolioTheme.text)
                    .frame(width: 36, height: 36)
                    .background(Color.black.opacity(0.35), in: Circle())
            }
            Text(ed?.title ?? "照片书")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(FolioTheme.text)
                .lineLimit(1)
            Spacer()
            if let ed = ed {
                Button {
                    if studio.favorites.contains(ed.id) { studio.favorites.remove(ed.id) } else { studio.favorites.insert(ed.id) }
                } label: {
                    Text(studio.favorites.contains(ed.id) ? "★ 已收藏" : "☆ 收藏")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(studio.favorites.contains(ed.id) ? FolioTheme.accent : FolioTheme.text)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(Color.black.opacity(0.35), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
    }

    private var infoRow: some View {
        HStack(spacing: 8) {
            Text(infoText)
                .font(.system(size: 12, weight: studio.draftHasPhotos ? .semibold : .regular))
                .foregroundStyle(studio.draftHasPhotos ? FolioTheme.text : FolioTheme.dim)
            if let ed = ed { paletteDots([ed.cover, ed.paper, ed.ink]) }
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
        .background(Color.black.opacity(0.4), in: Capsule())
        .frame(maxWidth: .infinity)
    }

    private var infoText: String {
        guard let ed = ed else { return "" }
        let b = studio.draftBook
        if studio.draftHasPhotos {
            return "\(ed.title) · \(b.pages.count) 页 · \(studio.draftBinding.title)"
        }
        return "轻点书本 3D 试翻样书 · \(studio.draftBinding.title)"
    }

    private var strip: some View {
        let b = studio.draftBook
        let count = min(5, max(0, b.pages.count))
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("内页版式预览")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(FolioTheme.text)
                Spacer()
                Text("共 \(b.pages.count) 页 · 轻点试翻")
                    .font(.system(size: 11))
                    .foregroundStyle(FolioTheme.dim)
            }
            .padding(.horizontal, 20)
            if count > 0 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(1...count, id: \.self) { pi in
                            Button {
                                studio.open(b, sample: true)
                            } label: {
                                VStack(spacing: 5) {
                                    FolioThumb(book: b, index: pi, width: 130)
                                        .frame(width: 68, height: 91)
                                        .background(FolioTheme.card, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    Text(String(format: "%02d", pi))
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(FolioTheme.dim)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 20)
                }
            }
        }
        .padding(.top, 14)
        .padding(.bottom, 12)
    }

    private var dock: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                dockButton("选择照片", primary: true) {
                    studio.pickerTarget = .draft
                    studio.showPicker = true
                }
                dockButton("用样片试做", primary: false) {
                    studio.draftUseSamples()
                }
                dockButton("换模板", primary: false) {
                    showTemplates = true
                }
            }
            Button {
                studio.showName = true
            } label: {
                Text(studio.draftHasPhotos ? "设置书名并创建" : "创建空白书")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(FolioTheme.bg)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(FolioTheme.accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 20)
        .background(
            LinearGradient(colors: [FolioTheme.bg.opacity(0), FolioTheme.bg.opacity(0.9), FolioTheme.bg],
                           startPoint: .top, endPoint: .bottom)
        )
        .sheet(isPresented: $showTemplates) {
            FolioTemplateSheet(studio: studio)
                .presentationDetents([.height(480), .large])
                .presentationDragIndicator(.visible)
                .presentationBackground(FolioTheme.panel)
                .presentationCornerRadius(22)
                .preferredColorScheme(.dark)
        }
    }

    private func dockButton(_ title: String, primary: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(primary ? FolioTheme.bg : FolioTheme.text)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(primary ? FolioTheme.accent : Color.white.opacity(0.10),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - template sheet (draft "换模板")

private struct FolioTemplateSheet: View {
    @ObservedObject var studio: FolioStudioModel
    @Environment(\.dismiss) private var dismiss
    @State private var section: String = FolioCatalog.items.first?.section ?? "voyage"

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: "换模板", subtitle: "44 套印艺版式 · 切换后重新排版")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(FolioCatalog.sections, id: \.id) { s in
                        Button {
                            section = s.id
                        } label: {
                            Text(s.title)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(section == s.id ? FolioTheme.bg : FolioTheme.text)
                                .padding(.horizontal, 13).padding(.vertical, 7)
                                .background(section == s.id ? FolioTheme.accent : Color.white.opacity(0.07), in: Capsule())
                        }
                    }
                }
                .padding(.horizontal, 20)
            }
            .padding(.bottom, 10)
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 12)], spacing: 14) {
                    ForEach(FolioCatalog.items.filter { $0.section == section }) { ed in
                        Button {
                            studio.draftSwapEdition(ed)
                            dismiss()
                        } label: {
                            VStack(spacing: 6) {
                                FolioThumb(book: ed.specimen(), index: 0, width: 150)
                                    .frame(height: 138)
                                    .background(FolioTheme.card, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .stroke(studio.draftEdition?.id == ed.id ? FolioTheme.accent : Color.clear, lineWidth: 2)
                                    )
                                Text(ed.title)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(studio.draftEdition?.id == ed.id ? FolioTheme.accent : FolioTheme.text)
                                    .lineLimit(1)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 30)
            }
        }
    }
}

// MARK: - name sheet

private struct FolioNameSheet: View {
    @ObservedObject var studio: FolioStudioModel
    @Environment(\.dismiss) private var dismiss
    @State private var title: String = ""
    @State private var subtitle: String = ""
    @State private var binding: BookBinding = .cloth

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: "新建照片书", subtitle: studio.draftHasPhotos ? "共 \(studio.draftPhotos.count) 张照片" : "空白书 · 稍后可添加照片")
            VStack(alignment: .leading, spacing: 14) {
                field("书名") {
                    TextField("", text: $title)
                        .textFieldStyle(.plain)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(FolioTheme.text)
                        .padding(.horizontal, 12).padding(.vertical, 11)
                        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                field("副标题或作者") {
                    TextField("", text: $subtitle)
                        .textFieldStyle(.plain)
                        .font(.system(size: 14))
                        .foregroundStyle(FolioTheme.text)
                        .padding(.horizontal, 12).padding(.vertical, 11)
                        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                field("装帧方式") {
                    HStack(spacing: 8) {
                        ForEach(BookBinding.allCases, id: \.self) { b in
                            ChoiceChip(title: b.title, selected: binding == b) { binding = b }
                        }
                    }
                }
                Spacer(minLength: 0)
                HStack(spacing: 10) {
                    Button {
                        dismiss()
                    } label: {
                        Text("取消")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(FolioTheme.text)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    Button {
                        studio.showName = false
                        studio.createFromDraft(title: title, subtitle: subtitle, binding: binding, empty: !studio.draftHasPhotos)
                    } label: {
                        Text("创建并编辑")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(FolioTheme.bg)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(FolioTheme.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 18)
        }
        .onAppear {
            title = studio.draftEdition?.title ?? ""
            subtitle = ""
            binding = studio.draftBinding
        }
    }

    private func field<C: View>(_ label: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.system(size: 11, weight: .medium)).foregroundStyle(FolioTheme.dim)
            content()
        }
    }
}

// MARK: - shelf

private struct FolioShelfView: View {
    @ObservedObject var studio: FolioStudioModel
    let dismiss: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 10)
            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 14),
                                    GridItem(.flexible(), spacing: 14)],
                          spacing: 22) {
                    ForEach(studio.books) { b in
                        bookCell(b)
                    }
                    newBookCard
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 40)
            }
            .scrollIndicators(.hidden)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button {
                    studio.goHome()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(FolioPaperTheme.ink)
                        .frame(width: 38, height: 38)
                        .background(Color.white, in: Circle())
                        .shadow(color: .black.opacity(0.14), radius: 8, x: 0, y: 3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("返回 Folio 首页")

                Spacer()

                HStack(spacing: 0) {
                    Button {
                        importPhotos()
                    } label: {
                        Text("导入")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(FolioPaperTheme.ink)
                            .padding(.horizontal, 14)
                            .frame(height: 40)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Rectangle()
                        .fill(FolioPaperTheme.ink.opacity(0.14))
                        .frame(width: 1, height: 18)

                    Button {
                        studio.goHome()
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(FolioPaperTheme.ink)
                            .padding(.horizontal, 14)
                            .frame(height: 40)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("新建照片书")
                }
                .background(Color.white, in: Capsule())
                .shadow(color: .black.opacity(0.12), radius: 10, x: 0, y: 4)
            }

            Text("我的书架")
                .font(.system(size: 30, weight: .bold))
                .foregroundStyle(FolioPaperTheme.ink)

            Text(studio.books.isEmpty
                 ? "还没有照片书 · 点下方新建开始"
                 : "\(studio.books.count) 本精装照片书 · 长按可管理或移除")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(FolioPaperTheme.dim)
        }
    }

    private func importPhotos() {
        guard let ed = FolioCatalog.items.first(where: { studio.favorites.contains($0.id) })
                ?? FolioCatalog.items.first else { return }
        studio.openDraft(ed, pickNow: true)
    }

    private func bookCell(_ b: PhotoBook) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                studio.open(b)
            } label: {
                Folio3DBook(book: b, width: 138)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button {
                    studio.open(b)
                } label: {
                    Label("打开照片书", systemImage: "book")
                }
                Button(role: .destructive) {
                    studio.delete(b)
                } label: {
                    Label("删除照片书", systemImage: "trash")
                }
            }

            HStack(alignment: .top, spacing: 6) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(b.displayTitle)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(FolioPaperTheme.ink)
                        .lineLimit(1)
                    Text("\(b.pages.count) 页 · \(b.binding.title)")
                        .font(.system(size: 11))
                        .foregroundStyle(FolioPaperTheme.dim)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Menu {
                    Button {
                        studio.open(b)
                    } label: {
                        Label("打开照片书", systemImage: "book")
                    }
                    Button(role: .destructive) {
                        studio.delete(b)
                    } label: {
                        Label("删除照片书", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(FolioPaperTheme.dim)
                        .frame(width: 28, height: 28)
                        .background(Color.white.opacity(0.92), in: Circle())
                        .shadow(color: .black.opacity(0.10), radius: 4, x: 0, y: 2)
                }
            }
        }
    }

    private var newBookCard: some View {
        Button {
            studio.goHome()
        } label: {
            VStack(spacing: 6) {
                Image(systemName: "plus")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(FolioPaperTheme.ink)
                Text("新建照片书")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(FolioPaperTheme.ink)
                Text("44 套版式可选")
                    .font(.system(size: 11))
                    .foregroundStyle(FolioPaperTheme.dim)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 190)
            .background(Color.white.opacity(0.94), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color.black.opacity(0.06), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.08), radius: 12, x: 0, y: 6)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - editor

private enum FolioPanel: String, Identifiable {
    case edition, cover, paper, binding, export
    var id: String { rawValue }
}

private struct FolioEditorView: View {
    @ObservedObject var studio: FolioStudioModel
    @State private var panel: FolioPanel? = nil

    var body: some View {
        ZStack {
            GeometryReader { geo in
                HStack(spacing: 0) {
                    Color.clear
                        .contentShape(Rectangle())
                        .frame(width: geo.size.width * 0.42)
                        .onTapGesture { studio.turn(-1) }
                    Color.clear.frame(width: geo.size.width * 0.16)
                    Color.clear
                        .contentShape(Rectangle())
                        .frame(width: geo.size.width * 0.42)
                        .onTapGesture { studio.turn(1) }
                }
                .frame(maxHeight: .infinity)
            }
            .ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 0)
                bottomBar
            }
        }
        .sheet(item: $panel) { p in
            panelView(p)
                .presentationDetents([.height(p == .export ? 250 : 390), .large])
                .presentationDragIndicator(.visible)
                .presentationBackground(FolioTheme.panel)
                .presentationCornerRadius(22)
                .preferredColorScheme(.dark)
        }
        .onAppear {
            studio.present()
        }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button {
                studio.closeEditor()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(FolioTheme.text)
                    .frame(width: 36, height: 36)
                    .background(Color.black.opacity(0.35), in: Circle())
            }
            Spacer()
            VStack(spacing: 2) {
                Text(studio.book?.displayTitle ?? "")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(FolioTheme.text)
                    .lineLimit(1)
                Text(studio.sample ? "样书预览" : studio.spreadLabel)
                    .font(.system(size: 11))
                    .foregroundStyle(FolioTheme.dim)
            }
            Spacer()
            Button {
                panel = .export
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(FolioTheme.text)
                    .frame(width: 36, height: 36)
                    .background(Color.black.opacity(0.35), in: Circle())
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
    }

    private var bottomBar: some View {
        VStack(spacing: 12) {
            HStack(spacing: 22) {
                Button {
                    studio.turn(-1)
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(studio.spread > 0 ? FolioTheme.text : FolioTheme.dim.opacity(0.4))
                        .frame(width: 34, height: 34)
                        .background(Color.white.opacity(0.07), in: Circle())
                }
                .disabled(studio.spread <= 0 || studio.turningBusy)

                Text(studio.spreadLabel)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(FolioTheme.dim)
                    .frame(minWidth: 78)

                Button {
                    studio.turn(1)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(FolioTheme.text)
                        .frame(width: 34, height: 34)
                        .background(Color.white.opacity(0.07), in: Circle())
                }
                .disabled(studio.spread >= studio.spreads.count - 1 || studio.turningBusy)
            }

            HStack(spacing: 6) {
                toolButton("版式", "square.grid.2x2", .edition)
                toolButton("封面", "book.closed", .cover)
                toolButton("纸张", "doc.plaintext", .paper)
                toolButton("装订", "books.vertical", .binding)
                Button {
                    studio.pickerTarget = .editor
                    studio.showPicker = true
                } label: {
                    toolLabel("加图", "photo.badge.plus")
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.top, 18)
        .padding(.bottom, 22)
        .frame(maxWidth: .infinity)
        .background(
            LinearGradient(colors: [FolioTheme.bg.opacity(0), FolioTheme.bg.opacity(0.85), FolioTheme.bg],
                           startPoint: .top, endPoint: .bottom)
        )
    }

    private func toolLabel(_ title: String, _ icon: String) -> some View {
        VStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .medium))
            Text(title)
                .font(.system(size: 10, weight: .medium))
        }
        .foregroundStyle(FolioTheme.text)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 9)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func toolButton(_ title: String, _ icon: String, _ p: FolioPanel) -> some View {
        Button {
            panel = p
        } label: {
            toolLabel(title, icon)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func panelView(_ p: FolioPanel) -> some View {
        switch p {
        case .edition: FolioEditionPanel(studio: studio)
        case .cover: FolioCoverPanel(studio: studio)
        case .paper: FolioPaperPanel(studio: studio)
        case .binding: FolioBindingPanel(studio: studio)
        case .export: FolioExportPanel(studio: studio)
        }
    }
}

// MARK: - panels

private struct PanelHeader: View {
    let title: String
    var subtitle: String = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(FolioTheme.text)
            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(FolioTheme.dim)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.top, 22)
        .padding(.bottom, 10)
    }
}

private struct ChoiceChip: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(selected ? FolioTheme.bg : FolioTheme.text)
                .padding(.horizontal, 14).padding(.vertical, 9)
                .frame(maxWidth: .infinity)
                .background(selected ? FolioTheme.accent : Color.white.opacity(0.07),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

private struct FolioEditionPanel: View {
    @ObservedObject var studio: FolioStudioModel
    @State private var section: String = FolioCatalog.items.first?.section ?? "voyage"

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: "版式", subtitle: "44 套印艺版式 · 切换后整本重排")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(FolioCatalog.sections, id: \.id) { s in
                        Button {
                            section = s.id
                        } label: {
                            Text(s.title)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(section == s.id ? FolioTheme.bg : FolioTheme.text)
                                .padding(.horizontal, 13).padding(.vertical, 7)
                                .background(section == s.id ? FolioTheme.accent : Color.white.opacity(0.07), in: Capsule())
                        }
                    }
                }
                .padding(.horizontal, 20)
            }
            .padding(.bottom, 10)

            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 108), spacing: 12)], spacing: 14) {
                    ForEach(FolioCatalog.items.filter { $0.section == section }) { ed in
                        Button {
                            studio.mutate { $0.installEdition(ed) }
                        } label: {
                            VStack(spacing: 6) {
                                FolioThumb(book: ed.specimen(), index: 0, width: 150)
                                    .frame(height: 142)
                                    .background(FolioTheme.card, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .stroke(studio.book?.editionID == ed.id ? FolioTheme.accent : Color.clear, lineWidth: 2)
                                    )
                                Text(ed.title)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(studio.book?.editionID == ed.id ? FolioTheme.accent : FolioTheme.text)
                                    .lineLimit(1)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 30)
            }
        }
    }
}

private struct FolioCoverPanel: View {
    @ObservedObject var studio: FolioStudioModel
    @State private var title: String = ""
    @State private var subtitle: String = ""
    @State private var editTask: Task<Void, Never>? = nil

    private let kinds: [(String, String)] = [
        ("gallery", "画廊"), ("street", "街拍"), ("field", "田野"), ("postcard", "明信片"), ("contact", "接触印样"),
    ]

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: "封面", subtitle: "布局 · 模板 · 标题")
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    row("封面布局") {
                        HStack(spacing: 8) {
                            ForEach(CoverLayout.allCases, id: \.self) { l in
                                ChoiceChip(title: l.title, selected: studio.book?.coverLayout == l) {
                                    studio.mutate { $0.coverLayout = l }
                                }
                            }
                        }
                    }
                    row("封面模板") {
                        HStack(spacing: 8) {
                            ForEach(kinds, id: \.0) { k in
                                ChoiceChip(title: k.1, selected: studio.book?.templateKind == k.0) {
                                    studio.mutate { $0.templateKind = k.0; $0.coverLayout = .template }
                                }
                            }
                        }
                    }
                    row("标题") {
                        TextField("", text: $title)
                            .textFieldStyle(.plain)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(FolioTheme.text)
                            .padding(.horizontal, 12).padding(.vertical, 10)
                            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .onSubmit { commitNow() }
                            .onChange(of: title) { _, _ in commitLater() }
                    }
                    row("副标题") {
                        TextField("", text: $subtitle)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13))
                            .foregroundStyle(FolioTheme.text)
                            .padding(.horizontal, 12).padding(.vertical, 10)
                            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .onSubmit { commitNow() }
                            .onChange(of: subtitle) { _, _ in commitLater() }
                    }
                    row("印记与页脚") {
                        HStack(spacing: 8) {
                            ChoiceChip(title: "封面印记", selected: studio.book?.showCoverMarks ?? true) {
                                studio.mutate { $0.showCoverMarks.toggle() }
                            }
                            ChoiceChip(title: "页脚", selected: studio.book?.showFooters ?? true) {
                                studio.mutate { $0.showFooters.toggle() }
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 30)
            }
        }
        .onAppear {
            title = studio.book?.title ?? ""
            subtitle = studio.book?.subtitle ?? ""
        }
    }

    /// Text fields re-render the whole cover, so coalesce keystrokes instead of
    /// mutating (and redrawing) on every character.
    private func commitLater() {
        editTask?.cancel()
        let t = title, sub = subtitle
        editTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(320))
            if Task.isCancelled { return }
            studio.mutate { b in
                if b.title != t { b.title = t }
                if b.subtitle != sub { b.subtitle = sub }
            }
        }
    }

    private func commitNow() {
        editTask?.cancel()
        let t = title, sub = subtitle
        studio.mutate { b in
            if b.title != t { b.title = t }
            if b.subtitle != sub { b.subtitle = sub }
        }
    }

    private func row<C: View>(_ label: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(label).font(.system(size: 11, weight: .medium)).foregroundStyle(FolioTheme.dim)
            content()
        }
    }
}

private struct FolioPaperPanel: View {
    @ObservedObject var studio: FolioStudioModel

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: "纸张与桌面", subtitle: "内页纸张 · 封面材质 · 桌面")
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    row("内页纸张") {
                        HStack(spacing: 8) {
                            ForEach(PaperMaterial.allCases, id: \.self) { m in
                                ChoiceChip(title: m.title, selected: studio.book?.material == m) {
                                    studio.mutate { $0.material = m }
                                }
                            }
                        }
                    }
                    row("封面材质") {
                        HStack(spacing: 8) {
                            ForEach(CoverMaterial.allCases, id: \.self) { m in
                                ChoiceChip(title: m.title, selected: studio.book?.coverMaterial == m) {
                                    studio.mutate { $0.coverMaterial = m }
                                }
                            }
                        }
                    }
                    row("桌面") {
                        HStack(spacing: 8) {
                            ForEach(Surface.allCases, id: \.self) { s in
                                ChoiceChip(title: s.title, selected: studio.book?.surface == s) {
                                    studio.mutate { $0.surface = s }
                                }
                            }
                        }
                    }
                    row("书本基调") {
                        HStack(spacing: 8) {
                            ForEach([BookStyle.ivory, .indigo, .moss], id: \.self) { s in
                                ChoiceChip(title: s.title, selected: studio.book?.style == s) {
                                    studio.mutate { $0.style = s }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 30)
            }
        }
    }

    private func row<C: View>(_ label: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(label).font(.system(size: 11, weight: .medium)).foregroundStyle(FolioTheme.dim)
            content()
        }
    }
}

private struct FolioBindingPanel: View {
    @ObservedObject var studio: FolioStudioModel

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: "装订", subtitle: "装订方式决定书脊弧度、纸块厚度与翻页手感")
            ScrollView {
                VStack(spacing: 10) {
                    ForEach(BookBinding.allCases, id: \.self) { b in
                        Button {
                            studio.mutate {
                                $0.binding = b
                                $0.coverMaterial = b == .cloth ? .cloth : .paper
                            }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(b.title)
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(FolioTheme.text)
                                    Text(describe(b))
                                        .font(.system(size: 11))
                                        .foregroundStyle(FolioTheme.dim)
                                        .multilineTextAlignment(.leading)
                                }
                                Spacer()
                                Image(systemName: studio.book?.binding == b ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(studio.book?.binding == b ? FolioTheme.accent : FolioTheme.dim)
                            }
                            .padding(14)
                            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 30)
            }
        }
    }

    private func describe(_ b: BookBinding) -> String {
        switch b {
        case .cloth: return "布面精装 · 硬壳方脊，书脊圆弧，翻开时封面整块转动"
        case .layflat: return "厚页平摊 · 铜版厚纸，书页几乎平摊不卷"
        case .booklet: return "骑马钉小志 · 薄册，书脊可大幅折起"
        }
    }
}

private struct FolioExportPanel: View {
    @ObservedObject var studio: FolioStudioModel

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: "导出", subtitle: "逐页渲染为 1400px 宽图片并存入相册")
            VStack(spacing: 14) {
                if let p = studio.exportProgress {
                    VStack(spacing: 8) {
                        ProgressView(value: p).tint(FolioTheme.accent)
                        Text("正在导出 \(Int(p * 100))%")
                            .font(.system(size: 12)).foregroundStyle(FolioTheme.dim)
                    }
                    .padding(.horizontal, 20)
                } else {
                    Button {
                        Task { await studio.exportAll() }
                    } label: {
                        Text("导出全部页面（封面 + \(studio.book?.pages.count ?? 0) 页）")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(FolioTheme.bg)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(FolioTheme.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 20)
                }
                Text("导出的是平面印张（不含 3D 书壳），用于打印或分享。")
                    .font(.system(size: 11))
                    .foregroundStyle(FolioTheme.dim)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 30)
            }
            .padding(.top, 6)
            Spacer(minLength: 0)
        }
    }
}

// MARK: - photo picker (app library)

struct FolioLibraryPicker: View {
    let photos: [LibraryPhoto]
    let onPick: ([UUID]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selected: [UUID] = []

    private let columns = [GridItem(.adaptive(minimum: 96), spacing: 6)]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button {
                    dismiss()
                } label: {
                    Text("取消")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(FolioTheme.dim)
                }
                .buttonStyle(.plain)
                Spacer()
                VStack(spacing: 2) {
                    Text("选择照片")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(FolioTheme.text)
                    Text(selected.isEmpty ? "从相册多选，按拍摄顺序入册" : "已选 \(selected.count) 张")
                        .font(.system(size: 11))
                        .foregroundStyle(FolioTheme.dim)
                }
                Spacer()
                Button {
                    let ids = selected
                    onPick(ids)
                    dismiss()
                } label: {
                    Text("添加")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(selected.isEmpty ? FolioTheme.dim : FolioTheme.bg)
                        .padding(.horizontal, 14).padding(.vertical, 7)
                        .background(selected.isEmpty ? Color.white.opacity(0.08) : FolioTheme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(selected.isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.top, 18)
            .padding(.bottom, 12)

            if photos.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 40, weight: .light))
                        .foregroundStyle(FolioTheme.dim)
                    Text("相册里还没有照片")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(FolioTheme.text)
                    Text("先在主页导入照片，或回到版式页点「用样片试做」。")
                        .font(.system(size: 12))
                        .foregroundStyle(FolioTheme.dim)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 36)
                }
                .padding(.top, 80)
                Spacer(minLength: 0)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 6) {
                        ForEach(photos) { p in
                            let idx = selected.firstIndex(of: p.id)
                            Button {
                                if let i = idx { selected.remove(at: i) } else { selected.append(p.id) }
                            } label: {
                                ZStack(alignment: .topTrailing) {
                                    Image(uiImage: p.thumbnail)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 96, height: 96)
                                        .clipped()
                                        .overlay(Color.black.opacity(idx == nil ? 0 : 0.25))
                                    Image(systemName: idx == nil ? "circle" : "checkmark.circle.fill")
                                        .font(.system(size: 18, weight: .semibold))
                                        .foregroundStyle(idx == nil ? Color.white.opacity(0.75) : FolioTheme.accent)
                                        .padding(5)
                                    if let i = idx {
                                        Text("\(i + 1)")
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundStyle(FolioTheme.bg)
                                            .frame(width: 18, height: 18)
                                            .background(FolioTheme.accent, in: Circle())
                                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                                            .padding(5)
                                    }
                                }
                                .frame(width: 96, height: 96)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 30)
                }
                .scrollIndicators(.hidden)
            }
        }
        .background(FolioTheme.bg.ignoresSafeArea())
    }
}
