//  BinderyScreen.swift — the bindery studio: photo frames, collage boards,
//  and a photo book with a page-turning viewer.
//
//  Photos arrive already rendered (the wall's look baked in), so this screen
//  only composes: pick a template, watch the preview, save to Photos. The
//  book viewer turns its pages with a drag — the right leaf folds round the
//  spine, the way a printed book does.

import SwiftUI
import UIKit

/// One preview request, built on the main actor and rendered off it.
enum BinderyPreviewJob: Sendable {
    case none
    case frame(BinderyFrameJob)
    case collage(BinderyCollageJob)
    case bookPage(BinderyBookJob, page: Int)
}

/// Pure rendering — safe to call from any task.
private func renderPreviewJob(_ job: BinderyPreviewJob) -> UIImage {
    switch job {
    case .none: return UIImage()
    case .frame(let job): return BinderyArt.renderFrame(job)
    case .collage(let job): return BinderyArt.renderCollage(job)
    case .bookPage(let job, let page): return BinderyArt.renderBookPage(job, page: page)
    }
}

struct BinderyScreen: View {
    let sourceIDs: [UUID]

    @EnvironmentObject private var model: ViewModel
    @Environment(\.dismiss) private var dismiss

    init(sourceIDs: [UUID], initialMode: Mode = .frames) {
        self.sourceIDs = sourceIDs
        _mode = State(initialValue: initialMode)
    }

    enum Mode: String, CaseIterable, Identifiable {
        case frames, collage, book

        var id: String { rawValue }

        var label: String {
            switch self {
            case .frames: return "照片边框"
            case .collage: return "拼图"
            case .book: return "照片书"
            }
        }

        var icon: String {
            switch self {
            case .frames: return "photo.artframe"
            case .collage: return "square.grid.2x2"
            case .book: return "book.closed"
            }
        }
    }

    // loaded sources
    @State private var sources: [BinderySource] = []
    @State private var loading = true

    // options
    @State private var mode: Mode = .frames
    @State private var frameID = "galleryWhite"
    @State private var exif = true
    @State private var collageLayoutID = "stack2"
    @State private var paperID = "card"
    @State private var groundID = "auto"
    @State private var handID = "chalk"
    @State private var inkIndex = 0
    @State private var caption = ""
    @State private var editionID = BinderyEditionCatalog.all[0].id
    @State private var bookTitle = BinderyEditionCatalog.all[0].title
    @State private var bookDates = true

    // preview & saving
    @State private var preview: UIImage?
    @State private var savingText: String?
    @State private var message: String?
    @State private var showFlip = false
    @State private var flipPages: [UIImage] = []
    @State private var flipProgress: Double = 0

    private struct Snapshot: Equatable {
        let mode: Mode
        let sourceCount: Int
        let frameID: String
        let exif: Bool
        let layoutID: String
        let paperID: String
        let groundID: String
        let handID: String
        let ink: UInt32
        let caption: String
        let editionID: String
        let title: String
        let dates: Bool
    }

    private var snapshot: Snapshot {
        Snapshot(mode: mode, sourceCount: sources.count,
                 frameID: frameID, exif: exif,
                 layoutID: collageLayoutID, paperID: paperID,
                 groundID: groundID, handID: handID,
                 ink: BinderyHandCatalog.inks[min(inkIndex, BinderyHandCatalog.inks.count - 1)],
                 caption: caption, editionID: editionID,
                 title: bookTitle, dates: bookDates)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                LabBackdrop()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        modeSelector
                        previewCard
                        photoStrip
                        options
                        actions
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 8)
                    .padding(.bottom, 32)
                }
                .scrollIndicators(.hidden)

                if loading {
                    loadingOverlay
                }
                if let savingText {
                    busyOverlay(savingText)
                }
                if let message {
                    toast(message)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .navigationTitle("装帧工作室")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color.labCream.opacity(0.8))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .preferredColorScheme(.dark)
        .task {
            guard sources.isEmpty else { return }
            let loaded = await model.loadBinderySources(ids: sourceIDs)
            sources = loaded
            let count = loaded.count
            mode = count == 1 ? .frames : (count <= 4 ? .collage : .book)
            if let layout = BinderyCollageLayout.all.first(where: {
                $0.slots.count == min(count, BinderyCollageLayout.maxPhotos)
            }) ?? BinderyCollageLayout.all.first {
                collageLayoutID = layout.id
            }
            loading = false
        }
        .task(id: snapshot) {
            guard !loading, !sources.isEmpty else { return }
            let job = previewJob()
            let image = await Task.detached(priority: .userInitiated) {
                renderPreviewJob(job)
            }.value
            preview = image
        }
        .onChange(of: editionID) { _, newValue in
            let edition = BinderyEditionCatalog.by(id: newValue)
            if bookTitle == previousEditionTitle {
                bookTitle = edition.title
            }
            previousEditionTitle = edition.title
        }
        .fullScreenCover(isPresented: $showFlip) {
            BookFlipViewer(pages: flipPages,
                           edition: BinderyEditionCatalog.by(id: editionID))
        }
    }

    @State private var previousEditionTitle = BinderyEditionCatalog.all[0].title

    // MARK: - sections

    private var modeSelector: some View {
        HStack(spacing: 8) {
            ForEach(Mode.allCases) { m in
                Button {
                    withAnimation(.snappy(duration: 0.22)) { mode = m }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: m.icon)
                            .font(.system(size: 12, weight: .semibold))
                        Text(m.label)
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 40)
                    .background(mode == m ? Color.labRed.opacity(0.30) : Color.white.opacity(0.06),
                                in: Capsule())
                    .overlay {
                        Capsule().stroke(Color.white.opacity(mode == m ? 0.28 : 0.08), lineWidth: 1)
                    }
                    .foregroundStyle(Color.labCream.opacity(mode == m ? 1 : 0.55))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var previewCard: some View {
        Group {
            if let preview {
                Image(uiImage: preview)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(Color.white.opacity(0.10), lineWidth: 1)
                    }
                    .shadow(color: .black.opacity(0.4), radius: 20, y: 8)
                    .transition(.opacity)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.white.opacity(0.04))
                    ProgressView()
                        .tint(Color.labCream)
                }
                .aspectRatio(0.8, contentMode: .fit)
            }
        }
        .frame(maxWidth: .infinity)
        .animation(.easeOut(duration: 0.18), value: preview)
    }

    private var photoStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("所选照片 · \(sources.count) 张")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.labCream.opacity(0.55))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(sources.enumerated()), id: \.element.id) { index, source in
                        Image(uiImage: source.image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 52, height: 52)
                            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay(alignment: .bottomTrailing) {
                                Text("\(index + 1)")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(3)
                                    .background(Color.black.opacity(0.55), in: Circle())
                                    .offset(x: 3, y: 3)
                            }
                    }
                }
            }
            if mode == .collage, sources.count > BinderyCollageLayout.maxPhotos {
                Text("拼图最多使用 \(BinderyCollageLayout.maxPhotos) 张，多出的会被忽略")
                    .font(.caption2)
                    .foregroundStyle(Color.labCream.opacity(0.4))
            }
        }
    }

    @ViewBuilder
    private var options: some View {
        switch mode {
        case .frames: frameOptions
        case .collage: collageOptions
        case .book: bookOptions
        }
    }

    private var frameOptions: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("边框模板 · 为每张所选照片各出一张")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.labCream.opacity(0.55))
            chipScroll(BinderyFrameCatalog.all.map { ($0.id, $0.name) },
                       selected: frameID) { frameID = $0 }
            Toggle(isOn: $exif) {
                Text("EXIF 印字（胶卷 · 快门 · 光圈 · 日期）")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.labCream.opacity(0.8))
            }
            .toggleStyle(.switch)
            .tint(Color.labRed.opacity(0.7))
        }
    }

    private var collageOptions: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("版式")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.labCream.opacity(0.55))
            chipScroll(availableCollageLayouts.map { ($0.id, $0.name) },
                       selected: collageLayoutID) { collageLayoutID = $0 }

            Text("相纸")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.labCream.opacity(0.55))
            chipScroll(BinderyPaperCatalog.all.map { ($0.id, $0.name) },
                       selected: paperID) { paperID = $0 }

            Text("背景")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.labCream.opacity(0.55))
            chipScroll(BinderyGroundCatalog.all.map { ($0.id, $0.name) },
                       selected: groundID) { groundID = $0 }

            Text("手写文字（可留空）")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.labCream.opacity(0.55))
            TextField("写点什么…", text: $caption)
                .font(.system(size: 14))
                .foregroundStyle(Color.labCream)
                .padding(.horizontal, 12)
                .frame(height: 40)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
            chipScroll(BinderyHandCatalog.all.map { ($0.id, $0.name) },
                       selected: handID) { handID = $0 }

            HStack(spacing: 10) {
                ForEach(Array(BinderyHandCatalog.inks.enumerated()), id: \.offset) { index, hex in
                    Button {
                        inkIndex = index
                    } label: {
                        Circle()
                            .fill(Color(uiColor: BinderyArt.uiColor(hex)))
                            .frame(width: 26, height: 26)
                            .overlay {
                                Circle().stroke(Color.white.opacity(inkIndex == index ? 0.9 : 0.15),
                                                lineWidth: 1.5)
                            }
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
        }
    }

    private var bookOptions: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("书册版本 · 8 个主题 × 3 种装帧")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.labCream.opacity(0.55))
            chipScroll(BinderyEditionCatalog.all.map { ($0.id, "\($0.section)·\($0.title)") },
                       selected: editionID) { editionID = $0 }

            Text("书名")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.labCream.opacity(0.55))
            TextField("印在封面上的名字", text: $bookTitle)
                .font(.system(size: 14))
                .foregroundStyle(Color.labCream)
                .padding(.horizontal, 12)
                .frame(height: 40)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))

            Toggle(isOn: $bookDates) {
                Text("页脚印拍摄日期")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.labCream.opacity(0.8))
            }
            .toggleStyle(.switch)
            .tint(Color.labRed.opacity(0.7))
        }
    }

    private var availableCollageLayouts: [BinderyCollageLayout] {
        let count = min(sources.count, BinderyCollageLayout.maxPhotos)
        let fitting = BinderyCollageLayout.all.filter { $0.slots.count <= max(count, 1) }
        return fitting.isEmpty ? BinderyCollageLayout.all : fitting
    }

    private var actions: some View {
        VStack(spacing: 10) {
            if mode == .book {
                Button {
                    openFlip()
                } label: {
                    Label("3D 翻页预览", systemImage: "book")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .foregroundStyle(Color.labCream)
                        .background(Color.white.opacity(0.08), in: Capsule())
                        .overlay {
                            Capsule().stroke(Color.white.opacity(0.12), lineWidth: 1)
                        }
                }
                .buttonStyle(.plain)
            }
            Button {
                save()
            } label: {
                Label("保存到相册", systemImage: "square.and.arrow.down")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .foregroundStyle(.white)
                    .background(Color.labRed.opacity(0.34), in: Capsule())
                    .overlay {
                        Capsule().stroke(Color.white.opacity(0.16), lineWidth: 1)
                    }
            }
            .buttonStyle(.plain)
        }
    }

    private var loadingOverlay: some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea()
            VStack(spacing: 10) {
                ProgressView()
                    .tint(Color.labCream)
                Text("正在准备照片…")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Color.labCream.opacity(0.8))
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 18)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private func busyOverlay(_ text: String) -> some View {
        ZStack {
            Color.black.opacity(0.30).ignoresSafeArea()
            HStack(spacing: 10) {
                ProgressView().tint(Color.labCream)
                Text(text)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.labCream)
            }
            .padding(.horizontal, 20)
            .frame(minHeight: 56)
            .background(Color.white.opacity(0.08), in: Capsule())
        }
    }

    private func toast(_ text: String) -> some View {
        Text(text)
            .font(.footnote.weight(.medium))
            .foregroundStyle(Color.labCream)
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .frame(minHeight: 40)
            .background(Color.white.opacity(0.10), in: Capsule())
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, 24)
            .allowsHitTesting(false)
            .task {
                try? await Task.sleep(for: .seconds(2.6))
                withAnimation(.easeOut(duration: 0.25)) {
                    if message == text { message = nil }
                }
            }
    }

    // MARK: - chip row

    private func chipScroll(_ items: [(String, String)], selected: String,
                            action: @escaping (String) -> Void) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(items, id: \.0) { id, label in
                    chip(label, selected == id) { action(id) }
                }
            }
        }
    }

    private func chip(_ label: String, _ selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 12, weight: selected ? .semibold : .regular))
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(selected ? Color.white.opacity(0.16) : Color.white.opacity(0.06),
                            in: Capsule())
                .overlay {
                    Capsule().stroke(Color.white.opacity(selected ? 0.30 : 0.08), lineWidth: 1)
                }
                .foregroundStyle(Color.labCream.opacity(selected ? 1 : 0.58))
        }
        .buttonStyle(.plain)
    }

    // MARK: - jobs

    private func frameJob(source: BinderySource, width: CGFloat) -> BinderyFrameJob {
        BinderyFrameJob(frame: BinderyFrameCatalog.by(id: frameID),
                        source: source, exif: exif, width: width)
    }

    private func collageJob(width: CGFloat) -> BinderyCollageJob {
        BinderyCollageJob(layout: BinderyCollageLayout.by(id: collageLayoutID),
                          paper: BinderyPaperCatalog.by(id: paperID),
                          ground: BinderyGroundCatalog.by(id: groundID),
                          hand: BinderyHandCatalog.by(id: handID),
                          ink: BinderyHandCatalog.inks[min(inkIndex, BinderyHandCatalog.inks.count - 1)],
                          caption: caption,
                          sources: sources,
                          width: width)
    }

    private func bookJob(width: CGFloat) -> BinderyBookJob {
        BinderyBookJob(edition: BinderyEditionCatalog.by(id: editionID),
                       title: bookTitle, dates: bookDates,
                       sources: sources, width: width)
    }

    private func previewJob() -> BinderyPreviewJob {
        let width: CGFloat = 780
        switch mode {
        case .frames:
            guard let first = sources.first else { return .none }
            return .frame(frameJob(source: first, width: width))
        case .collage:
            return .collage(collageJob(width: width))
        case .book:
            return .bookPage(bookJob(width: width), page: min(1, max(0, BinderyArt.bookPageCount(bookJob(width: width)) - 1)))
        }
    }

    // MARK: - save

    private func save() {
        guard savingText == nil, !sources.isEmpty else { return }
        Task { @MainActor in
            do {
                switch mode {
                case .frames:
                    for (index, source) in sources.enumerated() {
                        savingText = "正在保存边框 \(index + 1)/\(sources.count)"
                        let job = frameJob(source: source, width: 2400)
                        let image = await Task.detached(priority: .userInitiated) {
                            BinderyArt.renderFrame(job)
                        }.value
                        try await PhotoLibrary.saveImage(image)
                    }
                    message = "已保存 \(sources.count) 张边框照片到相册"
                case .collage:
                    savingText = "正在保存拼图…"
                    let job = collageJob(width: 2400)
                    let image = await Task.detached(priority: .userInitiated) {
                        BinderyArt.renderCollage(job)
                    }.value
                    try await PhotoLibrary.saveImage(image)
                    message = "拼图已保存到相册"
                case .book:
                    let job = bookJob(width: 1600)
                    let count = BinderyArt.bookPageCount(job)
                    for page in 0..<count {
                        savingText = "正在导出照片书 \(page + 1)/\(count)"
                        let image = await Task.detached(priority: .userInitiated) {
                            BinderyArt.renderBookPage(job, page: page)
                        }.value
                        try await PhotoLibrary.saveImage(image)
                    }
                    message = "照片书已导出 \(count) 页到相册"
                }
            } catch {
                message = "保存失败：\(error.localizedDescription)"
            }
            savingText = nil
        }
    }

    // MARK: - flip preview

    private func openFlip() {
        showFlip = true
        Task { @MainActor in
            let job = bookJob(width: 560)
            let count = BinderyArt.bookPageCount(job)
            flipPages = []
            flipProgress = 0
            var pages: [UIImage] = []
            for page in 0..<count {
                let image = await Task.detached(priority: .userInitiated) {
                    BinderyArt.renderBookPage(job, page: page)
                }.value
                pages.append(image)
                flipPages = pages
                flipProgress = Double(page + 1) / Double(count)
            }
        }
    }
}

// MARK: - 3D 翻页查看器

struct BookFlipViewer: View {
    let pages: [UIImage]
    let edition: BinderyEdition

    @Environment(\.dismiss) private var dismiss
    @State private var index = 0
    @State private var drag: CGFloat = 0
    @State private var animating = false

    /// Spread 0 shows the cover alone; spread i pairs pages (2i-1, 2i).
    private var spreadCount: Int { max(1, (pages.count + 1) / 2) }

    private func page(_ i: Int) -> UIImage? {
        pages.indices.contains(i) ? pages[i] : nil
    }

    private func spreadPages(_ spread: Int) -> (UIImage?, UIImage?) {
        if spread <= 0 {
            return (nil, page(0))
        }
        return (page(2 * spread - 1), page(2 * spread))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 14) {
                HStack {
                    Text("\(edition.section) · \(edition.title)")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.7))
                    Spacer()
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.75))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 18)

                bookStage

                HStack(spacing: 18) {
                    Button {
                        flipBackward()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(index > 0 ? 0.85 : 0.25))
                    }
                    .buttonStyle(.plain)
                    Text(index == 0 ? "封面" : "\(index) / \(spreadCount - 1)")
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(Color.white.opacity(0.55))
                    Button {
                        flipForward()
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(index < spreadCount - 1 ? 0.85 : 0.25))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.bottom, 16)
        }
        .preferredColorScheme(.dark)
    }

    private var bookStage: some View {
        GeometryReader { geo in
            let pageW = min(geo.size.width / 2, geo.size.height / 1.35)
            let pageH = pageW * 1.414
            let forward = drag < 0
            let angle: Double = forward
                ? max(-170, min(0, drag / pageW * 180))
                : min(170, max(0, drag / pageW * 180))
            let turning = abs(angle) > 1
            let showBack = abs(angle) > 90

            ZStack {
                // the spread the turn reveals (or the resting spread)
                let under: (UIImage?, UIImage?) = !turning
                    ? spreadPages(index)
                    : (forward
                        ? spreadPages(min(index + 1, spreadCount - 1))
                        : spreadPages(max(index - 1, 0)))
                HStack(spacing: 0) {
                    pageView(under.0).frame(width: pageW, height: pageH)
                    pageView(under.1).frame(width: pageW, height: pageH)
                }

                // the leaf that turns
                if turning {
                    ZStack {
                        if showBack {
                            blankLeaf(width: pageW, height: pageH)
                        } else {
                            pageView(forward ? spreadPages(index).1 : spreadPages(index).0)
                        }
                        // a shade that follows the fold
                        LinearGradient(colors: [.black.opacity(abs(angle) / 180 * 0.35), .clear],
                                       startPoint: forward ? .leading : .trailing,
                                       endPoint: forward ? .trailing : .leading)
                    }
                    .frame(width: pageW, height: pageH)
                    .shadow(color: .black.opacity(0.45), radius: 14, x: forward ? -8 : 8)
                    .rotation3DEffect(.degrees(angle),
                                      axis: (x: 0, y: 1, z: 0),
                                      anchor: forward ? .leading : .trailing,
                                      perspective: 0.72)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .onTapGesture(count: 1, coordinateSpace: .local) { location in
                if location.x < geo.size.width / 2 {
                    flipBackward()
                } else {
                    flipForward()
                }
            }
            .gesture(
                DragGesture(minimumDistance: 12)
                    .onChanged { value in
                        guard !animating else { return }
                        drag = value.translation.width
                    }
                    .onEnded { value in
                        settle(width: value.translation.width, pageW: pageW)
                    }
            )
        }
        .padding(.horizontal, 10)
    }

    private func pageView(_ image: UIImage?) -> some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                blankLeafView
            }
        }
        .clipShape(Rectangle())
    }

    private func blankLeaf(width: CGFloat, height: CGFloat) -> some View {
        ZStack {
            LinearGradient(colors: [Color(uiColor: BinderyArt.uiColor(edition.paper, 1)),
                                    Color(uiColor: BinderyArt.uiColor(BinderyArt.mix(edition.paper, 0x000000, 0.10), 1))],
                           startPoint: .top, endPoint: .bottom)
        }
        .frame(width: width, height: height)
    }

    private var blankLeafView: some View {
        LinearGradient(colors: [Color(uiColor: BinderyArt.uiColor(edition.paper, 1)),
                                Color(uiColor: BinderyArt.uiColor(BinderyArt.mix(edition.paper, 0x000000, 0.12), 1))],
                       startPoint: .top, endPoint: .bottom)
            .aspectRatio(1 / 1.414, contentMode: .fit)
    }

    // MARK: turning

    private func settle(width: CGFloat, pageW: CGFloat) {
        let ratio = width / pageW
        if ratio < -0.35 && index < spreadCount - 1 {
            completeTurn(to: index + 1, fullDrag: -pageW * 1.15)
        } else if ratio > 0.35 && index > 0 {
            completeTurn(to: index - 1, fullDrag: pageW * 1.15)
        } else {
            animating = true
            withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                drag = 0
            }
            endAnimating(after: 0.33)
        }
    }

    private func flipForward() {
        guard !animating, index < spreadCount - 1 else { return }
        let pageW: CGFloat = 320
        completeTurn(to: index + 1, fullDrag: -pageW * 1.15)
    }

    private func flipBackward() {
        guard !animating, index > 0 else { return }
        let pageW: CGFloat = 320
        completeTurn(to: index - 1, fullDrag: pageW * 1.15)
    }

    private func completeTurn(to target: Int, fullDrag: CGFloat) {
        animating = true
        withAnimation(.easeInOut(duration: 0.30)) {
            drag = fullDrag
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(0.31))
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                index = target
                drag = 0
            }
            animating = false
        }
    }

    private func endAnimating(after seconds: Double) {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            animating = false
        }
    }
}
