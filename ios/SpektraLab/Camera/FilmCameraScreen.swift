//  FilmCameraScreen.swift — the in-app film camera, in the wall's design language.
//
//  A TRED-style shooting surface: full-bleed live viewfinder through the
//  chosen film's LUT, lens stops (0.5× / 1× / 3×) with pinch zoom, flash,
//  self-timer (3 / 5 / 10 s), tap-to-focus, an AE/AF lock, an electronic
//  horizon level and an original-vs-film split compare. The film strip sits
//  along the bottom so the roll is chosen before the shutter; a shot is filed
//  on the wall straight away and opens in the darkroom.

import AVFoundation
import SwiftUI
import UIKit

struct FilmCameraScreen: View {
    var onClose: (() -> Void)? = nil
    @EnvironmentObject private var model: ViewModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var camera = FilmCameraController()
    @StateObject private var horizon = HorizonLevelSensor()
    @State private var selectedFilm = ""
    @State private var pinchAnchor: CGFloat?
    @State private var focusReticle: FocusReticle?
    @State private var bakeTask: Task<Void, Never>?
    @State private var previewCalibrating = false
    @State private var splitFraction: CGFloat = 0.5
    @State private var showWhiteBalance = false
    @State private var showingStyleSheet = false
    @State private var showExposureSlider = false
    @State private var exposureHideTask: Task<Void, Never>?
    @State private var pendingCaptures: [PendingCapture] = []
    @State private var captureDrainTask: Task<Void, Never>?

    private struct FocusReticle: Equatable {
        let id: UUID
        let point: CGPoint
    }

    /// A shot waiting to be filed on the wall. The camera no longer jumps to
    /// the wall after a capture, so frames are filed in the background in
    /// order while the shutter stays ready.
    private enum PendingCapture {
        case still(FilmShot, film: String)
        case burst([Data], film: String)
    }

    var body: some View {
        ZStack {
            viewfinderStage
            controlChrome
            overlayAlerts
        }
        .animation(.easeOut(duration: 0.2), value: camera.notice)
        .preferredColorScheme(.dark)
        .statusBarHidden(true)
        .task {
            if selectedFilm.isEmpty { selectedFilm = model.filmStock }
            applyPreviewFilm(selectedFilm)
            camera.start()
            horizon.start()
        }
        .onChange(of: selectedFilm) { oldFilm, film in
            // The `.task` assignment from "" is handled by the task itself.
            guard !oldFilm.isEmpty else { return }
            applyPreviewFilm(film)
        }
        .onDisappear {
            bakeTask?.cancel()
            bakeTask = nil
            exposureHideTask?.cancel()
            exposureHideTask = nil
            focusReticle = nil
            horizon.stop()
            camera.stop()
        }
        .onChange(of: camera.shot) { _, shot in
            guard let shot else { return }
            camera.shot = nil
            // A custom LUT style is handed to the darkroom as a recipe (not
            // baked into the pixels), and the film stock is bypassed so the
            // viewfinder and the print agree: original + style LUT. The
            // capture stays on the camera — the frame is filed on the wall
            // in the background, so the next shot can follow straight away.
            let film = shot.styleID == nil ? selectedFilm : StockCatalog.noEffectID
            pendingCaptures.append(.still(shot, film: film))
            drainCaptures()
        }
        .onChange(of: camera.burstShots) { _, shots in
            guard let shots, !shots.isEmpty else { return }
            camera.burstShots = nil
            // Burst frames were baked with the look; file them as they are.
            let stock = camera.selectedStyleID == nil ? selectedFilm : StockCatalog.noEffectID
            pendingCaptures.append(.burst(shots.map(\.data), film: stock))
            drainCaptures()
        }
        .onChange(of: camera.splitCompare) { _, on in
            if on { camera.setSplitFraction(splitFraction) }
        }
        .sheet(isPresented: $showingStyleSheet) {
            StyleLUTSheet(selectedID: camera.selectedStyleID) { id in
                showingStyleSheet = false
                if let id {
                    camera.setStyleLUT(id)
                } else {
                    camera.setStyleLUT(nil)
                    applyPreviewFilm(selectedFilm)
                }
            }
        }
    }

    // MARK: - body layers

    private var viewfinderStage: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            FilmViewfinderView(renderer: camera.renderer)
                .ignoresSafeArea()
                .allowsHitTesting(false)

            // Double exposure: the first frame glows through the viewfinder
            // while the second one is being framed.
            if camera.pendingExposureImage != nil {
                doubleExposurePreview
            }

            touchSurface

            LinearGradient(colors: [.black.opacity(0.5), .clear, .black.opacity(0.62)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .allowsHitTesting(false)

            if camera.splitCompare {
                splitCompareOverlay
            }

            if camera.brightLineEnabled {
                brightLineOverlay
            }

            if showExposureSlider {
                exposureSlider
                    .transition(.opacity)
            }

            horizonLevel
        }
    }

    /// Vertical EV dial revealed after tapping the viewfinder: drag up for
    /// brighter, down for darker; it fades away a few seconds after the last
    /// touch.
    private var exposureSlider: some View {
        let range = camera.exposureBiasRange
        let span = max(Double(range.upperBound - range.lowerBound), 0.01)
        let fraction = max(0, min(1, Double(camera.exposureBias - range.lowerBound) / span))
        return VStack(spacing: 6) {
            Image(systemName: "sun.max.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.92))
            GeometryReader { geo in
                let trackHeight = geo.size.height
                ZStack(alignment: .bottom) {
                    Capsule()
                        .fill(Color.white.opacity(0.24))
                        .frame(width: 3, height: trackHeight)
                    Capsule()
                        .fill(Color.white.opacity(0.9))
                        .frame(width: 3, height: max(trackHeight * CGFloat(fraction), 3))
                    Circle()
                        .fill(Color.white)
                        .frame(width: 14, height: 14)
                        .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                        .position(x: geo.size.width / 2,
                                  y: trackHeight * (1 - CGFloat(fraction)))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let f = max(0, min(1, 1 - Double(value.location.y / max(trackHeight, 1))))
                            camera.setExposureBias(range.lowerBound + Float(f) * (range.upperBound - range.lowerBound))
                        }
                        .onEnded { _ in scheduleExposureHide() }
                )
            }
            .frame(width: 30, height: 130)
            Text(evLabel(camera.exposureBias))
                .font(.system(size: 10, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .frame(height: 18)
                .background(Color.black.opacity(0.45), in: Capsule())
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 8)
        .background(Color.black.opacity(0.38), in: Capsule())
        .overlay {
            Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        .padding(.trailing, 12)
        .zIndex(5)
    }

    private func evLabel(_ value: Float) -> String {
        if abs(value) < 0.05 { return "0 EV" }
        return String(format: "%+.1f EV", value)
    }

    private func revealExposureSlider() {
        withAnimation(.easeOut(duration: 0.18)) { showExposureSlider = true }
        scheduleExposureHide()
    }

    private func scheduleExposureHide() {
        exposureHideTask?.cancel()
        exposureHideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { showExposureSlider = false }
        }
    }

    /// The viewfinder's touch surface: pinch to zoom, tap to focus. It sits
    /// below the controls, so buttons keep working.
    private var touchSurface: some View {
        GeometryReader { geo in
            Color.clear
                .contentShape(Rectangle())
                .gesture(
                    MagnificationGesture()
                        .onChanged { value in
                            if pinchAnchor == nil { pinchAnchor = camera.zoomDisplay }
                            camera.setZoom(displayFactor: (pinchAnchor ?? 1) * value)
                        }
                        .onEnded { _ in pinchAnchor = nil }
                )
                .simultaneousGesture(
                    SpatialTapGesture()
                        .onEnded { value in
                            camera.focus(atViewPoint: value.location, viewSize: geo.size)
                            showFocusReticle(at: value.location)
                            revealExposureSlider()
                        }
                )
        }
        .ignoresSafeArea()
    }

    private var controlChrome: some View {
        VStack(spacing: 0) {
            topBar
            Spacer(minLength: 0)
            if camera.countdown > 0 {
                countdownBadge
                    .padding(.bottom, 18)
            }
            if camera.isRecording {
                recordingBadge
                    .padding(.bottom, 14)
            }
            bottomDeck
        }
        .zIndex(5)
    }

    private var overlayAlerts: some View {
        ZStack {
            if let reticle = focusReticle {
                FocusReticleView()
                    .position(reticle.point)
                    .id(reticle.id)
                    .allowsHitTesting(false)
                    .zIndex(6)
            }
            if let message = camera.errorMessage {
                errorCard(message)
                    .zIndex(10)
            }
            if let busy = model.libraryBusy {
                busyCard(busy)
                    .zIndex(10)
            }
            noticeToast
        }
    }

    private var noticeToast: some View {
        Group {
            if let notice = camera.notice {
                Text(notice)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.labCream)
                    .padding(.horizontal, 16)
                    .frame(height: 36)
                    .background(Color.black.opacity(0.66), in: Capsule())
                    .overlay {
                        Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
                    }
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, 68)
                    .zIndex(9)
                    .allowsHitTesting(false)
            }
        }
    }

    private func closeCamera() {
        if let onClose {
            onClose()
        } else {
            dismiss()
        }
    }

    /// File queued captures one at a time, waiting out any library work in
    /// progress (a previous save, a batch action) so nothing is dropped.
    private func drainCaptures() {
        guard captureDrainTask == nil, !pendingCaptures.isEmpty else { return }
        captureDrainTask = Task { @MainActor in
            while !pendingCaptures.isEmpty {
                let job = pendingCaptures.removeFirst()
                while model.libraryBusy != nil {
                    try? await Task.sleep(for: .milliseconds(60))
                }
                switch job {
                case .still(let shot, let film):
                    await model.importCapturedPhoto(data: shot.data,
                                                    filmStock: film,
                                                    styleID: shot.styleID,
                                                    typeHint: shot.typeHint,
                                                    grade: shot.grade,
                                                    openEditor: false)
                case .burst(let frames, let film):
                    await model.importBurstPhotos(frames, filmStock: film, styleID: nil)
                }
                try? await Task.sleep(for: .milliseconds(30))
            }
            captureDrainTask = nil
        }
    }

    /// Switch the viewfinder to `id`. The analytic table shows at once; the
    /// cube baked by the real engine replaces it as soon as the bake (or its
    /// cache) is ready, so the preview matches the darkroom's print.
    private func applyPreviewFilm(_ id: String) {
        bakeTask?.cancel()
        bakeTask = nil
        previewCalibrating = false
        camera.setStyleLUT(nil)
        guard let stock = model.films.first(where: { $0.id == id }) else {
            camera.setPreviewFilm(nil)
            return
        }
        camera.setPreviewFilm(stock)
        previewCalibrating = true
        bakeTask = Task { @MainActor in
            let cube = await model.bakedPreviewLUT(for: stock)
            guard !Task.isCancelled, selectedFilm == stock.id else { return }
            if let cube {
                camera.setBakedPreview(cube: cube, dimension: PreviewLUTBaker.dimension)
            }
            previewCalibrating = false
        }
    }

    private func showFocusReticle(at point: CGPoint) {
        let reticle = FocusReticle(id: UUID(), point: point)
        withAnimation(.easeOut(duration: 0.16)) { focusReticle = reticle }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(900))
            guard focusReticle?.id == reticle.id else { return }
            withAnimation(.easeOut(duration: 0.25)) { focusReticle = nil }
        }
    }

    // MARK: - top bar

    private var topBar: some View {
        HStack(spacing: 6) {
            roundButton(systemName: "xmark", label: "关闭相机") { closeCamera() }
            Spacer(minLength: 0)
            if camera.hasFlash {
                statePill(title: camera.flash == .off ? "闪光" : camera.flash.title,
                          systemName: camera.flash == .off ? "bolt.slash.fill" : "bolt.fill",
                          active: camera.flash != .off) {
                    camera.cycleFlash()
                }
            }
            statePill(title: camera.timerSeconds == 0 ? "定时" : "\(camera.timerSeconds)s",
                      systemName: "timer",
                      active: camera.timerSeconds > 0) {
                camera.cycleTimer()
            }
            roundToggle(systemName: camera.focusLocked ? "lock.fill" : "lock.open",
                        active: camera.focusLocked,
                        label: camera.focusLocked ? "解除 AE/AF 锁定" : "AE/AF 锁定") {
                if camera.focusLocked {
                    camera.unlockFocusAndExposure()
                } else {
                    camera.lockFocusAndExposure()
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 14)
        .padding(.top, 10)
    }

    private func roundButton(systemName: String, label: String,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.labCream)
                .frame(width: 40, height: 40)
                .background(Color.black.opacity(0.42), in: Circle())
                .overlay {
                    Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 1)
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func roundToggle(systemName: String, active: Bool, label: String,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(active ? Color.labRed : Color.labCream.opacity(0.92))
                .frame(width: 40, height: 40)
                .background(Color.black.opacity(0.42), in: Circle())
                .overlay {
                    Circle().strokeBorder(active ? Color.labRed.opacity(0.75)
                                                 : Color.white.opacity(0.22),
                                         lineWidth: 1)
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func statePill(title: String, systemName: String, active: Bool,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemName)
                    .font(.system(size: 12, weight: .semibold))
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize()
            }
            .foregroundStyle(active ? Color.labRed : Color.labCream.opacity(0.92))
            .padding(.horizontal, 11)
            .frame(height: 38)
            .background(Color.black.opacity(0.42), in: Capsule())
            .overlay {
                Capsule().strokeBorder(active ? Color.labRed.opacity(0.70)
                                              : Color.white.opacity(0.22),
                                       lineWidth: 1)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    // MARK: - horizon level

    private var horizonLevel: some View {
        GeometryReader { geo in
            let width = min(geo.size.width * 0.40, 168)
            let tilt = horizon.tilt
            // Keep the guide hidden when the phone is nowhere near upright —
            // a line spinning at steep angles is just noise.
            let visible = abs(tilt) < 14
            ZStack {
                Rectangle()
                    .fill(Color.white.opacity(0.55))
                    .frame(width: 1, height: 9)
                RoundedRectangle(cornerRadius: 1)
                    .fill(horizon.isLevel
                          ? Color(red: 1.0, green: 0.83, blue: 0.36)
                          : Color.white.opacity(0.42))
                    .frame(width: width, height: horizon.isLevel ? 2 : 1.4)
                    .rotationEffect(.degrees(tilt))
            }
            .opacity(visible ? (horizon.isLevel ? 0.95 : 0.5) : 0)
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
            .animation(.easeOut(duration: 0.12), value: horizon.isLevel)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .zIndex(6)
    }

    // MARK: - split compare

    private var splitCompareOverlay: some View {
        GeometryReader { geo in
            let x = splitFraction * geo.size.width
            ZStack(alignment: .topLeading) {
                Path { path in
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: geo.size.height))
                }
                .stroke(Color.white.opacity(0.92), lineWidth: 1.2)

                // Drag handle at the middle of the divider.
                Circle()
                    .fill(Color.white.opacity(0.95))
                    .frame(width: 22, height: 22)
                    .overlay {
                        Image(systemName: "arrow.left.and.right")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Color.black.opacity(0.7))
                    }
                    .position(x: x, y: geo.size.height * 0.52)

                Text("原片")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(Color.black.opacity(0.45), in: Capsule())
                    .position(x: geo.size.width * 0.14, y: 92)
                Text("胶片")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(Color.black.opacity(0.45), in: Capsule())
                    .position(x: geo.size.width * 0.86, y: 92)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let f = min(max(value.location.x / max(geo.size.width, 1), 0.05), 0.95)
                        splitFraction = f
                        camera.setSplitFraction(f)
                    }
            )
        }
        .ignoresSafeArea()
        .zIndex(4)
    }

    // MARK: - bottom deck

    private var bottomDeck: some View {
        VStack(spacing: 8) {
            modeBar
            if camera.captureMode != .video {
                if camera.doubleExposureEnabled {
                    doubleExposureBar
                }
                toolsRow
                if camera.lensStops.count > 1 {
                    lensPicker
                }
                if showWhiteBalance {
                    whiteBalancePanel
                } else {
                    filmStrip
                }
            } else {
                videoInfoBar
            }
            shutterRow
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 14)
    }

    // MARK: - capture mode

    private var modeBar: some View {
        HStack(spacing: 4) {
            ForEach(CameraCaptureMode.allCases) { mode in
                Button {
                    camera.setCaptureMode(mode)
                } label: {
                    Text(mode.title)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(camera.captureMode == mode ? Color.labInk
                                                                    : Color.labCream.opacity(0.85))
                        .padding(.horizontal, 16)
                        .frame(height: 28)
                        .background(camera.captureMode == mode ? Color.labCream : Color.clear,
                                    in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(mode.title)
            }
        }
        .padding(4)
        .background(Color.black.opacity(0.42), in: Capsule())
        .overlay {
            Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
        }
    }

    private var videoInfoBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(VideoResolution.allCases) { resolution in
                    videoChip(title: resolution.title, active: camera.videoResolution == resolution) {
                        camera.setVideoResolution(resolution)
                    }
                }
                Rectangle()
                    .fill(Color.white.opacity(0.2))
                    .frame(width: 1, height: 16)
                    .padding(.horizontal, 2)
                ForEach(VideoFrameRate.allCases) { rate in
                    videoChip(title: rate.title, active: camera.videoFrameRate == rate) {
                        camera.setVideoFrameRate(rate)
                    }
                }
                Rectangle()
                    .fill(Color.white.opacity(0.2))
                    .frame(width: 1, height: 16)
                    .padding(.horizontal, 2)
                Button {
                    camera.cycleShutterSound()
                } label: {
                    Text("快门·\(camera.shutterSound.title)")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.labCream.opacity(0.9))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .background(Color.white.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
        }
        .frame(height: 40)
        .background(Color.black.opacity(0.46),
                    in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.white.opacity(0.15), lineWidth: 1)
        }
        .disabled(camera.isRecording)
    }

    private func videoChip(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(active ? Color.labInk : Color.labCream.opacity(0.9))
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(active ? Color.labCream : Color.white.opacity(0.12), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private var recordingBadge: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(Color.labRed)
                .frame(width: 10, height: 10)
            Text(camera.recordingTimeLabel)
                .font(.system(size: 18, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 16)
        .frame(height: 40)
        .background(Color.black.opacity(0.55), in: Capsule())
        .overlay {
            Capsule().strokeBorder(Color.white.opacity(0.2), lineWidth: 1)
        }
        .accessibilityLabel("正在录制 \(camera.recordingTimeLabel)")
    }

    // MARK: - tool strip

    private var toolsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                toolPill(title: "对比", active: camera.splitCompare) {
                    withAnimation(.easeOut(duration: 0.15)) { camera.toggleSplitCompare() }
                }
                toolPill(title: "框线", active: camera.brightLineEnabled) {
                    camera.toggleBrightLine()
                }
                toolPill(title: camera.doubleExposureEnabled ? "双曝·开" : "双曝",
                         active: camera.doubleExposureEnabled) {
                    camera.toggleDoubleExposure()
                }
                toolPill(title: "片边", active: model.filmBorderEnabled) {
                    model.setFilmBorderEnabled(!model.filmBorderEnabled)
                }
                toolPill(title: camera.kelvin == 6500 && camera.tintTone == 0
                              ? "色温" : "\(Int(camera.kelvin))K",
                         active: showWhiteBalance || camera.kelvin != 6500 || camera.tintTone != 0) {
                    withAnimation(.easeOut(duration: 0.18)) { showWhiteBalance.toggle() }
                }
                toolPill(title: camera.tiltShift < 0.01 ? "移轴" : "移轴·\(Int((camera.tiltShift * 100).rounded()))%",
                         active: camera.tiltShift > 0.01) {
                    camera.cycleTiltShift()
                }
                toolPill(title: "预览", active: camera.previewLUTEnabled) {
                    camera.togglePreviewLUT()
                }
                toolPill(title: styleLabel, active: camera.selectedStyleID != nil) {
                    showingStyleSheet = true
                }
                toolPill(title: camera.rawEnabled ? "RAW 开" : "RAW", active: camera.rawEnabled) {
                    camera.toggleRAW()
                }
                toolPill(title: camera.burstEnabled ? "连拍·开" : "连拍", active: camera.burstEnabled) {
                    camera.toggleBurst()
                }
                toolPill(title: "快门·\(camera.shutterSound.title)",
                         active: camera.shutterSound != .leicaM) {
                    camera.cycleShutterSound()
                }
            }
            .padding(.horizontal, 2)
        }
    }

    private var styleLabel: String {
        guard let id = camera.selectedStyleID,
              let style = StyleLUTLibrary.shared.styles.first(where: { $0.id == id }) else {
            return "风格"
        }
        return style.shortTag
    }

    private func toolPill(title: String, active: Bool,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(active ? Color.labInk : Color.labCream.opacity(0.88))
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(active ? Color.labCream : Color.black.opacity(0.42), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(active ? Color.clear : Color.white.opacity(0.18), lineWidth: 1)
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private var doubleExposureBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "square.on.square")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.labRed)
            Text(camera.pendingExposureImage == nil ? "双曝 · 第 1 张" : "双曝 · 第 2 张")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.labCream)
            Spacer(minLength: 0)
            Button {
                camera.cycleDoubleExposureMode()
            } label: {
                Text(camera.doubleExposureMode.title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.labCream)
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(Color.white.opacity(0.12), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("切换混光模式")
            if camera.pendingExposureImage != nil {
                Button {
                    camera.clearPendingExposure()
                } label: {
                    Text("重拍")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.labCream)
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .background(Color.white.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("重拍第一张")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(Color.black.opacity(0.5), in: Capsule())
        .overlay {
            Capsule().strokeBorder(Color.white.opacity(0.15), lineWidth: 1)
        }
    }

    // MARK: - white balance deck

    private var whiteBalancePanel: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Text("色温")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.labCream.opacity(0.8))
                    .frame(width: 30, alignment: .leading)
                Slider(value: Binding(get: { camera.kelvin },
                                      set: { camera.setWhiteBalance(kelvin: $0, tint: camera.tintTone) }),
                       in: 2500...8500, step: 50)
                    .tint(Color.labRed)
                Text("\(Int(camera.kelvin))K")
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Color.labCream)
                    .frame(width: 48, alignment: .trailing)
            }
            HStack(spacing: 8) {
                Text("色调")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.labCream.opacity(0.8))
                    .frame(width: 30, alignment: .leading)
                Slider(value: Binding(get: { camera.tintTone },
                                      set: { camera.setWhiteBalance(kelvin: camera.kelvin, tint: $0) }),
                       in: -100...100, step: 1)
                    .tint(Color.labRed)
                Text(String(format: "%+.0f", camera.tintTone))
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Color.labCream)
                    .frame(width: 48, alignment: .trailing)
            }
            HStack {
                Button {
                    camera.setWhiteBalance(kelvin: 6500, tint: 0)
                } label: {
                    Text("重置 6500K")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.labCream.opacity(0.85))
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(Color.white.opacity(0.10), in: Capsule())
                }
                .buttonStyle(.plain)
                Spacer()
                Button {
                    withAnimation(.easeOut(duration: 0.18)) { showWhiteBalance = false }
                } label: {
                    Text("完成")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.labInk)
                        .padding(.horizontal, 14)
                        .frame(height: 28)
                        .background(Color.labCream, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(Color.black.opacity(0.52),
                    in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.white.opacity(0.15), lineWidth: 1)
        }
    }

    // MARK: - bright-line viewfinder frame

    private var brightLineOverlay: some View {
        GeometryReader { geo in
            let zoom = max(camera.zoomDisplay, 0.01)
            let fraction: CGFloat = min(max(0.62 / zoom, 0.28), 0.88)
            let width = geo.size.width * fraction
            let height = min(width * 4 / 3, geo.size.height * 0.62)
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height * 0.42)
            let rect = CGRect(x: center.x - width / 2, y: center.y - height / 2,
                              width: width, height: height)
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(Color.white.opacity(0.75), lineWidth: 1.2)
                    .frame(width: width, height: height)
                    .position(center)
                // corner ticks
                Path { path in
                    let tick: CGFloat = 14
                    path.move(to: CGPoint(x: rect.minX, y: rect.minY))
                    path.addLine(to: CGPoint(x: rect.minX + tick, y: rect.minY))
                    path.move(to: CGPoint(x: rect.minX, y: rect.minY))
                    path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + tick))
                    path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
                    path.addLine(to: CGPoint(x: rect.maxX - tick, y: rect.minY))
                    path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
                    path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + tick))
                    path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
                    path.addLine(to: CGPoint(x: rect.minX + tick, y: rect.maxY))
                    path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
                    path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - tick))
                    path.move(to: CGPoint(x: rect.maxX, y: rect.maxY))
                    path.addLine(to: CGPoint(x: rect.maxX - tick, y: rect.maxY))
                    path.move(to: CGPoint(x: rect.maxX, y: rect.maxY))
                    path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - tick))
                }
                .stroke(Color.white.opacity(0.95), lineWidth: 2.2)
                Text(focalLabel)
                    .font(.system(size: 10, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Color.white.opacity(0.78))
                    .position(x: center.x, y: rect.maxY + 14)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .zIndex(5)
    }

    private var focalLabel: String {
        let focal = Int((24 * Double(camera.zoomDisplay)).rounded())
        return "\(focal)mm"
    }

    // MARK: - double exposure overlay

    private var doubleExposurePreview: some View {
        Group {
            if let image = camera.pendingExposureImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .ignoresSafeArea()
                    .opacity(0.55)
                    .blendMode(swiftBlendMode)
                    .allowsHitTesting(false)
            }
        }
        .zIndex(3)
    }

    private var swiftBlendMode: BlendMode {
        switch camera.doubleExposureMode {
        case .filmAdd: return .plusLighter
        case .silhouette: return .screen
        case .highlight: return .lighten
        case .shadow: return .darken
        case .dream: return .softLight
        }
    }

    private var lensPicker: some View {
        HStack(spacing: 2) {
            ForEach(camera.lensStops) { stop in
                Button {
                    camera.selectLens(stop.id)
                } label: {
                    Text(stop.label)
                        .font(.system(size: 12, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(camera.activeLensID == stop.id ? Color.labInk : Color.labCream.opacity(0.88))
                        .frame(width: 46, height: 30)
                        .background(camera.activeLensID == stop.id ? Color.labCream : Color.clear,
                                    in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("切换到 \(stop.label)")
            }
        }
        .padding(4)
        .background(Color.black.opacity(0.42), in: Capsule())
        .overlay {
            Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
        }
    }

    private var filmStrip: some View {
        VStack(spacing: 6) {
            Text(currentFilmName)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.labCream.opacity(0.82))
                .lineLimit(1)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach([StockCatalog.noEffectStock] + model.films) { stock in
                            Button {
                                selectedFilm = stock.id
                            } label: {
                                VStack(spacing: 2) {
                                    StockArtwork(stock: stock)
                                        .frame(width: 28, height: 36)
                                        .overlay {
                                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                .stroke(selectedFilm == stock.id ? Color.labRed : Color.clear,
                                                        lineWidth: 2)
                                        }
                                    Text(shortName(stock))
                                        .font(.system(size: 8, weight: .semibold))
                                        .foregroundStyle(selectedFilm == stock.id
                                                         ? Color.labCream
                                                         : Color.labCream.opacity(0.5))
                                        .lineLimit(1)
                                        .frame(width: 54)
                                }
                                .padding(.vertical, 5)
                                .padding(.horizontal, 2)
                                .background(selectedFilm == stock.id ? Color.white.opacity(0.09) : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .id(stock.id)
                            .accessibilityLabel(stock.name)
                        }
                    }
                    .padding(.horizontal, 8)
                }
                .frame(height: 70)
                .onAppear { scrollFilm(proxy) }
                .onChange(of: selectedFilm) { _, _ in
                    withAnimation(.easeOut(duration: 0.18)) { scrollFilm(proxy) }
                }
            }
        }
        .padding(.top, 6)
        .padding(.bottom, 2)
        .frame(maxWidth: .infinity)
        .background(Color.black.opacity(0.46),
                    in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.white.opacity(0.15), lineWidth: 1)
        }
    }

    private func scrollFilm(_ proxy: ScrollViewProxy) {
        guard !selectedFilm.isEmpty else { return }
        proxy.scrollTo(selectedFilm, anchor: .center)
    }

    private var currentFilmName: String {
        if selectedFilm == StockCatalog.noEffectID {
            return previewCalibrating ? "无效果 · 校准中…" : "无效果 · 原片"
        }
        let name = model.films.first(where: { $0.id == selectedFilm })?.name ?? "选择胶片"
        return previewCalibrating ? "\(name) · 校准中…" : name
    }

    private func shortName(_ stock: Stock) -> String {
        var name = stock.name
        for prefix in ["Kodak ", "Fujifilm ", "Ilford ", "CineStill "] {
            name = name.replacingOccurrences(of: prefix, with: "")
        }
        return String(name.split(separator: " ").prefix(2).joined(separator: " "))
    }

    private var shutterRow: some View {
        HStack {
            Button {
                guard let first = model.library.first else { return }
                closeCamera()
                Task { @MainActor in await model.openLibraryPhoto(first.id) }
            } label: {
                Group {
                    if let thumb = model.library.first?.thumbnail {
                        Image(uiImage: thumb)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Image(systemName: "photo.on.rectangle")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Color.labCream.opacity(0.78))
                    }
                }
                .frame(width: 46, height: 46)
                .background(Color.white.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.24), lineWidth: 1)
                }
                .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
            .buttonStyle(.plain)
            .frame(width: 56, alignment: .leading)
            .accessibilityLabel("打开最近一张照片")

            Spacer()

            Button {
                camera.shutterPressed()
            } label: {
                ZStack {
                    Circle()
                        .strokeBorder(Color.white.opacity(0.92), lineWidth: 4)
                        .frame(width: 80, height: 80)
                    if camera.captureMode == .video {
                        RoundedRectangle(cornerRadius: camera.isRecording ? 9 : 33, style: .continuous)
                            .fill(Color.labRed)
                            .frame(width: camera.isRecording ? 30 : 64,
                                   height: camera.isRecording ? 30 : 64)
                            .animation(.easeOut(duration: 0.16), value: camera.isRecording)
                    } else {
                        Circle()
                            .fill(camera.isCapturing ? Color.labRed.opacity(0.9) : Color.white)
                            .frame(width: 64, height: 64)
                            .scaleEffect(camera.isCapturing ? 0.84 : 1)
                    }
                }
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled((camera.captureMode != .video && (camera.isCapturing || camera.countdown > 0))
                      || camera.errorMessage != nil)
            .accessibilityLabel(camera.captureMode == .video
                                ? (camera.isRecording ? "停止录像" : "开始录像") : "快门")

            Spacer()

            roundButton(systemName: "arrow.triangle.2.circlepath.camera",
                        label: "翻转镜头") {
                camera.flip()
            }
            .frame(width: 56, alignment: .trailing)
        }
    }

    private var countdownBadge: some View {
        Text("\(camera.countdown)")
            .font(.system(size: 92, weight: .heavy, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.white)
            .frame(width: 158, height: 158)
            .background(Color.black.opacity(0.38), in: Circle())
            .overlay {
                Circle().strokeBorder(Color.white.opacity(0.28), lineWidth: 2)
            }
            .contentTransition(.numericText(countsDown: true))
            .onTapGesture { camera.cancelCountdown() }
            .accessibilityLabel("倒计时 \(camera.countdown) 秒，轻点取消")
    }

    // MARK: - overlays

    private func errorCard(_ message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "video.slash")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(Color.labCream.opacity(0.85))
            Text(message)
                .font(.footnote.weight(.medium))
                .foregroundStyle(Color.labCream.opacity(0.86))
                .multilineTextAlignment(.center)
            Button {
                closeCamera()
            } label: {
                Text("返回照片墙")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 22)
                    .frame(height: 40)
                    .background(Color.labRed.opacity(0.85), in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(22)
        .frame(maxWidth: 300)
        .background(Color.black.opacity(0.62),
                    in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
        }
    }

    private func busyCard(_ text: String) -> some View {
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
            .background(Color.black.opacity(0.62), in: Capsule())
            .overlay {
                Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
            }
        }
        .allowsHitTesting(false)
    }
}

/// A short tap-to-focus marker that pops in at the tapped point.
private struct FocusReticleView: View {
    @State private var scale: CGFloat = 1.28

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color(red: 1.0, green: 0.84, blue: 0.28).opacity(0.95), lineWidth: 1.6)
                .frame(width: 74, height: 74)
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.white.opacity(0.35), lineWidth: 0.8)
                .frame(width: 44, height: 44)
        }
        .scaleEffect(scale)
        .onAppear {
            withAnimation(.easeOut(duration: 0.18)) { scale = 1.0 }
        }
    }
}
