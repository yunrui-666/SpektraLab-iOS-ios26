//  OpenDrtEngine.swift — TRED-FilmCamera's "OpenDRT" direct-digital looks.
//
//  Ported from TRED-FilmCamera's `OpenDrtCameraEngine.kt` (GPL-3.0-or-later):
//  OpenDRT / AgX chromaticity inset + filmic highlight roll-off, darktable
//  Color Balance RGB three-zone grading, a six-hue HSL sculptor (skin / red /
//  foliage / sky), black Pro-Mist optical bloom and Filmulator micro-contrast.
//
//  The 33 profiles (原图直出 + 32 looks) grade pixels on the CPU. For the
//  live viewfinder each profile is baked into a 32³ 3D LUT on the same
//  linear-light grid the film cubes use, so the preview runs at 60 fps; a
//  single still is developed at full resolution with the complete pipeline
//  (grade + clarity + bloom + vignette + grain) before it is filed.

import CoreGraphics
import CoreImage
import Dispatch
import Foundation
import ImageIO
import UIKit

/// One OpenDRT direct-digital look, field-for-field from TRED's
/// `CameraLookProfile`.
struct OpenDrtProfile: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    var brand: String = ""
    var subtitle: String = ""
    var category: LookCategory = .clearAiry
    var accentHex: String = "#E5E7EB"
    var isMono: Bool = false

    // 1) OpenDRT linear tone shaping
    var exposureBoostEv: Float = 0.14
    var contrast: Float = 1.06
    var shadowLift: Float = 0.03
    var highlightRoll: Float = 0.86
    var blackPoint: Float = 0.0

    // 2) Chromaticity, vibrance & skin clarity
    var saturation: Float = 1.06
    var vibrance: Float = 0.16
    var skinGlowLift: Float = 0.08
    var skinWarmShift: Float = 0.0

    // 3) Targeted sky / foliage / red sculpting
    var skyHueShift: Float = 0.0
    var skySatBoost: Float = 0.12
    var skyLumBoost: Float = 0.04
    var greenHueShift: Float = 0.0
    var greenSatBoost: Float = 0.0
    var redWarmShift: Float = 0.0

    // 4) Color Balance RGB three-zone grading
    var shR: Float = 0, shG: Float = 0, shB: Float = 0
    var midR: Float = 0, midG: Float = 0, midB: Float = 0
    var hiR: Float = 0, hiG: Float = 0, hiB: Float = 0

    // 5) Optical lens character
    var clarity: Float = 0.14
    var bloomAmount: Float = 0.12
    var bloomR: Float = 1.0
    var bloomG: Float = 0.98
    var bloomB: Float = 0.96
    var vignette: Float = 0.08
    var defaultGrainScale: Float = 0.45

    var isOriginalDirect: Bool { id == OpenDrtEngine.originalDirectID }

    /// Short label drawn on the roll card (2–4 characters).
    var shortTag: String {
        if isOriginalDirect { return "原图" }
        let trimmed = brand.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty { return String(trimmed.prefix(4)) }
        return String(name.prefix(4))
    }
}

enum OpenDrtEngine {
    static let originalDirectID = "original_direct"
    static let dimension = 32

    // MARK: - profile catalogue

    static let profiles: [OpenDrtProfile] = [
        OpenDrtProfile(id: "original_direct", name: "原图直出 · 无滤镜", brand: "原图", subtitle: "关闭全部胶卷与滤镜，保留手机相机纯净真实画面", accentHex: "#E5E7EB", exposureBoostEv: 0.0, contrast: 1.0, shadowLift: 0.0, highlightRoll: 1.0, saturation: 1.0, vibrance: 0.0, skinGlowLift: 0.0, skySatBoost: 0.0, skyLumBoost: 0.0, clarity: 0.0, bloomAmount: 0.0, vignette: 0.0, defaultGrainScale: 0.0),
        OpenDrtProfile(id: "gloam_airy_sea", name: "海盐清透", brand: "清透", subtitle: "淡蓝清爽色调，通透自然", accentHex: "#56CCF2", exposureBoostEv: 0.28, contrast: 1.03, shadowLift: 0.055, highlightRoll: 0.92, saturation: 1.05, vibrance: 0.22, skinGlowLift: 0.15, skinWarmShift: -0.04, skyHueShift: -0.14, skySatBoost: 0.22, skyLumBoost: 0.08, greenHueShift: 0.16, greenSatBoost: 0.06, shR: -0.025, shG: 0.01, shB: 0.042, midR: -0.008, midG: 0.008, midB: 0.022, hiR: 0.005, hiG: 0.012, hiB: 0.025, clarity: 0.16, bloomAmount: 0.24, bloomR: 0.95, bloomB: 1.05, vignette: 0.04, defaultGrainScale: 0.28),
        OpenDrtProfile(id: "gloam_ivory_milk", name: "奶油冷白", brand: "清透", subtitle: "柔和透亮肤色，干净轻盈", accentHex: "#F3ECE1", exposureBoostEv: 0.34, contrast: 0.98, shadowLift: 0.07, highlightRoll: 0.94, saturation: 0.96, vibrance: 0.14, skinGlowLift: 0.2, skinWarmShift: -0.05, skyHueShift: -0.1, skySatBoost: 0.1, skyLumBoost: 0.1, greenHueShift: 0.12, greenSatBoost: -0.08, shR: 0.004, shG: 0.008, shB: 0.024, midR: 0.008, midG: 0.008, midB: 0.012, hiR: 0.016, hiG: 0.015, hiB: 0.02, clarity: 0.1, bloomAmount: 0.3, bloomR: 1.02, bloomG: 1.0, bloomB: 1.03, vignette: 0.02, defaultGrainScale: 0.2),
        OpenDrtProfile(id: "gloam_dewy_morning", name: "晨光水感", brand: "清透", subtitle: "明快透亮，蓝天与绿植鲜活", accentHex: "#6EE7B7", exposureBoostEv: 0.24, contrast: 1.07, shadowLift: 0.04, highlightRoll: 0.9, saturation: 1.1, vibrance: 0.26, skinGlowLift: 0.13, skinWarmShift: 0.01, skyHueShift: -0.1, skySatBoost: 0.24, skyLumBoost: 0.06, greenHueShift: 0.18, greenSatBoost: 0.18, shR: -0.018, shG: 0.014, shB: 0.026, midR: 0.004, midG: 0.01, midB: 0.006, hiR: 0.018, hiG: 0.014, hiB: 0.006, clarity: 0.22, bloomAmount: 0.18, bloomR: 1.02, bloomG: 1.01, bloomB: 0.97, vignette: 0.04, defaultGrainScale: 0.25),
        OpenDrtProfile(id: "gloam_peach_mist", name: "柔雾蜜桃", brand: "柔光", subtitle: "温和黑柔雾感，粉润人像光泽", accentHex: "#FF9A9E", exposureBoostEv: 0.26, contrast: 1.01, shadowLift: 0.06, highlightRoll: 0.92, saturation: 1.04, vibrance: 0.18, skinGlowLift: 0.18, skinWarmShift: 0.06, skyHueShift: -0.08, skySatBoost: 0.1, skyLumBoost: 0.07, greenHueShift: 0.06, greenSatBoost: -0.05, redWarmShift: -0.08, shR: 0.018, shG: 0.002, shB: 0.022, midR: 0.024, midG: 0.006, midB: 0.01, hiR: 0.032, hiG: 0.014, hiB: 0.018, clarity: 0.08, bloomAmount: 0.36, bloomR: 1.08, bloomG: 0.95, bloomB: 0.98, vignette: 0.05, defaultGrainScale: 0.25),
        OpenDrtProfile(id: "gloam_tokyo_clear", name: "东京日和", brand: "清透", subtitle: "轻淡青蓝色调，安静日系街景", accentHex: "#7DD3FC", exposureBoostEv: 0.3, contrast: 1.0, shadowLift: 0.065, highlightRoll: 0.93, saturation: 0.98, vibrance: 0.2, skinGlowLift: 0.14, skinWarmShift: -0.02, skyHueShift: -0.16, skySatBoost: 0.18, skyLumBoost: 0.09, greenHueShift: 0.22, greenSatBoost: 0.04, shR: -0.022, shG: 0.012, shB: 0.038, midR: -0.004, midG: 0.008, midB: 0.018, hiR: 0.01, hiG: 0.014, hiB: 0.02, bloomAmount: 0.22, bloomR: 0.97, bloomG: 1.0, bloomB: 1.04, vignette: 0.03, defaultGrainScale: 0.3),
        OpenDrtProfile(id: "gloam_glass_cyan", name: "极光透蓝", brand: "清冷", subtitle: "清冷通透质感，适合海景与建筑", accentHex: "#38BDF8", exposureBoostEv: 0.2, contrast: 1.1, shadowLift: 0.035, highlightRoll: 0.89, saturation: 1.08, vibrance: 0.28, skinGlowLift: 0.11, skinWarmShift: -0.05, skyHueShift: -0.12, skySatBoost: 0.28, skyLumBoost: 0.05, greenHueShift: 0.25, greenSatBoost: 0.1, shR: -0.035, shG: 0.012, shB: 0.048, midR: -0.012, midG: 0.006, midB: 0.022, hiR: 0.002, hiG: 0.012, hiB: 0.028, clarity: 0.26, bloomAmount: 0.16, bloomR: 0.92, bloomG: 0.99, bloomB: 1.08, vignette: 0.06, defaultGrainScale: 0.22),
        OpenDrtProfile(id: "dazz_classic_u", name: "经典暖调 U", brand: "日常", subtitle: "通透微暖色彩，日常随拍百搭", category: .retroCam, accentHex: "#F59E0B", exposureBoostEv: 0.22, contrast: 1.09, shadowLift: 0.038, highlightRoll: 0.88, saturation: 1.12, vibrance: 0.24, skinGlowLift: 0.14, skinWarmShift: 0.04, skyHueShift: -0.11, skySatBoost: 0.2, greenHueShift: 0.14, greenSatBoost: 0.12, redWarmShift: 0.05, shR: -0.015, shG: 0.008, shB: 0.024, midR: 0.018, midG: 0.008, midB: -0.008, hiR: 0.026, hiG: 0.016, hiB: -0.006, clarity: 0.2, bloomAmount: 0.2, bloomR: 1.04, bloomG: 0.99, bloomB: 0.93, vignette: 0.09, defaultGrainScale: 0.42),
        OpenDrtProfile(id: "dazz_cpm35", name: "街拍 35mm", brand: "街拍", subtitle: "色彩明快干净，高光柔和顺滑", category: .retroCam, accentHex: "#FB923C", exposureBoostEv: 0.2, contrast: 1.11, shadowLift: 0.032, highlightRoll: 0.87, saturation: 1.1, vibrance: 0.22, skinGlowLift: 0.12, skinWarmShift: 0.05, skyHueShift: -0.06, skySatBoost: 0.18, skyLumBoost: 0.03, greenHueShift: 0.1, greenSatBoost: 0.08, redWarmShift: 0.06, shR: -0.008, shG: 0.01, shB: 0.014, midR: 0.02, midG: 0.01, midB: -0.01, hiR: 0.024, hiG: 0.018, hiB: 0.002, clarity: 0.22, bloomAmount: 0.15, bloomR: 1.03, bloomG: 1.0, bloomB: 0.95, vignette: 0.1, defaultGrainScale: 0.48),
        OpenDrtProfile(id: "ccd_sony_2006", name: "冷调 CCD 2006", brand: "CCD", subtitle: "千禧复古卡片色，冷青闪光质感", category: .retroCam, accentHex: "#60A5FA", exposureBoostEv: 0.24, contrast: 1.14, shadowLift: 0.026, highlightRoll: 0.93, saturation: 1.14, vibrance: 0.24, skinGlowLift: 0.16, skinWarmShift: -0.06, skyHueShift: -0.14, skySatBoost: 0.26, skyLumBoost: 0.06, greenHueShift: 0.16, greenSatBoost: 0.14, redWarmShift: -0.06, shR: -0.026, shG: 0.006, shB: 0.044, midR: -0.01, midG: 0.006, midB: 0.02, hiR: -0.004, hiG: 0.012, hiB: 0.032, clarity: 0.26, bloomAmount: 0.22, bloomR: 0.94, bloomG: 0.99, bloomB: 1.08, vignette: 0.11, defaultGrainScale: 0.35),
        OpenDrtProfile(id: "ccd_canon_ixus", name: "暖粉 CCD IXUS", brand: "CCD", subtitle: "暖甜粉润人像，复古卡片机色彩", category: .retroCam, accentHex: "#F472B6", exposureBoostEv: 0.25, contrast: 1.08, shadowLift: 0.036, highlightRoll: 0.91, saturation: 1.1, vibrance: 0.2, skinGlowLift: 0.17, skinWarmShift: 0.04, skyHueShift: -0.05, skySatBoost: 0.16, skyLumBoost: 0.05, greenHueShift: 0.08, greenSatBoost: 0.08, redWarmShift: -0.09, shR: 0.01, shG: -0.004, shB: 0.018, midR: 0.022, midG: 0.004, midB: 0.012, hiR: 0.028, hiG: 0.012, hiB: 0.014, clarity: 0.18, bloomAmount: 0.24, bloomR: 1.06, bloomG: 0.96, bloomB: 0.99, defaultGrainScale: 0.32),
        OpenDrtProfile(id: "ricoh_grd_positive", name: "理光正片 GRD", brand: "理光", subtitle: "黑位沉稳，红蓝鲜明浓郁", category: .retroCam, accentHex: "#E11D48", exposureBoostEv: 0.12, contrast: 1.22, shadowLift: 0.008, highlightRoll: 0.84, blackPoint: 0.02, saturation: 1.18, vibrance: 0.26, skinGlowLift: 0.06, skyHueShift: 0.04, skySatBoost: 0.26, skyLumBoost: -0.02, greenHueShift: 0.18, greenSatBoost: 0.16, redWarmShift: -0.04, shR: -0.018, shG: 0.004, shB: 0.022, midR: 0.012, midG: 0.004, midB: -0.004, hiR: 0.018, hiG: 0.012, clarity: 0.3, bloomAmount: 0.08, vignette: 0.16),
        OpenDrtProfile(id: "ricoh_gr_negative", name: "理光负片 GR", brand: "理光", subtitle: "柔和低反差，自然清淡的街拍风格", category: .retroCam, accentHex: "#94A3B8", exposureBoostEv: 0.22, contrast: 1.0, shadowLift: 0.052, highlightRoll: 0.9, saturation: 0.95, skinGlowLift: 0.11, skinWarmShift: 0.01, skyHueShift: -0.1, skySatBoost: 0.1, skyLumBoost: 0.05, greenHueShift: 0.14, greenSatBoost: -0.06, shR: -0.012, shG: 0.006, shB: 0.022, midR: 0.006, midG: 0.006, midB: 0.004, hiR: 0.014, hiG: 0.012, hiB: 0.008, clarity: 0.16, bloomAmount: 0.14, defaultGrainScale: 0.4),
        OpenDrtProfile(id: "dazz_fqs_green", name: "夏日青绿 FQS", brand: "清新", subtitle: "清爽青绿与明亮肤色，适合户外与校园", category: .retroCam, accentHex: "#34D399", exposureBoostEv: 0.24, contrast: 1.07, shadowLift: 0.044, highlightRoll: 0.9, saturation: 1.08, vibrance: 0.22, skinGlowLift: 0.14, skinWarmShift: -0.02, skyHueShift: -0.12, skySatBoost: 0.2, skyLumBoost: 0.06, greenHueShift: 0.22, greenSatBoost: 0.18, shR: -0.024, shG: 0.02, shB: 0.024, midR: -0.004, midG: 0.012, midB: 0.006, hiR: 0.012, hiG: 0.014, hiB: 0.006, clarity: 0.18, bloomAmount: 0.18, vignette: 0.06, defaultGrainScale: 0.4),
        OpenDrtProfile(id: "dazz_d_classic", name: "明快暖阳 D", brand: "日常", subtitle: "明朗暖金光线，色彩扎实通透", category: .retroCam, accentHex: "#FBBF24", exposureBoostEv: 0.22, contrast: 1.12, highlightRoll: 0.88, saturation: 1.14, vibrance: 0.24, skinGlowLift: 0.12, skinWarmShift: 0.07, skyHueShift: -0.08, skySatBoost: 0.22, greenHueShift: 0.06, greenSatBoost: 0.1, redWarmShift: 0.08, shR: 0.002, shG: 0.008, shB: 0.012, midR: 0.024, midG: 0.012, midB: -0.014, hiR: 0.034, hiG: 0.022, hiB: -0.012, clarity: 0.22, bloomAmount: 0.18, bloomR: 1.06, bloomG: 0.99, bloomB: 0.9, defaultGrainScale: 0.42),
        OpenDrtProfile(id: "dazz_inst_clear", name: "清透拍立得", brand: "拍立得", subtitle: "轻快高调奶油白，暗部略带淡青", category: .retroCam, accentHex: "#F9A8D4", exposureBoostEv: 0.3, contrast: 1.04, shadowLift: 0.065, highlightRoll: 0.93, saturation: 1.03, skinGlowLift: 0.17, skinWarmShift: 0.01, skyHueShift: -0.14, skySatBoost: 0.14, skyLumBoost: 0.08, greenHueShift: 0.2, greenSatBoost: 0.02, shR: -0.018, shG: 0.018, shB: 0.026, midR: 0.008, midG: 0.01, midB: 0.008, hiR: 0.02, hiG: 0.016, hiB: 0.012, clarity: 0.12, bloomAmount: 0.26, vignette: 0.07, defaultGrainScale: 0.35),
        OpenDrtProfile(id: "leica_chrome", name: "徕卡德味 Chrome", brand: "徕卡", subtitle: "微反差立体感，红蓝厚重润泽", category: .retroCam, accentHex: "#DC2626", contrast: 1.18, shadowLift: 0.016, blackPoint: 0.014, saturation: 1.12, vibrance: 0.22, skinGlowLift: 0.09, skyHueShift: 0.05, skySatBoost: 0.22, skyLumBoost: 0.01, greenHueShift: 0.14, greenSatBoost: 0.06, redWarmShift: -0.05, shR: -0.012, shG: 0.002, shB: 0.016, midR: 0.01, midG: 0.004, midB: -0.004, hiR: 0.014, hiG: 0.01, hiB: 0.002, clarity: 0.3, bloomAmount: 0.1, vignette: 0.14, defaultGrainScale: 0.3),
        OpenDrtProfile(id: "leica_eternal", name: "徕卡纪实 Eternal", brand: "徕卡", subtitle: "干净耐看，色彩克制真实", category: .retroCam, accentHex: "#EF4444", exposureBoostEv: 0.18, contrast: 1.1, shadowLift: 0.032, highlightRoll: 0.89, vibrance: 0.18, skinGlowLift: 0.1, skyHueShift: -0.02, skySatBoost: 0.16, skyLumBoost: 0.03, greenHueShift: 0.1, greenSatBoost: 0.06, shR: -0.008, shG: 0.004, shB: 0.012, midR: 0.008, midG: 0.006, hiR: 0.012, hiG: 0.01, hiB: 0.004, clarity: 0.24, bloomAmount: 0.1, vignette: 0.1, defaultGrainScale: 0.22),
        OpenDrtProfile(id: "hasselblad_hncs", name: "哈苏自然色", brand: "哈苏", subtitle: "自然柔和肤色，中画幅细腻层次", category: .retroCam, accentHex: "#F97316", exposureBoostEv: 0.2, contrast: 1.08, shadowLift: 0.036, highlightRoll: 0.9, saturation: 1.07, vibrance: 0.22, skinGlowLift: 0.14, skinWarmShift: 0.02, skyHueShift: -0.04, skySatBoost: 0.18, greenHueShift: 0.12, greenSatBoost: 0.1, shR: -0.006, shG: 0.004, shB: 0.014, midR: 0.006, midG: 0.005, hiR: 0.012, hiG: 0.01, hiB: 0.004, clarity: 0.25, bloomAmount: 0.09, vignette: 0.07, defaultGrainScale: 0.18),
        OpenDrtProfile(id: "fuji_classic_neg", name: "富士经典负片 NC", brand: "富士", subtitle: "微青阴影配红铜高光，街拍氛围", category: .fujiSim, accentHex: "#10B981", exposureBoostEv: 0.2, contrast: 1.15, shadowLift: 0.028, highlightRoll: 0.87, saturation: 1.05, vibrance: 0.2, skinGlowLift: 0.12, skinWarmShift: 0.03, skyHueShift: -0.15, skySatBoost: 0.16, greenHueShift: 0.24, greenSatBoost: -0.04, redWarmShift: 0.1, shR: -0.026, shG: 0.014, shB: 0.03, midR: 0.014, midG: 0.008, midB: -0.006, hiR: 0.024, hiG: 0.014, hiB: 0.006, clarity: 0.22, bloomAmount: 0.16, vignette: 0.09, defaultGrainScale: 0.4),
        OpenDrtProfile(id: "fuji_classic_chrome", name: "富士经典正片 CC", brand: "富士", subtitle: "克制低饱和，干净清冷的纪实感", category: .fujiSim, accentHex: "#38BDF8", exposureBoostEv: 0.22, contrast: 1.12, shadowLift: 0.034, highlightRoll: 0.89, saturation: 0.9, vibrance: 0.18, skinGlowLift: 0.12, skinWarmShift: -0.02, skyHueShift: -0.18, skySatBoost: 0.14, skyLumBoost: 0.06, greenHueShift: 0.2, greenSatBoost: -0.14, redWarmShift: -0.04, shR: -0.018, shG: 0.008, shB: 0.028, midR: 0.002, midG: 0.004, midB: 0.006, hiR: 0.012, hiG: 0.01, hiB: 0.008, clarity: 0.24, defaultGrainScale: 0.35),
        OpenDrtProfile(id: "fuji_reala_ace", name: "富士真实王牌 Reala", brand: "富士", subtitle: "清澈真实，明暗过渡干净利落", category: .fujiSim, accentHex: "#22C55E", exposureBoostEv: 0.22, contrast: 1.09, shadowLift: 0.036, highlightRoll: 0.91, saturation: 1.08, vibrance: 0.24, skinGlowLift: 0.14, skinWarmShift: 0.01, skyHueShift: -0.08, skySatBoost: 0.22, skyLumBoost: 0.05, greenHueShift: 0.16, greenSatBoost: 0.12, shR: -0.01, shG: 0.008, shB: 0.018, midR: 0.006, midG: 0.006, midB: 0.002, hiR: 0.014, hiG: 0.012, hiB: 0.008, clarity: 0.24, vignette: 0.05, defaultGrainScale: 0.25),
        OpenDrtProfile(id: "fuji_nostalgic_neg", name: "富士怀旧负片 NN", brand: "富士", subtitle: "琥珀暖调高光，温润复古质感", category: .fujiSim, accentHex: "#D97706", exposureBoostEv: 0.22, contrast: 1.07, shadowLift: 0.042, highlightRoll: 0.89, saturation: 1.07, vibrance: 0.18, skinGlowLift: 0.13, skinWarmShift: 0.08, skyHueShift: -0.1, skySatBoost: 0.14, greenHueShift: 0.1, greenSatBoost: -0.04, redWarmShift: 0.1, shR: 0.004, shG: 0.006, shB: 0.01, midR: 0.024, midG: 0.012, midB: -0.014, hiR: 0.036, hiG: 0.022, hiB: -0.01, clarity: 0.16, bloomAmount: 0.22, bloomR: 1.08, bloomG: 0.99, bloomB: 0.88, defaultGrainScale: 0.38),
        OpenDrtProfile(id: "fuji_astia_soft", name: "富士柔和人像 Astia", brand: "富士", subtitle: "柔和粉白肤色，室内外人像自然", category: .fujiSim, accentHex: "#FB7185", exposureBoostEv: 0.26, contrast: 1.04, shadowLift: 0.05, highlightRoll: 0.92, vibrance: 0.2, skinGlowLift: 0.19, skinWarmShift: 0.02, skyHueShift: -0.06, skySatBoost: 0.18, skyLumBoost: 0.06, greenHueShift: 0.12, greenSatBoost: 0.08, redWarmShift: -0.06, shR: -0.004, shG: 0.004, shB: 0.016, midR: 0.014, midG: 0.006, midB: 0.006, hiR: 0.02, hiG: 0.012, hiB: 0.012, bloomAmount: 0.24, bloomR: 1.04, bloomB: 1.0, vignette: 0.04, defaultGrainScale: 0.22),
        OpenDrtProfile(id: "fuji_pro_neg_hi", name: "富士清透人像 Pro Neg", brand: "富士", subtitle: "微反差人像色调，阴影干净立体", category: .fujiSim, accentHex: "#818CF8", exposureBoostEv: 0.24, contrast: 1.08, shadowLift: 0.044, highlightRoll: 0.91, saturation: 0.99, skinGlowLift: 0.15, skinWarmShift: -0.02, skyHueShift: -0.1, skySatBoost: 0.14, skyLumBoost: 0.05, greenHueShift: 0.14, shR: -0.01, shG: 0.006, shB: 0.022, midR: 0.006, midG: 0.004, midB: 0.006, hiR: 0.014, hiG: 0.01, hiB: 0.01, clarity: 0.2, bloomAmount: 0.15, vignette: 0.06, defaultGrainScale: 0.28),
        OpenDrtProfile(id: "fuji_velvia_vivid", name: "富士鲜艳风光 Velvia", brand: "富士", subtitle: "饱满鲜明，适合蓝天、花草与风光", category: .fujiSim, accentHex: "#A855F7", exposureBoostEv: 0.16, contrast: 1.16, shadowLift: 0.022, highlightRoll: 0.87, saturation: 1.24, vibrance: 0.3, skinGlowLift: 0.06, skyHueShift: 0.04, skySatBoost: 0.3, skyLumBoost: 0.02, greenHueShift: 0.16, greenSatBoost: 0.22, redWarmShift: -0.05, shR: -0.014, shG: 0.004, shB: 0.026, midR: 0.01, midG: 0.004, midB: 0.006, hiR: 0.016, hiG: 0.008, hiB: 0.012, clarity: 0.28, bloomAmount: 0.1, defaultGrainScale: 0.25),
        OpenDrtProfile(id: "fuji_acros_silver", name: "富士精锐黑白 Acros", brand: "富士", subtitle: "银白高光配细腻灰阶，层次分明", category: .fujiSim, accentHex: "#E2E8F0", isMono: true, exposureBoostEv: 0.2, contrast: 1.18, shadowLift: 0.018, highlightRoll: 0.9, blackPoint: 0.012, saturation: 0.0, vibrance: 0.0, skinGlowLift: 0.14, clarity: 0.32, vignette: 0.12),
        OpenDrtProfile(id: "cine_hk_97", name: "港风霓虹 97", brand: "电影", subtitle: "青绿阴影与暖红灯光，复古夜色", category: .cineMood, accentHex: "#14B8A6", exposureBoostEv: 0.16, contrast: 1.16, shadowLift: 0.028, saturation: 1.14, vibrance: 0.24, skinWarmShift: 0.06, skyHueShift: -0.22, skySatBoost: 0.2, skyLumBoost: 0.02, greenHueShift: 0.28, greenSatBoost: 0.16, redWarmShift: 0.08, shR: -0.042, shG: 0.028, shB: 0.032, midR: 0.012, midG: 0.012, midB: -0.01, hiR: 0.042, hiG: 0.02, hiB: -0.018, clarity: 0.2, bloomAmount: 0.38, bloomR: 1.12, bloomG: 0.92, bloomB: 0.84, vignette: 0.16, defaultGrainScale: 0.55),
        OpenDrtProfile(id: "cine_teal_orange", name: "青橙电影感", brand: "电影", subtitle: "冷青暗部与暖橙高光，经典银幕色调", category: .cineMood, accentHex: "#06B6D4", exposureBoostEv: 0.18, contrast: 1.15, shadowLift: 0.026, highlightRoll: 0.87, saturation: 1.12, vibrance: 0.24, skinGlowLift: 0.1, skinWarmShift: 0.08, skyHueShift: -0.18, skySatBoost: 0.24, skyLumBoost: 0.02, greenHueShift: 0.2, greenSatBoost: -0.05, redWarmShift: 0.1, shR: -0.036, shG: 0.014, shB: 0.042, midR: 0.018, midG: 0.008, midB: -0.012, hiR: 0.036, hiG: 0.018, hiB: -0.016, clarity: 0.24, bloomAmount: 0.22, bloomR: 1.08, bloomG: 0.96, bloomB: 0.88, vignette: 0.12, defaultGrainScale: 0.4),
        OpenDrtProfile(id: "cine_golden_sunset", name: "落日熔金", brand: "光影", subtitle: "金橘暖霞伴轻柔漫射，适合傍晚逆光", category: .cineMood, accentHex: "#FB923C", exposureBoostEv: 0.22, contrast: 1.1, shadowLift: 0.042, highlightRoll: 0.89, saturation: 1.14, vibrance: 0.22, skinGlowLift: 0.14, skinWarmShift: 0.1, skyHueShift: -0.06, skySatBoost: 0.16, greenHueShift: -0.08, greenSatBoost: 0.04, redWarmShift: 0.12, shR: 0.014, shG: 0.004, shB: 0.016, midR: 0.036, midG: 0.014, midB: -0.024, hiR: 0.048, hiG: 0.024, hiB: -0.024, clarity: 0.16, bloomAmount: 0.34, bloomR: 1.14, bloomB: 0.82, defaultGrainScale: 0.32),
        OpenDrtProfile(id: "cine_blue_hour", name: "蓝调时刻", brand: "光影", subtitle: "深邃宝蓝夜空与暖黄街灯冷暖对比", category: .cineMood, accentHex: "#3B82F6", exposureBoostEv: 0.18, contrast: 1.14, shadowLift: 0.028, highlightRoll: 0.88, saturation: 1.12, vibrance: 0.28, skinGlowLift: 0.1, skinWarmShift: -0.04, skyHueShift: 0.06, skySatBoost: 0.32, greenHueShift: 0.24, greenSatBoost: 0.04, shR: -0.038, shG: 0.004, shB: 0.056, midR: -0.014, midG: 0.002, midB: 0.028, hiR: 0.022, hiG: 0.012, hiB: 0.008, clarity: 0.24, bloomAmount: 0.26, bloomR: 0.94, bloomG: 0.97, bloomB: 1.1, vignette: 0.12, defaultGrainScale: 0.36),
        OpenDrtProfile(id: "cine_black_mist", name: "黑柔滤镜 1/4", brand: "柔光", subtitle: "保持自然发色，仅叠加柔和灯光光晕", category: .cineMood, accentHex: "#E9D5FF", exposureBoostEv: 0.24, contrast: 1.04, shadowLift: 0.05, highlightRoll: 0.93, saturation: 1.05, vibrance: 0.18, skinGlowLift: 0.16, skinWarmShift: 0.02, skyHueShift: -0.08, skySatBoost: 0.14, skyLumBoost: 0.06, shR: 0.004, shG: 0.006, shB: 0.014, midR: 0.008, midG: 0.006, midB: 0.004, hiR: 0.018, hiG: 0.014, hiB: 0.014, clarity: 0.06, bloomAmount: 0.48, bloomR: 1.05, bloomG: 1.0, bloomB: 1.02, vignette: 0.06, defaultGrainScale: 0.22),
        OpenDrtProfile(id: "cine_moriyama_bw", name: "森山高反差黑白", brand: "街拍", subtitle: "粗颗粒强对比黑白，利落街头张力", category: .cineMood, accentHex: "#CBD5E1", isMono: true, contrast: 1.38, shadowLift: 0.004, highlightRoll: 0.92, blackPoint: 0.036, saturation: 0.0, vibrance: 0.0, clarity: 0.4, bloomAmount: 0.16, vignette: 0.22, defaultGrainScale: 0.85),
    ]

    private static let profileByID: [String: OpenDrtProfile] = {
        var map: [String: OpenDrtProfile] = [:]
        for profile in profiles { map[profile.id] = profile }
        return map
    }()

    static func profile(_ id: String) -> OpenDrtProfile? { profileByID[id] }

    /// Carries the mutable pixel buffer into concurrent rows without tripping
    /// strict-concurrency checking (each row owns disjoint bytes).
    private final class PixelBox: @unchecked Sendable {
        let pointer: UnsafeMutablePointer<UInt8>
        init(_ pointer: UnsafeMutablePointer<UInt8>) { self.pointer = pointer }
    }

    // MARK: - transfer tables (same quantisation as TRED's engine)

    private static let srgbToLin: [Float] = (0..<256).map { i in
        let x = Double(i) / 255.0
        return Float(x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4))
    }

    private static let linLutN = 4096
    private static let linToSrgb: [Float] = (0...4096).map { i in
        let x = Double(i) / 4096.0
        let s = x <= 0.0031308 ? x * 12.92 : 1.055 * pow(x, 1.0 / 2.4) - 0.055
        return Float(min(max(s, 0), 1))
    }

    @inline(__always)
    private static func linByte(_ lin: Float) -> Float {
        let clamped = min(max(lin, 0), 1)
        let idx = Int(clamped * Float(linLutN) + 0.5)
        return linToSrgb[min(max(idx, 0), linLutN)]
    }

    @inline(__always)
    private static func clamp01(_ v: Float) -> Float { min(max(v, 0), 1) }

    // MARK: - per-pixel grade (port of TRED's gradeSinglePixel)

    @inline(__always)
    static func gradePixel(_ pr: Float, _ pg: Float, _ pb: Float,
                           p: OpenDrtProfile, evGain: Float) -> (Float, Float, Float) {
        if p.isOriginalDirect { return (pr, pg, pb) }

        // 1) Decode to linear light + exposure boost.
        var r = srgbToLin[Int(clamp01(pr) * 255 + 0.5)] * evGain
        var g = srgbToLin[Int(clamp01(pg) * 255 + 0.5)] * evGain
        var b = srgbToLin[Int(clamp01(pb) * 255 + 0.5)] * evGain

        // 2) OpenDRT / AgX inset chromaticity matrix.
        let lumaLin = 0.2627 * r + 0.6780 * g + 0.0593 * b
        let hiMask = clamp01((lumaLin - 0.45) * 0.85)
        let inset = 0.04 + 0.14 * hiMask
        r += (lumaLin - r) * inset
        g += (lumaLin - g) * inset
        b += (lumaLin - b) * inset

        // 3) Rational hyperbolic filmic highlight compression.
        let peak = max(r, max(g, b))
        if peak > 1e-5 {
            let roll = min(max(p.highlightRoll, 0.75), 0.98)
            let compressedPeak = (peak * (1 + peak * (1 - roll) * 0.65)) / (1 + peak * 0.88)
            let ratio = min(compressedPeak / peak, 1.35)
            r *= ratio
            g *= ratio
            b *= ratio
        }

        // Display-referred [0..1].
        var sr = linByte(r)
        var sg = linByte(g)
        var sb = linByte(b)

        // 4) Black anchor + S-curve contrast + luminous shadow lift.
        if p.blackPoint > 0.001 {
            let inv = 1 / (1 - p.blackPoint)
            sr = clamp01((sr - p.blackPoint) * inv)
            sg = clamp01((sg - p.blackPoint) * inv)
            sb = clamp01((sb - p.blackPoint) * inv)
        }
        let pivot: Float = 0.46
        if abs(p.contrast - 1) > 0.005 {
            sr = clamp01(((sr - pivot) * p.contrast) + pivot)
            sg = clamp01(((sg - pivot) * p.contrast) + pivot)
            sb = clamp01(((sb - pivot) * p.contrast) + pivot)
        }
        if p.shadowLift > 0.001 {
            let l = 0.299 * sr + 0.587 * sg + 0.114 * sb
            let lift = (1 - l) * (1 - l) * p.shadowLift
            sr = clamp01(sr + lift)
            sg = clamp01(sg + lift)
            sb = clamp01(sb + lift)
        }

        // Monochrome path.
        if p.isMono {
            var mono = 0.34 * sr + 0.54 * sg + 0.12 * sb
            if p.skinGlowLift > 0.01 && sr > sb + 0.05 {
                mono = clamp01(mono + (sr - sb) * p.skinGlowLift * 0.45)
            }
            return (mono, mono, mono)
        }

        // 5) Six-hue HSL sculptor.
        let cMax = max(sr, max(sg, sb))
        let cMin = min(sr, min(sg, sb))
        let delta = cMax - cMin
        if delta > 0.008 {
            var hue: Float
            if cMax == sr {
                hue = 60 * (((sg - sb) / delta).truncatingRemainder(dividingBy: 6))
            } else if cMax == sg {
                hue = 60 * (((sb - sr) / delta) + 2)
            } else {
                hue = 60 * (((sr - sg) / delta) + 4)
            }
            if hue < 0 { hue += 360 }
            let sat: Float = cMax > 0.001 ? delta / cMax : 0
            let luma = 0.299 * sr + 0.587 * sg + 0.114 * sb

            var dHue: Float = 0
            var dSat: Float = 1
            var dLum: Float = 0

            // Skin window (10°..48°, moderate saturation).
            let skinDist = abs(hue - 26)
            if skinDist < 22 && sat >= 0.06 && sat <= 0.68 {
                let wSkin = (1 - skinDist / 22) * (1 - min(abs(luma - 0.62), 0.5))
                dLum += p.skinGlowLift * 0.24 * wSkin
                dHue += p.skinWarmShift * 26 * wSkin
                if p.skinGlowLift > 0.10 { dSat *= (1 - 0.07 * wSkin) }
            }

            // Red / rose / copper window.
            if abs(p.redWarmShift) > 0.005 {
                let redDist = min(abs(hue - 4), abs(hue - 364))
                if redDist < 24 {
                    let wRed = 1 - redDist / 24
                    dHue += p.redWarmShift * 35 * wRed
                }
            }

            // Foliage green window.
            let greenDist = abs(hue - 112)
            if greenDist < 46 {
                let wGreen = 1 - greenDist / 46
                dHue += p.greenHueShift * 42 * wGreen
                dSat *= (1 + p.greenSatBoost * wGreen)
            }

            // Sky / sea blue window.
            let skyDist = abs(hue - 214)
            if skyDist < 38 {
                let wSky = 1 - skyDist / 38
                dHue += p.skyHueShift * 46 * wSky
                dSat *= (1 + p.skySatBoost * wSky)
                dLum += p.skyLumBoost * 0.35 * wSky
            }

            let vibScale = p.saturation * (1 + p.vibrance * (1 - sat) * (1 - sat * 0.45)) * dSat

            if abs(dHue) > 0.2 || abs(vibScale - 1) > 0.005 || abs(dLum) > 0.002 {
                var newH = (hue + dHue).truncatingRemainder(dividingBy: 360)
                if newH < 0 { newH += 360 }
                let newS = clamp01(sat * vibScale)
                let newV = clamp01(cMax + dLum)
                let c = newV * newS
                let x = c * (1 - abs((newH / 60).truncatingRemainder(dividingBy: 2) - 1))
                let m = newV - c
                if newH < 60 {
                    sr = c + m; sg = x + m; sb = m
                } else if newH < 120 {
                    sr = x + m; sg = c + m; sb = m
                } else if newH < 180 {
                    sr = m; sg = c + m; sb = x + m
                } else if newH < 240 {
                    sr = m; sg = x + m; sb = c + m
                } else if newH < 300 {
                    sr = x + m; sg = m; sb = c + m
                } else {
                    sr = c + m; sg = m; sb = x + m
                }
            }
        }

        // 6) Color Balance RGB three-zone split toning.
        let y = 0.299 * sr + 0.587 * sg + 0.114 * sb
        let wSh = (1 - y) * (1 - y)
        let wHi = y * y
        let wMid = clamp01(4 * y * (1 - y))

        sr = clamp01(sr + p.shR * wSh + p.midR * wMid + p.hiR * wHi)
        sg = clamp01(sg + p.shG * wSh + p.midG * wMid + p.hiG * wHi)
        sb = clamp01(sb + p.shB * wSh + p.midB * wMid + p.hiB * wHi)
        return (sr, sg, sb)
    }

    // MARK: - 3D LUT bakes for the viewfinder

    struct Cubes: Sendable {
        let linear: [Float16]
        let srgb: [Float16]
    }

    private static let cubeLock = NSLock()
    nonisolated(unsafe) private static var cubeCache: [String: Cubes] = [:]

    static func cubes(for id: String) -> Cubes {
        cubeLock.lock()
        if let cached = cubeCache[id] {
            cubeLock.unlock()
            return cached
        }
        cubeLock.unlock()
        let result = bakeCubes(id: id)
        cubeLock.lock()
        if cubeCache.count > 10 { cubeCache.removeAll() }
        cubeCache[id] = result
        cubeLock.unlock()
        return result
    }

    private static func bakeCubes(id: String) -> Cubes {
        let p = profile(id) ?? profiles[0]
        let n = dimension
        let count = n * n * n * 4
        var linear = [Float16](repeating: 0, count: count)
        var srgb = [Float16](repeating: 0, count: count)
        let evGain = powf(2, p.exposureBoostEv)
        let maxIdx = Float(n - 1)
        var out = 0
        for bi in 0..<n {
            let bLin = Float(bi) / maxIdx
            let bS = PreviewLUTBaker.linearToSRGB(bLin)
            for gi in 0..<n {
                let gLin = Float(gi) / maxIdx
                let gS = PreviewLUTBaker.linearToSRGB(gLin)
                for ri in 0..<n {
                    let rLin = Float(ri) / maxIdx
                    let rS = PreviewLUTBaker.linearToSRGB(rLin)
                    // linear-light grid (viewfinder film path)
                    let outLinear = p.isOriginalDirect
                        ? (rS, gS, bS)
                        : gradePixel(rS, gS, bS, p: p, evGain: evGain)
                    linear[out] = Float16(clamp01(outLinear.0))
                    linear[out + 1] = Float16(clamp01(outLinear.1))
                    linear[out + 2] = Float16(clamp01(outLinear.2))
                    linear[out + 3] = 1
                    // uniform sRGB grid (Core Image / MovieGrade bakes)
                    let outSrgb = p.isOriginalDirect
                        ? (rLin, gLin, bLin)
                        : gradePixel(rLin, gLin, bLin, p: p, evGain: evGain)
                    srgb[out] = Float16(clamp01(outSrgb.0))
                    srgb[out + 1] = Float16(clamp01(outSrgb.1))
                    srgb[out + 2] = Float16(clamp01(outSrgb.2))
                    srgb[out + 3] = 1
                    out += 4
                }
            }
        }
        return Cubes(linear: linear, srgb: srgb)
    }

    /// Viewfinder bloom / grain strengths approximating the profile's optics.
    static func previewFx(_ p: OpenDrtProfile) -> (grain: Float, halation: Float, glare: Float) {
        if p.isOriginalDirect { return (0, 0, 0) }
        let grain = min(max(p.defaultGrainScale * 1.1, 0.10), 0.85)
        let glare = min(max(p.bloomAmount * 2.2, 0), 0.85)
        return (grain, 0, glare)
    }

    // MARK: - full-resolution still pipeline

    /// Develop a single camera capture with the complete OpenDRT look: grade,
    /// white balance, clarity, optical bloom, vignette and grain, then the
    /// tilt-shift blur. Returns nil when the image cannot be decoded.
    static func process(data: Data, profileID: String,
                        kelvin: Double? = nil, tint: Double? = nil,
                        tiltShift: Double = 0) -> Data? {
        guard let p = profile(profileID) else { return nil }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let w = cg.width
        let h = cg.height
        guard w > 0, h > 0 else { return nil }
        let bytesPerRow = w * 4
        let total = bytesPerRow * h
        let raw = UnsafeMutableRawPointer.allocate(byteCount: total, alignment: 16)
        defer { raw.deallocate() }
        guard let ctx = CGContext(data: raw, width: w, height: h,
                                  bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                                  space: colorSpace,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                                    | CGBitmapInfo.byteOrder32Big.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        let px = raw.bindMemory(to: UInt8.self, capacity: total)
        let pixelBox = PixelBox(px)

        var wb = SIMD3<Float>(1, 1, 1)
        if abs((kelvin ?? 6500) - 6500) > 0.5 || abs((tint ?? 0)) > 0.5 {
            wb = PostGrade.whiteBalanceGains(kelvin: kelvin ?? 6500, tint: tint ?? 0)
        }
        let wbActive = abs(wb.x - 1) > 0.001 || abs(wb.y - 1) > 0.001 || abs(wb.z - 1) > 0.001

        if p.isOriginalDirect {
            if wbActive {
                let wbr = wb.x, wbg = wb.y, wbb = wb.z
                DispatchQueue.concurrentPerform(iterations: h) { y in
                    let px = pixelBox.pointer
                    var i = y * w * 4
                    for _ in 0..<w {
                        px[i] = UInt8(min(max(Float(px[i]) * wbr, 0), 255))
                        px[i + 1] = UInt8(min(max(Float(px[i + 1]) * wbg, 0), 255))
                        px[i + 2] = UInt8(min(max(Float(px[i + 2]) * wbb, 0), 255))
                        px[i + 3] = 255
                        i += 4
                    }
                }
            }
        } else {
            let evGain = powf(2, p.exposureBoostEv)
            let wbr = wb.x, wbg = wb.y, wbb = wb.z
            DispatchQueue.concurrentPerform(iterations: h) { y in
                let px = pixelBox.pointer
                var i = y * w * 4
                for _ in 0..<w {
                    let r = Float(px[i]) / 255
                    let g = Float(px[i + 1]) / 255
                    let b = Float(px[i + 2]) / 255
                    let out = gradePixel(r, g, b, p: p, evGain: evGain)
                    px[i] = UInt8(min(max(out.0 * wbr, 0), 1) * 255 + 0.5)
                    px[i + 1] = UInt8(min(max(out.1 * wbg, 0), 1) * 255 + 0.5)
                    px[i + 2] = UInt8(min(max(out.2 * wbb, 0), 1) * 255 + 0.5)
                    px[i + 3] = 255
                    i += 4
                }
            }
            applySpatialOptics(px, width: w, height: h, profile: p)
            if wbActive {
                // Geometry-only operations follow the optics.
            }
        }

        guard var image = ctx.makeImage() else { return nil }
        if tiltShift > 0.001 {
            let ci = PostGrade.tiltShift(CIImage(cgImage: image), strength: tiltShift)
            if let tilted = PostGrade.context.createCGImage(ci, from: ci.extent) {
                image = tilted
            }
        }
        return UIImage(cgImage: image).jpegData(compressionQuality: 0.95)
    }

    // MARK: - spatial optics (port of TRED's applySpatialOpticsInPlace)

    private static func applySpatialOptics(_ px: UnsafeMutablePointer<UInt8>,
                                           width w: Int, height h: Int,
                                           profile p: OpenDrtProfile) {
        let clarity: Float = min(max(p.clarity, 0), 0.50)
        let bloom: Float = min(max(p.bloomAmount, 0), 0.85)
        let vignette: Float = min(max(p.vignette, 0), 0.35)
        let grainAmp: Float = min(max(0.45 * p.defaultGrainScale * 14, 0), 16)
        let isMono: Bool = p.isMono
        let needSpatial: Bool = clarity > 0.02 || bloom > 0.02
        guard needSpatial || vignette > 0.01 || grainAmp > 0.25 else { return }

        let sw: Int = max(min(w / 10, 280), 48)
        let sh: Int = max(min(h / 10, 280), 48)
        let n: Int = sw * sh

        var blurR = [Float](repeating: 0, count: needSpatial ? n : 0)
        var blurG = [Float](repeating: 0, count: needSpatial ? n : 0)
        var blurB = [Float](repeating: 0, count: needSpatial ? n : 0)
        var hiR = [Float](repeating: 0, count: needSpatial ? n : 0)
        var hiG = [Float](repeating: 0, count: needSpatial ? n : 0)
        var hiB = [Float](repeating: 0, count: needSpatial ? n : 0)

        if needSpatial {
            for sy in 0..<sh {
                let fy = min(Int((Float(sy) + 0.5) * Float(h) / Float(sh)), h - 1)
                for sx in 0..<sw {
                    let fx = min(Int((Float(sx) + 0.5) * Float(w) / Float(sw)), w - 1)
                    let i = (fy * w + fx) * 4
                    let r: Float = Float(px[i]) / 255
                    let g: Float = Float(px[i + 1]) / 255
                    let b: Float = Float(px[i + 2]) / 255
                    let o = sy * sw + sx
                    blurR[o] = r
                    blurG[o] = g
                    blurB[o] = b
                    let lum: Float = 0.299 * r + 0.587 * g + 0.114 * b
                    let hm: Float = clamp01((lum - 0.64) / 0.36)
                    let mask: Float = hm * hm * (3 - 2 * hm)
                    hiR[o] = r * mask
                    hiG[o] = g * mask
                    hiB[o] = b * mask
                }
            }
            if clarity > 0.02 {
                boxBlur(&blurR, sw, sh, 3)
                boxBlur(&blurG, sw, sh, 3)
                boxBlur(&blurB, sw, sh, 3)
            }
            if bloom > 0.02 {
                boxBlur(&hiR, sw, sh, 6)
                boxBlur(&hiG, sw, sh, 6)
                boxBlur(&hiB, sw, sh, 6)
                boxBlur(&hiR, sw, sh, 5)
                boxBlur(&hiG, sw, sh, 5)
                boxBlur(&hiB, sw, sh, 5)
            }
        }

        var grainLut = [Float](repeating: 0, count: grainAmp > 0.25 ? 1025 : 0)
        if grainAmp > 0.25 {
            for idx in 0...1024 {
                let lum: Float = Float(idx) / 1024
                let prod: Float = lum * (1 - lum)
                let root: Float = sqrtf(max(prod, 0))
                let mid: Float = min(max(0.20 + 2.05 * root, 0.10), 1)
                let t: Float = min(max((lum - 0.68) / 0.26, 0), 1)
                let taper: Float = 1 - t * t * (3 - 2 * t) * 0.85
                grainLut[idx] = mid * taper
            }
        }

        let baseSeed: UInt32 = 0x5DEECE66
        let pixelBox = PixelBox(px)
        let bloomR: Float = p.bloomR
        let bloomG: Float = p.bloomG
        let bloomB: Float = p.bloomB
        let blurRs = blurR
        let blurGs = blurG
        let blurBs = blurB
        let giRs = hiR
        let giGs = hiG
        let giBs = hiB
        let lut = grainLut

        DispatchQueue.concurrentPerform(iterations: h) { y in
            spatialRow(y, width: w, height: h, sw: sw, sh: sh,
                       px: pixelBox.pointer,
                       blurRs: blurRs, blurGs: blurGs, blurBs: blurBs,
                       giRs: giRs, giGs: giGs, giBs: giBs,
                       needSpatial: needSpatial, clarity: clarity, bloom: bloom,
                       bloomR: bloomR, bloomG: bloomG, bloomB: bloomB,
                       vignette: vignette, grainAmp: grainAmp, grainLut: lut,
                       isMono: isMono, baseSeed: baseSeed)
        }
    }

    private static func spatialRow(_ y: Int, width w: Int, height h: Int,
                                   sw: Int, sh: Int,
                                   px: UnsafeMutablePointer<UInt8>,
                                   blurRs: [Float], blurGs: [Float], blurBs: [Float],
                                   giRs: [Float], giGs: [Float], giBs: [Float],
                                   needSpatial: Bool, clarity: Float, bloom: Float,
                                   bloomR: Float, bloomG: Float, bloomB: Float,
                                   vignette: Float, grainAmp: Float, grainLut: [Float],
                                   isMono: Bool, baseSeed: UInt32) {
        let invW: Float = 1 / Float(w)
        let invH: Float = 1 / Float(h)
        let inv127: Float = 1.0 / 127.5
        let rowHash: UInt32 = UInt32(truncatingIfNeeded: y &* -1640531527)
        var rng: UInt32 = baseSeed ^ rowHash
        if rng == 0 { rng = 0x12345678 }
        let ny: Float = (Float(y) * invH - 0.5) * 2
        let ny2: Float = ny * ny
        let syF: Float = Float(y) * invH * Float(sh - 1)
        let sy0: Int = min(max(Int(syF), 0), sh - 1)
        let sy1: Int = min(sy0 + 1, sh - 1)
        let fy: Float = syF - Float(sy0)
        let invFy: Float = 1 - fy
        let r0: Int = sy0 * sw
        let r1: Int = sy1 * sw

        var i = y * w * 4
        for x in 0..<w {
            var r: Float = Float(px[i]) / 255
            var g: Float = Float(px[i + 1]) / 255
            var b: Float = Float(px[i + 2]) / 255

            if needSpatial {
                let sxF: Float = Float(x) * invW * Float(sw - 1)
                let sx0: Int = min(max(Int(sxF), 0), sw - 1)
                let sx1: Int = min(sx0 + 1, sw - 1)
                let fx: Float = sxF - Float(sx0)
                let invFx: Float = 1 - fx
                let i00 = r0 + sx0
                let i10 = r0 + sx1
                let i01 = r1 + sx0
                let i11 = r1 + sx1
                let w00: Float = invFx * invFy
                let w10: Float = fx * invFy
                let w01: Float = invFx * fy
                let w11: Float = fx * fy
                if clarity > 0.02 {
                    let br: Float = blurRs[i00] * w00 + blurRs[i10] * w10 + blurRs[i01] * w01 + blurRs[i11] * w11
                    let bg: Float = blurGs[i00] * w00 + blurGs[i10] * w10 + blurGs[i01] * w01 + blurGs[i11] * w11
                    let bb: Float = blurBs[i00] * w00 + blurBs[i10] * w10 + blurBs[i01] * w01 + blurBs[i11] * w11
                    let lum: Float = 0.299 * r + 0.587 * g + 0.114 * b
                    let edge: Float = 4 * lum * (1 - lum)
                    let midW: Float = min(max(edge, 0.15), 1) * clarity * 0.55
                    r += (r - br) * midW
                    g += (g - bg) * midW
                    b += (b - bb) * midW
                }
                if bloom > 0.02 {
                    let scale: Float = bloom * 0.62
                    let sr0: Float = giRs[i00] * w00 + giRs[i10] * w10 + giRs[i01] * w01 + giRs[i11] * w11
                    let sg0: Float = giGs[i00] * w00 + giGs[i10] * w10 + giGs[i01] * w01 + giGs[i11] * w11
                    let sb0: Float = giBs[i00] * w00 + giBs[i10] * w10 + giBs[i01] * w01 + giBs[i11] * w11
                    let hr: Float = sr0 * scale * bloomR
                    let hg: Float = sg0 * scale * bloomG
                    let hb: Float = sb0 * scale * bloomB
                    let hrc: Float = min(max(hr, 0), 0.85)
                    let hgc: Float = min(max(hg, 0), 0.85)
                    let hbc: Float = min(max(hb, 0), 0.85)
                    r = 1 - (1 - clamp01(r)) * (1 - hrc)
                    g = 1 - (1 - clamp01(g)) * (1 - hgc)
                    b = 1 - (1 - clamp01(b)) * (1 - hbc)
                }
            }

            if vignette > 0.01 {
                let nx: Float = (Float(x) * invW - 0.5) * 2
                let d2: Float = min(nx * nx + ny2, 2)
                let vf: Float = min(max(1 - d2 * vignette * 0.34, 0.65), 1)
                r *= vf
                g *= vf
                b *= vf
            }

            var outR: Float = r * 255
            var outG: Float = g * 255
            var outB: Float = b * 255

            if grainAmp > 0.25 {
                let lumValue: Float = 0.299 * r + 0.587 * g + 0.114 * b
                let lumIdx: Int = min(max(Int(lumValue * 1024), 0), 1024)
                let weight: Float = grainLut[lumIdx]
                rng ^= rng << 13
                rng ^= rng >> 17
                rng ^= rng << 5
                let n1: Float = Float(rng & 0xFF) * inv127 - 1
                rng ^= rng << 13
                rng ^= rng >> 17
                rng ^= rng << 5
                let n2: Float = Float(rng & 0xFF) * inv127 - 1
                let lumaNoise: Float = (n1 + n2) * 0.50 * grainAmp * weight * 0.82
                var chromaJitter: Float = 0
                if !isMono {
                    let jitter: Float = Float((rng >> 8) & 0xFF) * inv127 - 1
                    chromaJitter = jitter * grainAmp * weight * 0.08
                }
                outR += lumaNoise + chromaJitter
                outG += lumaNoise
                outB += lumaNoise - chromaJitter * 0.7
            }

            px[i] = UInt8(min(max(outR, 0), 255) + 0.5)
            px[i + 1] = UInt8(min(max(outG, 0), 255) + 0.5)
            px[i + 2] = UInt8(min(max(outB, 0), 255) + 0.5)
            px[i + 3] = 255
            i += 4
        }
    }

    private static func boxBlur(_ data: inout [Float], _ w: Int, _ h: Int, _ radius: Int) {
        guard radius > 0, w >= 3, h >= 3 else { return }
        let count = data.count
        var tmp = [Float](repeating: 0, count: count)
        let win = Float(radius * 2 + 1)
        // horizontal
        for y in 0..<h {
            let row = y * w
            var acc: Float = 0
            for k in -radius...radius {
                acc += data[row + min(max(k, 0), w - 1)]
            }
            for x in 0..<w {
                tmp[row + x] = acc / win
                let addIdx = min(x + radius + 1, w - 1)
                let subIdx = max(x - radius, 0)
                acc += data[row + addIdx] - data[row + subIdx]
            }
        }
        // vertical
        for x in 0..<w {
            var acc: Float = 0
            for k in -radius...radius {
                acc += tmp[min(max(k, 0), h - 1) * w + x]
            }
            for y in 0..<h {
                data[y * w + x] = acc / win
                let addIdx = min(y + radius + 1, h - 1)
                let subIdx = max(y - radius, 0)
                acc += tmp[addIdx * w + x] - tmp[subIdx * w + x]
            }
        }
    }
}
