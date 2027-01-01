//  FilmCameraScreen.swift — the TRED-style film camera (M1).
//
//  A pure-black rangefinder surface modelled on taohei78-sketch/TRED-FilmCamera:
//  a rounded viewfinder card with bright-line frame, a top pill bar, capsule
//  tools, a film-roll shelf (SpektraLab darkroom stocks + the 22 custom LUTs
//  side by side), a yellow-ringed shutter, the mode selector underneath and a
//  minimal / retro body style toggle. Capture logic stays in
//  FilmCameraController; the look still reaches the darkroom as a recipe.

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
    @State private var retroBody = false
    @State private var pendingCaptures: [PendingCapture] = []
    @State private var captureDrainTask: Task<Void, Never>?

    // M2: unified look library (直出 / 暗房 / LUT)
    @StateObject private var lookStore = LookStore()
    @State private var lookCategory: LookCategory = .recommended
    @State private var lookFavoritesOnly = false
    @State private var showLookSearch = false
    @State private var lookQuery = ""
    @State private var showLookLibrary = false
    /// A Fotufilm silver stock selected on the shelf (its print is developed
    /// by the mapped darkroom stock; this keeps the shelf highlight on it).
    @State private var selectedFotu: String?
    // M4: first-run spotlight guide over the rangefinder.
    @State private var guideStep = 0
    @State private var guideActive = false

    // Viewfinder chrome measurement, so the 3:4 card always fits the screen.
    @State private var topBarHeight: CGFloat = 42
    @State private var bottomDeckHeight: CGFloat = 330

    /// TRED's amber accent.
    private let amber = Color(red: 0.84, green: 0.66, blue: 0.33)

    private struct FocusReticle: Equatable {
        let id: UUID
        let point: CGPoint
    }

    /// A shot waiting to be filed on the wall, so frames are filed in the
    /// background in order while the shutter stays ready.
    private enum PendingCapture {
        case still(FilmShot, film: String)
        case burst([Data], film: String)
    }

    var body: some View {
        GeometryReader { geo in
            // The card is always exactly 3:4 (portrait), matching the 4:3
            // sensor frame iPhone photos are captured at, so the bright-line
            // frame and the final print share one composition.
            let spacing: CGFloat = 8
            let availableW = max(geo.size.width - 20, 140)
            let chrome = topBarHeight + bottomDeckHeight + spacing * 3 + 6
            let availableH = max(geo.size.height - chrome, 150)
            let cardH = min(availableH, availableW * 4.0 / 3.0)
            let cardW = cardH * 3.0 / 4.0
            ZStack {
                Color.black.ignoresSafeArea()
                VStack(spacing: spacing) {
                    topBar
                        .padding(.horizontal, 12)
                        .padding(.top, 2)
                        .background(chromeHeightReader { topBarHeight = $0 })
                    viewfinderCard
                        .frame(width: cardW, height: cardH)
                    Spacer(minLength: 0)
                    bottomDeck
                        .padding(.horizontal, 12)
                        .padding(.bottom, 2)
                        .background(chromeHeightReader { bottomDeckHeight = $0 })
                }
                overlayAlerts
                if guideActive {
                    CameraGuideOverlay(size: geo.size,
                                       cardRect: CGRect(x: (geo.size.width - cardW) / 2,
                                                        y: topBarHeight + 8,
                                                        width: cardW, height: cardH),
                                       shelfRect: CGRect(x: 12,
                                                         y: geo.size.height - bottomDeckHeight,
                                                         width: geo.size.width - 24,
                                                         height: 104),
                                       toolsRect: CGRect(x: 12,
                                                         y: geo.size.height - bottomDeckHeight + 108,
                                                         width: geo.size.width - 24,
                                                         height: 54),
                                       shutterRect: CGRect(x: geo.size.width / 2 - 50,
                                                           y: geo.size.height - 128,
                                                           width: 100, height: 100),
                                       step: $guideStep,
                                       onFinish: { finishGuide() })
                        .transition(.opacity)
                }
            }
        }
        .background(Color.black.ignoresSafeArea())
        .animation(.easeOut(duration: 0.2), value: camera.notice)
        .preferredColorScheme(.dark)
        .statusBarHidden(true)
        .task {
            lookStore.build(films: model.films)
            if selectedFilm.isEmpty { selectedFilm = model.filmStock }
            if camera.selectedStyleID == nil && camera.selectedDrtID == nil {
                if let saved = lookStore.selectedLookID, let item = lookStore.item(saved) {
                    applyLook(item, remember: false)
                } else {
                    applyPreviewFilm(selectedFilm)
                }
            }
            camera.start()
            horizon.start()
            if !UserDefaults.standard.bool(forKey: Self.guideSeenKey) {
                guideActive = true
            }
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
            let film = (shot.styleID == nil && shot.drtID == nil) ? selectedFilm : StockCatalog.noEffectID
            pendingCaptures.append(.still(shot, film: film))
            drainCaptures()
        }
        .onChange(of: camera.burstShots) { _, shots in
            guard let shots, !shots.isEmpty else { return }
            camera.burstShots = nil
            let stock = (camera.selectedStyleID == nil && camera.selectedDrtID == nil)
                ? selectedFilm : StockCatalog.noEffectID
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
                    selectStyle(id)
                } else {
                    selectFilm(selectedFilm)
                }
            }
        }
        .sheet(isPresented: $showLookLibrary) {
            LookLibrarySheet(store: lookStore, selectedID: currentLookID) { item in
                applyLook(item)
            }
        }
    }

    /// Reports its own height so the viewfinder card can take the space that
    /// is left without ever leaving 3:4.
    private func chromeHeightReader(_ assign: @escaping (CGFloat) -> Void) -> some View {
        GeometryReader { proxy in
            Color.clear
                .onAppear { assign(proxy.size.height) }
                .onChange(of: proxy.size.height) { _, value in assign(value) }
        }
    }

    // MARK: - viewfinder card

    private var viewfinderCard: some View {
        GeometryReader { geo in
            ZStack {
                Color.black

                FilmViewfinderView(renderer: camera.renderer)

                if camera.pendingExposureImage != nil {
                    doubleExposurePreview
                }

                // Tap to focus / pinch to zoom, directly on the live frame.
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

                LinearGradient(colors: [.black.opacity(0.28), .clear, .black.opacity(0.45)],
                               startPoint: .top, endPoint: .bottom)
                    .allowsHitTesting(false)

                if camera.brightLineEnabled {
                    brightLineOverlay
                }

                if camera.splitCompare {
                    splitCompareOverlay
                }

                if showExposureSlider {
                    exposureSlider
                        .transition(.opacity)
                }

                horizonLevel

                if let reticle = focusReticle {
                    FocusReticleView()
                        .position(reticle.point)
                        .id(reticle.id)
                        .allowsHitTesting(false)
                }

                // Top-left: current look status. Top-right: roll counter.
                VStack {
                    HStack(alignment: .top) {
                        lookStatusChip
                        Spacer(minLength: 0)
                        Text(String(format: "%02d/36", max(model.library.count % 36, 1)))
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.82))
                            .padding(.horizontal, 8)
                            .frame(height: 24)
                            .background(Color.black.opacity(0.42), in: Capsule())
                    }
                    .padding(10)
                    Spacer(minLength: 0)
                    HStack {
                        Label(camera.isRecording ? camera.recordingTimeLabel : focalLabel,
                              systemImage: camera.isRecording ? "record.circle" : "viewfinder")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(camera.isRecording ? Color.red : .white.opacity(0.86))
                            .padding(.horizontal, 9)
                            .frame(height: 26)
                            .background(Color.black.opacity(0.42), in: Capsule())
                        Spacer(minLength: 0)
                        if camera.focusLocked {
                            Text("AE/AF 锁定")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(amber)
                                .padding(.horizontal, 8)
                                .frame(height: 24)
                                .background(Color.black.opacity(0.42), in: Capsule())
                        }
                    }
                    .padding(10)
                }
                .allowsHitTesting(false)
            }
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .strokeBorder(retroBody ? amber.opacity(0.55) : Color.white.opacity(0.16),
                                  lineWidth: 1)
            }
        }
    }

    private var lookStatusChip: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(amber)
                .frame(width: 6, height: 6)
            Text(currentFilmName)
                .font(.system(size: 11, weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(.white.opacity(0.92))
        }
        .padding(.horizontal, 9)
        .frame(height: 24)
        .background(Color.black.opacity(0.42), in: Capsule())
    }

    private var doubleExposurePreview: some View {
        Group {
            if let image = camera.pendingExposureImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .opacity(0.55)
                    .blendMode(swiftBlendMode)
                    .allowsHitTesting(false)
            }
        }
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

    /// Vertical EV dial revealed after tapping the viewfinder.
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
                        .fill(amber)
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
            .frame(width: 30, height: 120)
            Text(evLabel(camera.exposureBias))
                .font(.system(size: 10, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .frame(height: 18)
                .background(Color.black.opacity(0.45), in: Capsule())
        }
        .padding(.vertical, 9)
        .padding(.horizontal, 8)
        .background(Color.black.opacity(0.40), in: Capsule())
        .overlay {
            Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        .padding(.trailing, 10)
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

    // MARK: - top bar

    private var topBar: some View {
        HStack(spacing: 6) {
            Button {
                closeCamera()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white.opacity(0.92))
                    .frame(width: 38, height: 38)
                    .background(Color.white.opacity(0.10), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭相机")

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
            Button {
                withAnimation(.easeOut(duration: 0.16)) { retroBody.toggle() }
            } label: {
                Text(retroBody ? "复古" : "极简")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(retroBody ? Color.black : .white.opacity(0.9))
                    .padding(.horizontal, 12)
                    .frame(height: 34)
                    .background(retroBody ? amber : Color.white.opacity(0.10), in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(retroBody ? "切换到极简机身" : "切换到复古机身")
        }
        .padding(.vertical, 2)
        .overlay(alignment: .bottom) {
            if retroBody {
                // Retro body top plate line.
                HStack {
                    Text("TRED-STYLE")
                        .font(.system(size: 7, weight: .heavy, design: .monospaced))
                        .kerning(1.5)
                    Spacer()
                    Text("35mm · f/2.8 · ±0 EV")
                        .font(.system(size: 7, weight: .semibold, design: .monospaced))
                }
                .foregroundStyle(amber.opacity(0.75))
                .offset(y: 6)
            }
        }
    }

    private func statePill(title: String, systemName: String, active: Bool,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemName)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize()
            }
            .foregroundStyle(active ? amber : Color.white.opacity(0.88))
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(Color.white.opacity(0.10), in: Capsule())
            .overlay {
                Capsule().strokeBorder(active ? amber.opacity(0.65) : Color.clear, lineWidth: 1)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    // MARK: - overlays inside the card

    private var horizonLevel: some View {
        GeometryReader { geo in
            let width = min(geo.size.width * 0.40, 168)
            let tilt = horizon.tilt
            let visible = abs(tilt) < 14
            ZStack {
                Rectangle()
                    .fill(Color.white.opacity(0.55))
                    .frame(width: 1, height: 9)
                RoundedRectangle(cornerRadius: 1)
                    .fill(horizon.isLevel ? amber : Color.white.opacity(0.42))
                    .frame(width: width, height: horizon.isLevel ? 2 : 1.4)
                    .rotationEffect(.degrees(tilt))
            }
            .opacity(visible ? (horizon.isLevel ? 0.95 : 0.5) : 0)
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
            .animation(.easeOut(duration: 0.12), value: horizon.isLevel)
        }
        .allowsHitTesting(false)
    }

    private var splitCompareOverlay: some View {
        GeometryReader { geo in
            let x = splitFraction * geo.size.width
            ZStack(alignment: .topLeading) {
                Path { path in
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: geo.size.height))
                }
                .stroke(Color.white.opacity(0.92), lineWidth: 1.2)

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
                    .frame(height: 22)
                    .background(Color.black.opacity(0.45), in: Capsule())
                    .position(x: geo.size.width * 0.14, y: 82)
                Text("胶片")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background(Color.black.opacity(0.45), in: Capsule())
                    .position(x: geo.size.width * 0.86, y: 82)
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
    }

    private var brightLineOverlay: some View {
        GeometryReader { geo in
            let zoom = max(camera.zoomDisplay, 0.01)
            let fraction: CGFloat = min(max(0.62 / zoom, 0.28), 0.88)
            let maxWidth = min(geo.size.width * 0.92, geo.size.height * 0.92 * 3 / 4)
            let width = min(geo.size.width * fraction, maxWidth)
            let height = width * 4 / 3
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let rect = CGRect(x: center.x - width / 2, y: center.y - height / 2,
                              width: width, height: height)
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(Color.white.opacity(0.75), lineWidth: 1.2)
                    .frame(width: width, height: height)
                    .position(center)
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
        .allowsHitTesting(false)
    }

    private var focalLabel: String {
        let focal = Int((24 * Double(camera.zoomDisplay)).rounded())
        return "\(focal)mm"
    }

    // MARK: - bottom deck

    private var bottomDeck: some View {
        VStack(spacing: 8) {
            if camera.captureMode == .video {
                videoInfoBar
            } else {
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
                    lookShelf
                }
            }
            shutterRow
            modeBar
        }
    }

    // MARK: - mode bar (video / photo / live, TRED order)

    private var orderedModes: [CameraCaptureMode] { [.video, .photo, .live] }

    private var modeBar: some View {
        HStack(spacing: 26) {
            ForEach(orderedModes) { mode in
                Button {
                    camera.setCaptureMode(mode)
                } label: {
                    VStack(spacing: 3) {
                        Text(mode.title)
                            .font(.system(size: 12, weight: camera.captureMode == mode ? .bold : .medium))
                            .foregroundStyle(camera.captureMode == mode ? amber : Color.white.opacity(0.55))
                        Circle()
                            .fill(camera.captureMode == mode ? amber : Color.clear)
                            .frame(width: 4, height: 4)
                    }
                    .frame(minWidth: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(mode.title)
            }
        }
        .padding(.top, 2)
    }

    private var videoInfoBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(VideoResolution.allCases) { resolution in
                    videoChip(title: resolution.title, active: camera.videoResolution == resolution) {
                        camera.setVideoResolution(resolution)
                    }
                }
                Rectangle()
                    .fill(Color.white.opacity(0.18))
                    .frame(width: 1, height: 16)
                    .padding(.horizontal, 2)
                ForEach(VideoFrameRate.allCases) { rate in
                    videoChip(title: rate.title, active: camera.videoFrameRate == rate) {
                        camera.setVideoFrameRate(rate)
                    }
                }
                Rectangle()
                    .fill(Color.white.opacity(0.18))
                    .frame(width: 1, height: 16)
                    .padding(.horizontal, 2)
                Button {
                    camera.cycleShutterSound()
                } label: {
                    Text("快门·\(camera.shutterSound.title)")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.86))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(Color.white.opacity(0.09), in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 4)
        }
        .frame(height: 38)
        .disabled(camera.isRecording)
    }

    private func videoChip(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(active ? Color.black : Color.white.opacity(0.86))
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(active ? amber : Color.white.opacity(0.09), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    // MARK: - tools row

    private var toolsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                toolPill(title: camera.kelvin == 6500 && camera.tintTone == 0
                              ? "色温" : "\(Int(camera.kelvin))K",
                         active: showWhiteBalance || camera.kelvin != 6500 || camera.tintTone != 0) {
                    withAnimation(.easeOut(duration: 0.18)) { showWhiteBalance.toggle() }
                }
                toolPill(title: camera.tiltShift < 0.01 ? "移轴" : "移轴·\(Int((camera.tiltShift * 100).rounded()))%",
                         active: camera.tiltShift > 0.01) {
                    camera.cycleTiltShift()
                }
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
                toolPill(title: "预览", active: camera.previewLUTEnabled) {
                    camera.togglePreviewLUT()
                }
                toolPill(title: styleLabel, active: camera.selectedStyleID != nil || camera.selectedDrtID != nil) {
                    showingStyleSheet = true
                }
                toolPill(title: "卷库", active: false) {
                    showLookLibrary = true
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
        .frame(height: 32)
    }

    private var styleLabel: String {
        if let id = camera.selectedDrtID, let profile = OpenDrtEngine.profile(id) {
            return profile.shortTag
        }
        guard let id = camera.selectedStyleID,
              let style = StyleLUTLibrary.shared.styles.first(where: { $0.id == id }) else {
            return "风格库"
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
                .foregroundStyle(active ? Color.black : Color.white.opacity(0.86))
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(active ? amber : Color.white.opacity(0.09), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(Color.white.opacity(active ? 0 : 0.10), lineWidth: 1)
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
                .foregroundStyle(amber)
            Text(camera.pendingExposureImage == nil ? "双曝 · 第 1 张" : "双曝 · 第 2 张")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.9))
            Spacer(minLength: 0)
            Button {
                camera.cycleDoubleExposureMode()
            } label: {
                Text(camera.doubleExposureMode.title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(Color.white.opacity(0.10), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("切换混光模式")
            if camera.pendingExposureImage != nil {
                Button {
                    camera.clearPendingExposure()
                } label: {
                    Text("重拍")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(amber)
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .background(Color.white.opacity(0.10), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("重拍第一张")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(Color.white.opacity(0.07), in: Capsule())
    }

    // MARK: - white balance panel

    private var whiteBalancePanel: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Text("色温")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.75))
                    .frame(width: 30, alignment: .leading)
                Slider(value: Binding(get: { camera.kelvin },
                                      set: { camera.setWhiteBalance(kelvin: $0, tint: camera.tintTone) }),
                       in: 2500...8500, step: 50)
                    .tint(amber)
                Text("\(Int(camera.kelvin))K")
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(width: 48, alignment: .trailing)
            }
            HStack(spacing: 8) {
                Text("色调")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.75))
                    .frame(width: 30, alignment: .leading)
                Slider(value: Binding(get: { camera.tintTone },
                                      set: { camera.setWhiteBalance(kelvin: camera.kelvin, tint: $0) }),
                       in: -100...100, step: 1)
                    .tint(amber)
                Text(String(format: "%+.0f", camera.tintTone))
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(width: 48, alignment: .trailing)
            }
            HStack {
                Button {
                    camera.setWhiteBalance(kelvin: 6500, tint: 0)
                } label: {
                    Text("重置 6500K")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.82))
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(Color.white.opacity(0.09), in: Capsule())
                }
                .buttonStyle(.plain)
                Spacer()
                Button {
                    withAnimation(.easeOut(duration: 0.18)) { showWhiteBalance = false }
                } label: {
                    Text("完成")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.black)
                        .padding(.horizontal, 14)
                        .frame(height: 28)
                        .background(amber, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(Color.white.opacity(0.07),
                    in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        }
    }

    // MARK: - unified look shelf (直出 / 暗房 / LUT)

    /// The look the camera is currently showing: style wins over 直出 over film.
    private var currentLookID: String {
        if let styleID = camera.selectedStyleID { return "lut:\(styleID)" }
        if let drtID = camera.selectedDrtID { return "drt:\(drtID)" }
        if let fotu = selectedFotu { return "fotufilm:\(fotu)" }
        return "spk:\(selectedFilm)"
    }

    private var visibleLookItems: [LookItem] {
        lookStore.filtered(category: lookFavoritesOnly ? .all : lookCategory,
                           engine: nil,
                           query: showLookSearch ? lookQuery : "",
                           favoritesOnly: lookFavoritesOnly)
    }

    private var lookShelf: some View {
        VStack(spacing: 6) {
            lookCategoryRow
            filmShelf
        }
    }

    private var lookCategoryRow: some View {
        HStack(spacing: 6) {
            if showLookSearch {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.55))
                    TextField("搜索胶卷 / 直出 / LUT", text: $lookQuery)
                        .font(.system(size: 12))
                        .foregroundStyle(.white)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button {
                        lookQuery = ""
                        showLookSearch = false
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(.white.opacity(0.45))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(Color.white.opacity(0.08), in: Capsule())
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        categoryChip(title: "精选", active: !lookFavoritesOnly && lookCategory == .recommended) {
                            lookFavoritesOnly = false
                            lookCategory = .recommended
                        }
                        categoryChip(title: "收藏", active: lookFavoritesOnly, systemImage: "star.fill") {
                            lookFavoritesOnly.toggle()
                        }
                        ForEach(LookCategory.allCases.filter { $0 != .recommended && $0 != .all }) { item in
                            categoryChip(title: item.rawValue,
                                         active: !lookFavoritesOnly && lookCategory == item) {
                                lookFavoritesOnly = false
                                lookCategory = item
                            }
                        }
                        categoryChip(title: "全部", active: !lookFavoritesOnly && lookCategory == .all) {
                            lookFavoritesOnly = false
                            lookCategory = .all
                        }
                    }
                    .padding(.horizontal, 2)
                }
                Button {
                    showLookSearch = true
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 28, height: 28)
                        .background(Color.white.opacity(0.08), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("搜索风格")
                Button {
                    showLookLibrary = true
                } label: {
                    Image(systemName: "square.grid.2x2")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 28, height: 28)
                        .background(Color.white.opacity(0.08), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("打开全部卷库")
            }
        }
        .frame(height: 28)
    }

    private func categoryChip(title: String, active: Bool,
                              systemImage: String? = nil,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 8, weight: .bold))
                }
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize()
            }
            .foregroundStyle(active ? Color.black : Color.white.opacity(0.82))
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(active ? amber : Color.white.opacity(0.08), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private var filmShelf: some View {
        ScrollViewReader { proxy in
            Group {
                if visibleLookItems.isEmpty {
                    Text(lookFavoritesOnly ? "还没有收藏，点开卷库用星标收藏喜欢的风格"
                                           : "没有匹配的风格")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.55))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .bottom, spacing: 8) {
                            ForEach(visibleLookItems) { item in
                                lookCard(item)
                                    .id(item.id)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                    }
                }
            }
            .frame(height: 78)
            .background(Color.white.opacity(0.05),
                        in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
            }
            .onAppear { scrollSelected(proxy) }
            .onChange(of: currentLookID) { _, _ in
                withAnimation(.easeOut(duration: 0.18)) { scrollSelected(proxy) }
            }
        }
    }

    private func scrollSelected(_ proxy: ScrollViewProxy) {
        if visibleLookItems.contains(where: { $0.id == currentLookID }) {
            proxy.scrollTo(currentLookID, anchor: .center)
        }
    }

    private func lookCard(_ item: LookItem) -> some View {
        let selected = currentLookID == item.id
        let tint = Color(lookHex: item.accentHex) ?? amber
        return Button {
            applyLook(item)
        } label: {
            VStack(spacing: 3) {
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(item.stock != nil
                              ? Color.white.opacity(selected ? 0.12 : 0.05)
                              : tint.opacity(selected ? 0.42 : 0.20))
                    if let stock = item.stock {
                        StockArtwork(stock: stock)
                            .frame(width: 25, height: 33)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        Text(item.shortTag)
                            .font(.system(size: 10, weight: .heavy))
                            .foregroundStyle(.white.opacity(0.92))
                            .lineLimit(1)
                            .minimumScaleFactor(0.55)
                            .padding(.horizontal, 3)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    Text(item.engine.badge)
                        .font(.system(size: 7, weight: .bold))
                        .foregroundStyle(selected ? Color.black : .white.opacity(0.72))
                        .padding(.horizontal, 4)
                        .frame(height: 13)
                        .background(selected ? amber : Color.black.opacity(0.5), in: Capsule())
                        .padding(4)
                }
                .frame(width: 62, height: 48)
                .overlay {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(selected ? amber : Color.white.opacity(0.14),
                                      lineWidth: selected ? 1.6 : 1)
                }
                Text(lookCardTitle(item))
                    .font(.system(size: 9, weight: selected ? .bold : .medium))
                    .foregroundStyle(selected ? Color.white : Color.white.opacity(0.55))
                    .lineLimit(1)
                    .frame(width: 66)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.name)
    }

    private func lookCardTitle(_ item: LookItem) -> String {
        if let stock = item.stock { return shortName(stock) }
        return item.name
    }

    private var currentFilmName: String {
        if let item = lookStore.item(currentLookID) {
            if (item.engine == .film || item.engine == .fotufilm) && previewCalibrating {
                return "\(item.name) · 校准中…"
            }
            return item.name
        }
        if let styleID = camera.selectedStyleID,
           let style = StyleLUTLibrary.shared.styles.first(where: { $0.id == styleID }) {
            return style.name
        }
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

    // MARK: - lens picker

    private var lensPicker: some View {
        HStack(spacing: 2) {
            ForEach(camera.lensStops) { stop in
                Button {
                    camera.selectLens(stop.id)
                } label: {
                    Text(stop.label)
                        .font(.system(size: 11, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(camera.activeLensID == stop.id ? Color.black : Color.white.opacity(0.82))
                        .frame(width: 44, height: 26)
                        .background(camera.activeLensID == stop.id ? amber : Color.clear, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("切换到 \(stop.label)")
            }
        }
        .padding(3)
        .background(Color.white.opacity(0.08), in: Capsule())
    }

    // MARK: - shutter row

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
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.75))
                    }
                }
                .frame(width: 46, height: 46)
                .background(Color.white.opacity(0.07))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.22), lineWidth: 1)
                }
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .frame(width: 62, alignment: .leading)
            .accessibilityLabel("打开最近一张照片")

            Spacer()

            Button {
                camera.shutterPressed()
            } label: {
                ZStack {
                    Circle()
                        .strokeBorder(amber.opacity(0.95), lineWidth: 1.6)
                        .frame(width: 82, height: 82)
                    Circle()
                        .strokeBorder(Color.white.opacity(0.95), lineWidth: 3)
                        .frame(width: 72, height: 72)
                    if camera.captureMode == .video {
                        RoundedRectangle(cornerRadius: camera.isRecording ? 8 : 30, style: .continuous)
                            .fill(Color.red)
                            .frame(width: camera.isRecording ? 28 : 58,
                                   height: camera.isRecording ? 28 : 58)
                            .animation(.easeOut(duration: 0.16), value: camera.isRecording)
                    } else {
                        Circle()
                            .fill(camera.isCapturing ? Color.white.opacity(0.75) : Color.white)
                            .frame(width: 58, height: 58)
                            .scaleEffect(camera.isCapturing ? 0.86 : 1)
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

            Button {
                camera.flip()
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath.camera")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(width: 46, height: 46)
                    .background(Color.white.opacity(0.08), in: Circle())
                    .overlay {
                        Circle().strokeBorder(Color.white.opacity(0.20), lineWidth: 1)
                    }
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .frame(width: 62, alignment: .trailing)
            .accessibilityLabel("翻转镜头")
        }
        .padding(.top, 2)
    }

    // MARK: - alerts / toast overlays

    private var overlayAlerts: some View {
        ZStack {
            if camera.countdown > 0 {
                countdownBadge
            }
            if camera.isRecording {
                recordingBadge
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, 74)
            }
            if let message = camera.errorMessage {
                errorCard(message)
            }
            if let busy = model.libraryBusy {
                busyCard(busy)
            }
            noticeToast
        }
    }

    private var noticeToast: some View {
        Group {
            if let notice = camera.notice {
                Text(notice)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.95))
                    .padding(.horizontal, 16)
                    .frame(height: 34)
                    .background(Color.black.opacity(0.72), in: Capsule())
                    .overlay {
                        Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
                    }
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, 68)
                    .allowsHitTesting(false)
            }
        }
    }

    private var recordingBadge: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(Color.red)
                .frame(width: 9, height: 9)
            Text(camera.recordingTimeLabel)
                .font(.system(size: 17, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 16)
        .frame(height: 38)
        .background(Color.black.opacity(0.6), in: Capsule())
        .overlay {
            Capsule().strokeBorder(Color.white.opacity(0.2), lineWidth: 1)
        }
        .accessibilityLabel("正在录制 \(camera.recordingTimeLabel)")
    }

    private var countdownBadge: some View {
        Text("\(camera.countdown)")
            .font(.system(size: 92, weight: .heavy, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.white)
            .frame(width: 158, height: 158)
            .background(Color.black.opacity(0.40), in: Circle())
            .overlay {
                Circle().strokeBorder(amber.opacity(0.7), lineWidth: 2)
            }
            .contentTransition(.numericText(countsDown: true))
            .onTapGesture { camera.cancelCountdown() }
            .accessibilityLabel("倒计时 \(camera.countdown) 秒，轻点取消")
    }

    private func errorCard(_ message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "video.slash")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.white.opacity(0.85))
            Text(message)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.white.opacity(0.86))
                .multilineTextAlignment(.center)
            Button {
                closeCamera()
            } label: {
                Text("返回照片墙")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 22)
                    .frame(height: 40)
                    .background(amber, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(22)
        .frame(maxWidth: 300)
        .background(Color.black.opacity(0.72),
                    in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
        }
    }

    private func busyCard(_ text: String) -> some View {
        ZStack {
            Color.black.opacity(0.25).ignoresSafeArea()
            HStack(spacing: 12) {
                ProgressView()
                    .controlSize(.regular)
                    .tint(.white)
                Text(text)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 22)
            .frame(minHeight: 56)
            .background(Color.black.opacity(0.72), in: Capsule())
            .overlay {
                Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
            }
        }
        .allowsHitTesting(false)
    }

    // MARK: - actions

    private func closeCamera() {
        if let onClose {
            onClose()
        } else {
            dismiss()
        }
    }

    /// Apply a unified look (直出 / 暗房 / LUT) from the shelf or the library.
    private func applyLook(_ item: LookItem, remember: Bool = true) {
        if remember {
            lookStore.noteUsed(item.id)
        }
        switch item.engine {
        case .drt: selectDrt(item.nativeID)
        case .film: selectFilm(item.nativeID)
        case .style: selectStyle(item.nativeID)
        case .fotufilm: selectFotufilm(item.nativeID)
        }
    }

    /// Choose a darkroom film stock; clears any custom LUT style / 直出 look.
    private func selectFilm(_ id: String) {
        selectedFotu = nil
        selectedFilm = id
        lookStore.selectedLookID = "spk:\(id)"
        applyPreviewFilm(id)
    }

    /// Choose one of the 47 Fotufilm silver stocks: the print (and the preview
    /// cube) comes from the darkroom stock mapped to it, while the shelf keeps
    /// the Fotufilm entry lit.
    private func selectFotufilm(_ id: String) {
        guard let fotu = FotufilmCatalog.stock(id) else { return }
        selectedFotu = id
        selectedFilm = fotu.spkStock
        lookStore.selectedLookID = "fotufilm:\(id)"
        applyPreviewFilm(fotu.spkStock)
    }

    /// Choose one of the 33 OpenDRT direct looks.
    private func selectDrt(_ id: String) {
        selectedFotu = nil
        bakeTask?.cancel()
        bakeTask = nil
        previewCalibrating = false
        lookStore.selectedLookID = "drt:\(id)"
        camera.setOpenDrtLook(id)
    }

    /// Choose one of the 22 custom LUT looks: original + style recipe.
    private func selectStyle(_ id: String) {
        selectedFotu = nil
        bakeTask?.cancel()
        bakeTask = nil
        previewCalibrating = false
        lookStore.selectedLookID = "lut:\(id)"
        camera.setStyleLUT(id)
    }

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
                    if let drtID = shot.drtID {
                        let source = shot.data
                        let kelvin = shot.grade?.kelvin
                        let tint = shot.grade?.tint
                        let tilt = shot.grade?.tiltShift ?? 0
                        let processed = await Task.detached(priority: .userInitiated) {
                            OpenDrtEngine.process(data: source, profileID: drtID,
                                                  kelvin: kelvin, tint: tint,
                                                  tiltShift: tilt) ?? source
                        }.value
                        await model.importCapturedPhoto(data: processed,
                                                        filmStock: StockCatalog.noEffectID,
                                                        styleID: nil,
                                                        typeHint: shot.typeHint,
                                                        grade: nil,
                                                        openEditor: false)
                    } else {
                        await model.importCapturedPhoto(data: shot.data,
                                                        filmStock: film,
                                                        styleID: shot.styleID,
                                                        typeHint: shot.typeHint,
                                                        grade: shot.grade,
                                                        openEditor: false)
                    }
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

    private static let guideSeenKey = "camera.guide.v1.seen"

    private func finishGuide() {
        UserDefaults.standard.set(true, forKey: Self.guideSeenKey)
        withAnimation(.easeOut(duration: 0.2)) { guideActive = false }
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
}

/// A short tap-to-focus marker that pops in at the tapped point.
private struct FocusReticleView: View {
    @State private var scale: CGFloat = 1.28

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color(red: 1.0, green: 0.84, blue: 0.34).opacity(0.95), lineWidth: 1.6)
                .frame(width: 72, height: 72)
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.white.opacity(0.35), lineWidth: 0.8)
                .frame(width: 42, height: 42)
        }
        .scaleEffect(scale)
        .onAppear {
            withAnimation(.easeOut(duration: 0.18)) { scale = 1.0 }
        }
    }
}

/// Hex string ("E5A24D" / "#E5A24D") → Color.
private extension Color {
    init?(tredHex: String) {
        var hex = tredHex.trimmingCharacters(in: .whitespacesAndNewlines)
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.count == 6, let value = UInt32(hex, radix: 16) else { return nil }
        self.init(red: Double((value >> 16) & 0xFF) / 255.0,
                  green: Double((value >> 8) & 0xFF) / 255.0,
                  blue: Double(value & 0xFF) / 255.0)
    }
}
