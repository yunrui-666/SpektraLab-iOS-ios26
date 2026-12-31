//  FolioStudio.swift — the photo-book studio UI (dark), driving the realistic
//  3D Metal renderer: bookshelf of saved books, a new-book flow over the 44
//  catalogue editions, the 3D reading stage with page turns, and the panels
//  for edition / cover / paper / binding / export.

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

// MARK: - studio model

@MainActor
final class FolioStudioModel: ObservableObject {
    @Published var books: [PhotoBook] = []
    @Published var book: PhotoBook? = nil
    @Published var spread: Int = 0
    @Published var busy: Bool = false
    @Published var toast: String? = nil
    @Published var exportProgress: Double? = nil
    @Published var creating: Bool = false

    let stage = FolioStage()

    private var cgCache: [String: CGImage] = [:]
    private var turnTask: Task<Void, Never>?

    init() {
        books = FolioStore.shared.books
    }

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

    func reload() {
        books = FolioStore.shared.books
    }

    // MARK: open / close

    func open(_ b: PhotoBook) {
        turnTask?.cancel()
        book = b
        spread = 0
        busy = false
        cgCache.removeAll()
        // pre-render cover and the first spread before showing
        _ = cg(0)
        if b.pages.count >= 1 { _ = cg(1) }
        present()
    }

    func close() {
        turnTask?.cancel()
        book = nil
        busy = false
        cgCache.removeAll()
    }

    func mutate(_ f: (inout PhotoBook) -> Void) {
        guard var b = book else { return }
        f(&b)
        book = b
        cgCache.removeAll()
        FolioStore.shared.save(b)
        books = FolioStore.shared.books
        if spread >= spreads.count { spread = max(0, spreads.count - 1) }
        _ = cg(0)
        present()
    }

    // MARK: page bitmaps

    private func cg(_ index: Int, width: CGFloat = 560) -> CGImage? {
        guard let b = book else { return nil }
        let key = "\(index)@\(Int(width))"
        if let c = cgCache[key] { return c }
        let img = FolioArt(book: b).render(index: index, width: width)
        guard let c = img.cgImage else { return nil }
        cgCache[key] = c
        return c
    }

    private func page(_ i: Int?) -> CGImage? {
        guard let i = i else { return nil }
        return cg(i)
    }

    func present(turning: Bool = false, to: FolioReadingPages? = nil, progress: Float = 0, direction: Int = 1) {
        guard let b = book else { return }
        let list = spreads
        guard !list.isEmpty else { return }
        let from = list[min(max(spread, 0), list.count - 1)]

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
        st.insetTop = 0
        st.insetBottom = 0
        st.single = false
        st.totalSheets = max(1, (b.pages.count + 1) / 2)
        st.coverBitmap = cg(0)
        st.fromLeft = page(from.left)
        st.fromRight = page(from.right)
        st.fromClosed = from.closed
        st.fromLeftSheets = from.leftSheets
        st.fromRightSheets = from.rightSheets
        st.turning = turning
        if let to = to {
            st.toLeft = page(to.left)
            st.toRight = page(to.right)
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
        guard let b = book, !busy else { return }
        let list = spreads
        guard target >= 0, target < list.count, target != spread else { return }
        let from = list[spread]
        let to = list[target]
        let dir = target > spread ? 1 : -1
        // make sure every face of the turn is rasterised before the animation starts
        _ = cg(0)
        _ = page(from.left); _ = page(from.right)
        _ = page(to.left); _ = page(to.right)

        busy = true
        let duration = 0.22 + Double(b.binding.settleTime) * 0.9
        turnTask?.cancel()
        turnTask = Task { [weak self] in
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
            self.busy = false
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

    // MARK: new book

    func createBook(from images: [UIImage], edition: FolioEdition?) {
        let ed = edition ?? FolioCatalog.items.first
        var b = PhotoBook(title: ed?.title ?? "我的照片书")
        if let ed = ed { b.installEdition(ed) }

        var photos: [BookPhoto] = images.compactMap { FolioStore.shared.importImage($0) }
        if photos.isEmpty {
            let names = FolioSamples.names
            photos = (0..<12).map { FolioStore.shared.sample(names[$0 % names.count]) }
        }
        b.cover = photos.first
        if photos.count > 1 { photos.removeFirst() }

        var pages: [BookPage] = []
        var idx = 0
        var pageNo = 0
        while idx < photos.count || pages.isEmpty {
            let recipe = ed?.leaf(pageNo) ?? "window"
            let cap = max(1, LeafRecipe.capacity(recipe))
            let take = min(cap, max(1, photos.count - idx))
            let slice = Array(photos[idx..<min(photos.count, idx + take)])
            pages.append(BookPage(layout: .edition, photos: slice, id: UUID().uuidString))
            idx += take
            pageNo += 1
            if idx >= photos.count { break }
        }
        b.pages = pages
        FolioStore.shared.save(b)
        books = FolioStore.shared.books
        open(b)
    }

    func delete(_ b: PhotoBook) {
        FolioStore.shared.remove(b.id)
        books = FolioStore.shared.books
        if book?.id == b.id { close() }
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
    let sourceIDs: [UUID]
    @EnvironmentObject private var appModel: ViewModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var studio = FolioStudioModel()

    var body: some View {
        ZStack {
            FolioTheme.bg.ignoresSafeArea()
            if studio.book != nil {
                FolioEditorView(studio: studio)
                    .transition(.opacity)
            } else {
                FolioShelfView(studio: studio, sourceIDs: sourceIDs, dismiss: { dismiss() })
                    .transition(.opacity)
            }
            if let t = studio.toast {
                VStack {
                    Spacer()
                    Text(t)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(Color.black.opacity(0.72), in: Capsule())
                        .padding(.bottom, 90)
                }
                .allowsHitTesting(false)
                .task(id: t) {
                    try? await Task.sleep(for: .seconds(2))
                    if studio.toast == t { studio.toast = nil }
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { studio.reload() }
    }
}

// MARK: - shelf

private struct FolioShelfView: View {
    @ObservedObject var studio: FolioStudioModel
    let sourceIDs: [UUID]
    let dismiss: () -> Void
    @EnvironmentObject private var appModel: ViewModel

    @State private var picking = false
    @State private var section = "voyage"

    private let columns = [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]

    var body: some View {
        VStack(spacing: 0) {
            header
            if picking {
                editionPicker
            } else {
                bookshelf
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button {
                if picking { picking = false } else { dismiss() }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(FolioTheme.text)
                    .frame(width: 38, height: 38)
                    .background(Color.white.opacity(0.07), in: Circle())
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(picking ? "选择版式" : "照片书")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(FolioTheme.text)
                Text(picking ? "44 套印艺版式 · 自动排版" : "写实 3D 翻页 · 44 套版式")
                    .font(.system(size: 11))
                    .foregroundStyle(FolioTheme.dim)
            }
            Spacer()
            if !picking {
                Button {
                    picking = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "plus")
                        Text("新建")
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(FolioTheme.bg)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(FolioTheme.accent, in: Capsule())
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 12)
    }

    private var bookshelf: some View {
        ScrollView {
            if studio.books.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "books.vertical")
                        .font(.system(size: 44, weight: .light))
                        .foregroundStyle(FolioTheme.dim)
                    Text("还没有照片书")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(FolioTheme.text)
                    Text(sourceIDs.isEmpty ? "点右上角「新建」，从 12 张样片或相册选图开始" : "已选 \(sourceIDs.count) 张照片，点右上角「新建」开始排版")
                        .font(.system(size: 12))
                        .foregroundStyle(FolioTheme.dim)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 40)
                }
                .padding(.top, 90)
            } else {
                LazyVGrid(columns: columns, spacing: 18) {
                    ForEach(studio.books) { b in
                        Button {
                            studio.open(b)
                        } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                FolioThumb(book: b, index: 0, width: 200)
                                    .frame(height: 210)
                                    .frame(maxWidth: .infinity)
                                    .background(FolioTheme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                Text(b.displayTitle)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(FolioTheme.text)
                                    .lineLimit(1)
                                Text("\(b.pages.count) 页 · \(b.binding.title)")
                                    .font(.system(size: 11))
                                    .foregroundStyle(FolioTheme.dim)
                            }
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(role: .destructive) {
                                studio.delete(b)
                            } label: {
                                Label("删除照片书", systemImage: "trash")
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 30)
            }
        }
    }

    private var editionPicker: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(FolioCatalog.sections, id: \.id) { s in
                        Button {
                            section = s.id
                        } label: {
                            Text(s.title)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(section == s.id ? FolioTheme.bg : FolioTheme.text)
                                .padding(.horizontal, 14).padding(.vertical, 7)
                                .background(section == s.id ? FolioTheme.accent : Color.white.opacity(0.07), in: Capsule())
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
            .padding(.bottom, 12)

            ScrollView {
                let items = FolioCatalog.items.filter { $0.section == section }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 12)], spacing: 14) {
                    ForEach(items) { ed in
                        Button {
                            create(ed)
                        } label: {
                            VStack(spacing: 6) {
                                FolioThumb(book: ed.specimen(), index: 0, width: 150)
                                    .frame(height: 140)
                                    .background(FolioTheme.card, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                Text(ed.title)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(FolioTheme.text)
                                    .lineLimit(1)
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(studio.creating)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 30)
            }
            if studio.creating {
                HStack(spacing: 8) {
                    ProgressView().tint(FolioTheme.accent)
                    Text("正在排版…").font(.system(size: 12)).foregroundStyle(FolioTheme.dim)
                }
                .padding(.bottom, 12)
            }
        }
    }

    private func create(_ ed: FolioEdition) {
        guard !studio.creating else { return }
        studio.creating = true
        let ids = sourceIDs
        let model = appModel
        let s = studio
        Task { @MainActor in
            var images: [UIImage] = []
            if !ids.isEmpty {
                let loaded = await model.loadBinderySources(ids: ids)
                images = loaded.map { $0.image }
            }
            s.createBook(from: images, edition: ed)
            s.creating = false
        }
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
        "\(book.id)#\(index)#\(Int(width))#\(book.edited.timeIntervalSince1970)#\(book.editionID ?? "")#\(book.coverLayout.rawValue)#\(book.templateKind)#\(book.coverPaper)#\(book.paperColor ?? 0)#\(book.coverMaterial.rawValue)#\(book.material.rawValue)#\(book.title)#\(book.cover?.image ?? "")"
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
        image = FolioArt(book: book).render(index: index, width: width)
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
            FolioTheme.bg.ignoresSafeArea()
            FolioBookCanvas(stage: studio.stage)
                .ignoresSafeArea()

            // tap zones: left half turns back, right half turns forward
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
                .presentationDetents([.height(p == .export ? 240 : 380), .large])
                .presentationDragIndicator(.visible)
                .presentationBackground(FolioTheme.panel)
                .presentationCornerRadius(22)
                .preferredColorScheme(.dark)
        }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button {
                studio.close()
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
                Text(studio.spreadLabel)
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
                .disabled(studio.spread <= 0 || studio.busy)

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
                .disabled(studio.spread >= studio.spreads.count - 1 || studio.busy)
            }

            HStack(spacing: 6) {
                toolButton("版式", "square.grid.2x2", .edition)
                toolButton("封面", "book.closed", .cover)
                toolButton("纸张", "doc.plaintext", .paper)
                toolButton("装订", "books.vertical", .binding)
                toolButton("导出", "arrow.down.to.line", .export)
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

    private func toolButton(_ title: String, _ icon: String, _ p: FolioPanel) -> some View {
        Button {
            panel = p
        } label: {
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
                            .onSubmit { studio.mutate { $0.title = title } }
                            .onChange(of: title) { _, v in
                                if let b = studio.book, b.title != v {
                                    studio.mutate { $0.title = v }
                                }
                            }
                    }
                    row("副标题") {
                        TextField("", text: $subtitle)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13))
                            .foregroundStyle(FolioTheme.text)
                            .padding(.horizontal, 12).padding(.vertical, 10)
                            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .onSubmit { studio.mutate { $0.subtitle = subtitle } }
                            .onChange(of: subtitle) { _, v in
                                if let b = studio.book, b.subtitle != v {
                                    studio.mutate { $0.subtitle = v }
                                }
                            }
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
