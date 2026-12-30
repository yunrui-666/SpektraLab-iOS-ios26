//  CameraScreen.swift — the in-app film camera, in the wall's design language.
//
//  Core parity with the Android camera: a full-screen live viewfinder, lens
//  stops (0.5× / 1× / 3×), pinch zoom, flash and self-timer, and the film
//  strip along the bottom so the roll is chosen before the shutter — a shot
//  opens straight in the editor with that film already applied.

import AVFoundation
import MetalKit
import SwiftUI
import UIKit

struct CameraScreen: View {
    @EnvironmentObject private var model: ViewModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var camera = CameraController()
    @State private var selectedFilm = ""
    @State private var pinchAnchor: CGFloat?

    var body: some View {
        ZStack {
            Color.labInk.ignoresSafeArea()

            CameraPreviewView(renderer: camera.renderer)
                .ignoresSafeArea()
                .gesture(
                    MagnificationGesture()
                        .onChanged { value in
                            if pinchAnchor == nil { pinchAnchor = camera.zoomDisplay }
                            camera.setZoom(displayFactor: (pinchAnchor ?? 1) * value)
                        }
                        .onEnded { _ in pinchAnchor = nil }
                )

            LinearGradient(colors: [.black.opacity(0.5), .clear, .black.opacity(0.62)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .allowsHitTesting(false)

            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 0)
                if camera.countdown > 0 {
                    countdownBadge
                        .padding(.bottom, 18)
                }
                bottomDeck
            }

            if let message = camera.errorMessage {
                errorCard(message)
            }
            if let busy = model.libraryBusy {
                busyCard(busy)
            }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(true)
        .task {
            if selectedFilm.isEmpty { selectedFilm = model.filmStock }
            camera.setPreviewFilm(model.films.first(where: { $0.id == selectedFilm }))
            camera.start()
        }
        .onChange(of: selectedFilm) { _, film in
            camera.setPreviewFilm(model.films.first(where: { $0.id == film }))
        }
        .onDisappear { camera.stop() }
        .onChange(of: camera.shot) { _, shot in
            guard let shot else { return }
            camera.shot = nil
            let film = selectedFilm
            dismiss()
            Task { @MainActor in
                await model.importCapturedPhoto(data: shot.data, filmStock: film)
            }
        }
    }

    // MARK: - top bar

    private var topBar: some View {
        HStack(spacing: 10) {
            roundButton(systemName: "xmark", label: "关闭相机") { dismiss() }
            Spacer()
            if camera.hasFlash {
                statePill(title: "闪光·\(camera.flash.title)",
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
            statePill(title: "胶片预览",
                      systemName: "camera.filters",
                      active: camera.previewLUTEnabled) {
                camera.togglePreviewLUT()
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
    }

    private func roundButton(systemName: String, label: String,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.labCream)
                .frame(width: 42, height: 42)
                .labGlassInteractive(in: Circle())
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
            }
            .foregroundStyle(active ? Color.labRed : Color.labCream.opacity(0.9))
            .padding(.horizontal, 13)
            .frame(height: 38)
            .labGlassInteractive(in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    // MARK: - bottom deck

    private var bottomDeck: some View {
        VStack(spacing: 12) {
            if camera.lensStops.count > 1 {
                lensPicker
            }
            filmStrip
            shutterRow
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 16)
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
                        .frame(width: 46, height: 32)
                        .background(camera.activeLensID == stop.id ? Color.labCream : Color.clear,
                                    in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("切换到 \(stop.label)")
            }
        }
        .padding(4)
        .labGlass(in: Capsule())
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
                        ForEach(model.films) { stock in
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
        .labGlass(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func scrollFilm(_ proxy: ScrollViewProxy) {
        guard !selectedFilm.isEmpty else { return }
        proxy.scrollTo(selectedFilm, anchor: .center)
    }

    private var currentFilmName: String {
        model.films.first(where: { $0.id == selectedFilm })?.name ?? "选择胶片"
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
                dismiss()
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
                    Circle()
                        .fill(camera.isCapturing ? Color.labRed.opacity(0.9) : Color.white)
                        .frame(width: 64, height: 64)
                        .scaleEffect(camera.isCapturing ? 0.84 : 1)
                }
            }
            .buttonStyle(.plain)
            .disabled(camera.isCapturing || camera.countdown > 0 || camera.errorMessage != nil)
            .accessibilityLabel("快门")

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
                dismiss()
            } label: {
                Text("返回照片墙")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 22)
                    .frame(height: 40)
                    .labGlassTint(Color.labRed.opacity(0.30), in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(22)
        .frame(maxWidth: 300)
        .labGlass(in: RoundedRectangle(cornerRadius: 26, style: .continuous))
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
            .labGlass(in: Capsule())
        }
    }
}

/// The live viewfinder: camera frames drawn through the selected film LUT.
struct CameraPreviewView: UIViewRepresentable {
    let renderer: CameraPreviewRenderer

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: renderer.device)
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.framebufferOnly = true
        view.preferredFramesPerSecond = 30
        view.isPaused = false
        view.enableSetNeedsDisplay = false
        view.delegate = renderer
        view.backgroundColor = .black
        view.isOpaque = true
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {}
}
