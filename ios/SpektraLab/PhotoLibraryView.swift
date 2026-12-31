//  PhotoLibraryView.swift — the wall the app opens to.
//
//  The editor is a place you visit, not the app's front door. Importing fills
//  this wall; tapping a print opens it in the editor; going back saves the look
//  and refreshes its thumbnail. Recipes are copied from one print and pasted
//  onto a multi-selection, like a contact sheet with one grade.

import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import UIKit

struct ContentView: View {
    @EnvironmentObject private var model: ViewModel

    var body: some View {
        Group {
            if model.editingPhotoID != nil {
                EditorView()
                    .transition(.opacity.combined(with: .scale(scale: 1.015)))
            } else {
                PhotoLibraryView()
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.22), value: model.editingPhotoID)
        .preferredColorScheme(.dark)
#if DEBUG
        .task {
            let environment = ProcessInfo.processInfo.environment
            let libraryPaths = (environment["SPEKTRAFILM_UI_TEST_LIBRARY_PATHS"] ?? "")
                .split(separator: "|")
                .map { URL(fileURLWithPath: String($0)) }
            if !libraryPaths.isEmpty {
                await model.importFiles(from: libraryPaths)
            } else if let path = environment["SPEKTRAFILM_UI_TEST_PATH"], !path.isEmpty,
                      model.library.isEmpty {
                await model.importFile(from: URL(fileURLWithPath: path))
            }
            if environment["SPEKTRAFILM_UI_TEST_IMPORT_ONLY"] != "1",
               let first = model.library.first {
                await model.openLibraryPhoto(first.id)
            }
            if let value = environment["SPEKTRAFILM_UI_TEST_CLOSE_AFTER"],
               let seconds = Double(value) {
                try? await Task.sleep(for: .seconds(seconds))
                model.closeEditor()
                try? await Task.sleep(for: .seconds(2))
            }
            if environment["SPEKTRAFILM_UI_TEST_COPY_FIRST"] == "1",
               let first = model.library.first {
                model.copyRecipe(from: first.id)
                try? await Task.sleep(for: .seconds(1))
            }
            if environment["SPEKTRAFILM_UI_TEST_PASTE_ALL"] == "1" {
                await model.pasteRecipe(to: Set(model.library.map(\.id)))
            }
        }
#endif
    }
}

struct PhotoLibraryView: View {
    @EnvironmentObject private var model: ViewModel
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var showingFileImporter = false
    @State private var showingCamera = false
    @State private var selecting = false
    @State private var selectedOrder: [UUID] = []
    @State private var deleteIDs: Set<UUID> = []
    @State private var showingDelete = false
    @State private var showingSettings = false
    @ObservedObject private var updates = UpdateChecker.shared

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 2, alignment: .top),
                                count: 3)

    // Android gallery palette (FilmRollScreen.kt) so both apps read alike.
    private static let amber = Color(red: 0.910, green: 0.722, blue: 0.294)        // #E8B84B
    private static let inkTitle = Color(red: 0.961, green: 0.961, blue: 0.969)     // #F5F5F7
    private static let inkChip = Color(red: 0.918, green: 0.918, blue: 0.937)      // #EAEAEF
    private static let inkSub = Color(red: 0.490, green: 0.490, blue: 0.529)       // #7D7D87
    private static let chipBG = Color(red: 0.082, green: 0.082, blue: 0.094)       // #151518
    private static let chipBorder = Color(red: 0.157, green: 0.157, blue: 0.188)   // #282830
    private static let pillBG = Color(red: 0.102, green: 0.102, blue: 0.125)       // #1A1A20
    private static let pillBorder = Color(red: 0.196, green: 0.196, blue: 0.235)   // #32323C
    private static let tileBG = Color(red: 0.067, green: 0.067, blue: 0.078)       // #111114
    private static let dockBG = Color(red: 0.078, green: 0.078, blue: 0.094)       // #141418
    private static let disabledTint = Color(red: 0.329, green: 0.329, blue: 0.369) // #54545E
    private static let waitingTint = Color(red: 0.831, green: 0.663, blue: 0.333)  // #D4A955
    private static let dangerTint = Color(red: 1.0, green: 0.42, blue: 0.42)       // #FF6B6B

    private var selectedSet: Set<UUID> { Set(selectedOrder) }

    private var selectableIDs: [UUID] {
        let source = model.recipeSourcePhotoID
        return model.library.map(\.id).filter { $0 != source }
    }

    private var validSelected: Set<UUID> {
        var ids = selectedSet
        if let source = model.recipeSourcePhotoID { ids.remove(source) }
        return ids
    }

    private var allSelected: Bool {
        let ids = selectableIDs
        return !ids.isEmpty && ids.allSatisfy { selectedSet.contains($0) }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    if let recipe = model.clipboardRecipe, !selecting {
                        clipboardStrip(recipe)
                            .padding(.horizontal, 12)
                            .padding(.bottom, 8)
                    }
                    if model.library.isEmpty {
                        emptyState
                    } else {
                        wall
                    }
                }
                .padding(.bottom, selecting ? 116 : 24)
            }
            .scrollIndicators(.hidden)

            if selecting {
                batchDock
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(2)
            }

            if let message = model.libraryMessage {
                toast(message)
                    .padding(.horizontal, 20)
                    .padding(.bottom, selecting ? 110 : 22)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(3)
            }

            if let busy = model.libraryBusy {
                busyOverlay(busy)
                    .transition(.opacity)
                    .zIndex(4)
            }
        }
        .animation(.easeOut(duration: 0.18), value: selecting)
        .animation(.easeOut(duration: 0.18), value: selectedOrder)
        .animation(.easeOut(duration: 0.2), value: model.libraryMessage)
        .animation(.easeInOut(duration: 0.18), value: model.libraryBusy)
        .sensoryFeedback(.selection, trigger: selectedOrder)
        .onChange(of: model.recipeSourcePhotoID) { _, source in
            if let source {
                selectedOrder.removeAll { $0 == source }
            }
        }
        .onChange(of: model.library.count) { _, _ in
            // Drop selected ids that no longer exist (deleted / reloaded).
            let alive = Set(model.library.map(\.id))
            selectedOrder.removeAll { !alive.contains($0) }
            if model.library.isEmpty { exitSelection() }
        }
        .fileImporter(isPresented: $showingFileImporter,
                      allowedContentTypes: [.image, .rawImage],
                      allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            Task { @MainActor in await model.importFiles(from: urls) }
        }
        .fullScreenCover(isPresented: $showingCamera) {
            FilmCameraScreen(onClose: { showingCamera = false })
                .environmentObject(model)
        }
        .sheet(isPresented: $showingSettings) {
            SettingsView()
                .environmentObject(model)
        }
        .sheet(item: $updates.availableUpdate) { update in
            UpdateNoticeSheet(update: update)
        }
        .task {
            // Cloud features start silently with the wall: catalog the
            // library onto the cloud album, send the weekly device report if
            // due, and check for an iOS update in the background.
            CloudAlbumService.shared.kick()
            DeviceReport.shared.kickIfDue()
            Task { @MainActor in
                await UpdateChecker.shared.autoCheck()
            }
        }
        .confirmationDialog("批量删除 \(deleteIDs.count) 项？",
                            isPresented: $showingDelete,
                            titleVisibility: .visible) {
            Button("确认删除", role: .destructive) {
                model.deletePhotos(deleteIDs)
                selectedOrder.removeAll { deleteIDs.contains($0) }
                deleteIDs = []
                if model.library.isEmpty { exitSelection() }
            }
            Button("取消", role: .cancel) { deleteIDs = [] }
        } message: {
            Text("将从 One Photo 相册与底片缓存中永久删除所选 \(deleteIDs.count) 项，系统相册中已保存的成片副本不受影响。")
        }
        .task(id: model.libraryMessage) {
            guard model.libraryMessage != nil else { return }
            try? await Task.sleep(for: .seconds(3))
            model.clearLibraryMessage()
        }
    }

    // MARK: - header (Android FilmRollScreen style)

    private var header: some View {
        HStack(alignment: .center, spacing: 6) {
            Button {
                if selecting {
                    exitSelection()
                } else {
                    showingCamera = true
                }
            } label: {
                Image(systemName: selecting ? "chevron.left" : "arrow.left")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color(red: 0.949, green: 0.949, blue: 0.957))
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(selecting ? "退出多选" : "返回相机")

            VStack(alignment: .leading, spacing: 2) {
                Text(selecting ? "已选 \(selectedOrder.count) 项" : "相册")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(selecting ? Self.amber : Self.inkTitle)
                    .lineLimit(1)
                    .contentTransition(.numericText())
                Text(subtitle)
                    .font(.system(size: 11, weight: .regular, design: .monospaced))
                    .foregroundStyle(model.libraryBusy != nil && !selecting ? Self.waitingTint : Self.inkSub)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)

            if selecting {
                HStack(spacing: 6) {
                    Button {
                        toggleSelectAll()
                    } label: {
                        Text(allSelected ? "全不选" : "全选")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Self.inkChip)
                            .padding(.horizontal, 11)
                            .frame(height: 29)
                            .background(Self.pillBG, in: Capsule())
                            .overlay { Capsule().strokeBorder(Self.pillBorder, lineWidth: 0.7) }
                    }
                    .buttonStyle(.plain)

                    Button {
                        exitSelection()
                    } label: {
                        Text("完成")
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 12)
                            .frame(height: 29)
                            .background(Self.amber, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            } else {
                HStack(spacing: 6) {
                    PhotosPicker(selection: $pickerItems,
                                 maxSelectionCount: 200,
                                 matching: .images) {
                        chip(icon: "photo.badge.plus", title: "导入", tint: Self.amber)
                    }
                    .tint(Self.inkTitle)
                    .contextMenu {
                        Button {
                            showingFileImporter = true
                        } label: {
                            Label("从文件导入 RAW / JPEG", systemImage: "folder")
                        }
                    }
                    .accessibilityLabel("导入照片")

                    if !model.library.isEmpty {
                        Button {
                            enterSelection()
                        } label: {
                            chip(icon: "checklist", title: "多选", tint: Self.inkChip)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("多选")
                    }

                    Button {
                        showingSettings = true
                    } label: {
                        chip(icon: "gearshape", title: "设置", tint: Self.inkChip)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("设置")
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .onChange(of: pickerItems) { _, items in
            guard !items.isEmpty else { return }
            Task { @MainActor in
                await model.importPickedItems(items)
                pickerItems = []
            }
        }
    }

    nonisolated private func chip(icon: String, title: String, tint: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(tint)
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Self.inkChip)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .frame(height: 29)
        .background(Self.chipBG, in: Capsule())
        .overlay { Capsule().strokeBorder(Self.chipBorder, lineWidth: 0.7) }
    }

    private var subtitle: String {
        if selecting { return "支持批量换卷、导出、印样(2–9张)与删除" }
        if model.library.isEmpty { return "0 项 · 返回拍摄或导入照片" }
        return "\(model.library.count) 项 · 长按可多选"
    }

    private func clipboardStrip(_ recipe: PhotoRecipe) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "doc.on.doc.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Self.inkSub)
            Text("剪贴板配方")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Self.inkSub)
            Text(model.filmName(for: recipe.filmStock))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Self.inkTitle)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Spacer(minLength: 0)
            Text(model.recipeSourcePhotoID != nil
                 ? "来源照片已锁定"
                 : (selecting ? "选择后粘贴" : "长按照片可复制"))
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Self.inkSub.opacity(0.85))
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(Self.chipBG, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Self.chipBorder, lineWidth: 0.7)
        }
    }

    // MARK: - the wall (3 columns, 2 pt gutters, 0.86 portrait tiles)

    private var wall: some View {
        LazyVGrid(columns: columns, spacing: 2) {
            ForEach(model.library) { photo in
                galleryTile(photo)
            }
        }
    }

    private func galleryTile(_ photo: LibraryPhoto) -> some View {
        let isRecipeSource = model.recipeSourcePhotoID == photo.id
        let index = selectedOrder.firstIndex(of: photo.id)
        let isSelected = index != nil
        let shape = RoundedRectangle(cornerRadius: 2, style: .continuous)

        return Self.tileBG
            .aspectRatio(0.86, contentMode: .fit)
            .overlay {
                ZStack {
                    Image(uiImage: photo.thumbnail)
                        .resizable()
                        .scaledToFill()
                        .saturation(isRecipeSource ? 0.15 : 1)
                    if isSelected {
                        Self.amber.opacity(0.16)
                    }
                }
            }
            .clipShape(shape)
            .overlay {
                if isSelected {
                    shape.strokeBorder(Self.amber, lineWidth: 2)
                }
            }
            .overlay(alignment: .topLeading) {
                if selecting {
                    selectionBadge(index: index, locked: isRecipeSource)
                        .padding(6)
                }
            }
            .overlay(alignment: .topTrailing) {
                if isRecipeSource && !selecting {
                    selectionBadge(index: nil, locked: true)
                        .padding(6)
                }
            }
            .contentShape(shape)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(photo.name)
            .accessibilityValue(isRecipeSource ? "配方来源，已锁定" : (isSelected ? "已选择" : ""))
            .contextMenu { tileMenu(photo, isRecipeSource: isRecipeSource) }
            .onTapGesture {
                if selecting {
                    guard !isRecipeSource else { return }
                    toggleSelection(photo.id)
                } else {
                    Task { @MainActor in await model.openLibraryPhoto(photo.id) }
                }
            }
    }

    @ViewBuilder
    private func selectionBadge(index: Int?, locked: Bool) -> some View {
        if locked {
            ZStack {
                Circle().fill(Color.black.opacity(0.48))
                Circle().strokeBorder(Color.white.opacity(0.45), lineWidth: 1.2)
                Image(systemName: "lock.fill")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.86))
            }
            .frame(width: 22, height: 22)
        } else {
            ZStack {
                Circle()
                    .fill(index != nil ? Self.amber : Color.black.opacity(0.53))
                Circle()
                    .strokeBorder(index != nil ? Self.amber : Color.white.opacity(0.72), lineWidth: 1.2)
                if let index {
                    Text("\(index + 1)")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(.black)
                }
            }
            .frame(width: 22, height: 22)
        }
    }

    @ViewBuilder
    private func tileMenu(_ photo: LibraryPhoto, isRecipeSource: Bool) -> some View {
        Button {
            Task { @MainActor in await model.openLibraryPhoto(photo.id) }
        } label: {
            Label("编辑", systemImage: "slider.horizontal.3")
        }
        if !isRecipeSource {
            Button {
                enterSelection(including: photo.id)
            } label: {
                Label("多选", systemImage: "checklist")
            }
        }
        Button {
            copyRecipe(from: photo.id)
        } label: {
            Label("复制配方", systemImage: "doc.on.doc")
        }
        if model.clipboardRecipe != nil, !isRecipeSource {
            Button {
                pasteRecipe(to: [photo.id])
            } label: {
                Label("粘贴配方", systemImage: "doc.on.clipboard")
            }
        }
        if !isRecipeSource {
            Button {
                poster(for: photo.id)
            } label: {
                Label("生成 4:5 配方海报", systemImage: "photo.artframe")
            }
        }
        Divider()
        Button(role: .destructive) {
            deleteIDs = [photo.id]
            showingDelete = true
        } label: {
            Label("删除", systemImage: "trash")
        }
    }

    // MARK: - selection

    private func enterSelection(including id: UUID? = nil) {
        selecting = true
        selectedOrder = []
        if let id, id != model.recipeSourcePhotoID {
            selectedOrder = [id]
        }
    }

    private func exitSelection() {
        selecting = false
        selectedOrder = []
    }

    private func toggleSelection(_ id: UUID) {
        if let index = selectedOrder.firstIndex(of: id) {
            selectedOrder.remove(at: index)
        } else {
            selectedOrder.append(id)
        }
    }

    private func toggleSelectAll() {
        if allSelected {
            selectedOrder = []
        } else {
            selectedOrder = selectableIDs
        }
    }

    private var batchDock: some View {
        HStack(spacing: 0) {
            dockButton(icon: "camera.filters", label: "批量换卷",
                       enabled: !validSelected.isEmpty, tint: Self.amber) {
                batchRecolourSelected()
            }
            dockButton(icon: "square.grid.3x3", label: contactLabel,
                       enabled: (2...9).contains(validSelected.count), tint: Self.amber) {
                contactSheetSelected()
            }
            dockButton(icon: "square.and.arrow.down", label: "批量导出",
                       enabled: !validSelected.isEmpty,
                       tint: Color(red: 0.949, green: 0.949, blue: 0.961)) {
                batchExportSelected()
            }
            dockButton(icon: "trash", label: validSelected.isEmpty ? "删除" : "删除(\(validSelected.count))",
                       enabled: !validSelected.isEmpty, tint: Self.dangerTint) {
                deleteIDs = validSelected
                showingDelete = true
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity)
        .background(Self.dockBG.opacity(0.93), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Self.amber.opacity(0.35), lineWidth: 0.75)
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 12)
    }

    private var contactLabel: String {
        let count = validSelected.count
        return (2...9).contains(count) ? "印样(\(count))" : "印样(2-9)"
    }

    private func dockButton(icon: String, label: String, enabled: Bool, tint: Color,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .regular))
                Text(label)
                    .font(.system(size: 10.5, weight: enabled ? .semibold : .regular))
                    .lineLimit(1)
            }
            .foregroundStyle(enabled ? tint : Self.disabledTint)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    private func copyRecipe(from id: UUID) {
        selectedOrder.removeAll { $0 == id }
        model.copyRecipe(from: id)
    }

    private func pasteRecipe(to ids: Set<UUID>) {
        guard !ids.isEmpty, model.clipboardRecipe != nil else { return }
        Task { @MainActor in
            await model.pasteRecipe(to: ids)
            exitSelection()
        }
    }

    // MARK: - batch operations

    private func batchExportSelected() {
        let ids = validSelected
        guard !ids.isEmpty else { return }
        exitSelection()
        Task { @MainActor in await model.batchExport(ids: ids) }
    }

    private func batchRecolourSelected() {
        let ids = validSelected
        guard !ids.isEmpty else { return }
        let film = model.filmStock
        Task { @MainActor in
            await model.batchChangeFilm(ids: ids, film: film)
            exitSelection()
        }
    }

    private func contactSheetSelected() {
        let ids = validSelected
        guard (2...9).contains(ids.count) else { return }
        exitSelection()
        Task { @MainActor in await model.makeContactSheet(ids: ids) }
    }

    private func poster(for id: UUID) {
        Task { @MainActor in await model.makeRecipePoster(for: id) }
    }

    // MARK: - empty, busy, toast

    private var emptyState: some View {
        VStack(spacing: 6) {
            Text("还没有照片")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Color(red: 0.863, green: 0.863, blue: 0.886))
            Text("返回拍摄，或点击右上角「导入」选择旧照片冲成胶片")
                .font(.system(size: 12))
                .foregroundStyle(Color(red: 0.447, green: 0.447, blue: 0.486))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 220)
    }

    private func busyOverlay(_ text: String) -> some View {
        ZStack {
            Color.black.opacity(0.20).ignoresSafeArea()
            HStack(spacing: 12) {
                ProgressView()
                    .controlSize(.regular)
                    .tint(Color.labCream)
                Text(text)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.labCream)
            }
            .padding(.horizontal, 22)
            .frame(minHeight: 58)
            .labGlass(in: Capsule())
            .shadow(color: .black.opacity(0.32), radius: 24, y: 10)
        }
    }

    private func toast(_ text: String) -> some View {
        Text(text)
            .font(.footnote.weight(.medium))
            .foregroundStyle(Color.labCream)
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 17)
            .frame(minHeight: 40)
            .labGlass(in: Capsule())
            .shadow(color: .black.opacity(0.32), radius: 20, y: 8)
            .allowsHitTesting(false)
    }
}
