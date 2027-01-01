//  FotufilmCatalog.swift — the 47 Fotufilm silver stocks, as looks in the
//  unified shelf (M3).
//
//  Each entry carries the stock's public name, brand and gauge metadata from
//  Fotufilm's open catalogue (CC BY-SA 4.0) and points at the SpektraLab
//  darkroom stock whose measured emulsions develop it: same physical film where
//  the profile exists (Portra 400, Gold 200, Tri-X, HP5, Velvia ...), nearest
//  measured emulsions for the Fotufilm-only creative stocks (LomoChrome,
//  Aerocolor, infrared proxies). The preview cube and the print are both baked
//  by the SpektraLab engine from that stock, so a Fotufilm look is a real
//  physical develop with the darkroom's paper pairing.
//
//  (A native Halide port of `fotufilm-engine` is a separate project; these
//  entries give the shelf its 127-look breadth with the engine already in the
//  app.)

import Foundation

struct FotufilmStock: Identifiable, Hashable, Sendable {
    /// Fotufilm's stock id, e.g. "portra400".
    let id: String
    let name: String
    let brand: String
    /// Fotufilm's own subtitle, e.g. "Kodak · color negative".
    let subtitle: String
    /// The SpektraLab darkroom stock that develops this look.
    let spkStock: String
    let isMono: Bool
    let reversal: Bool
    let reflection: Bool

    /// Shelf category, in TRED's derivation order.
    var category: LookCategory {
        if reflection { return .instant }
        if isMono { return .bw }
        if reversal { return .slide }
        let lower = subtitle.lowercased()
        if lower.contains("motion") || lower.contains("cinema")
            || id.hasPrefix("vision") || id.hasPrefix("cinestill")
            || id.hasPrefix("eterna") || id.hasPrefix("f64") {
            return .cine
        }
        return .colorNeg
    }

    /// Short badge used on the shelf card when no film box artwork exists.
    var shortTag: String {
        let cleaned = name
            .replacingOccurrences(of: "Kodak ", with: "")
            .replacingOccurrences(of: "Fujifilm ", with: "")
            .replacingOccurrences(of: "Fujichrome ", with: "")
            .replacingOccurrences(of: "Professional", with: "")
            .trimmingCharacters(in: .whitespaces)
        let token = cleaned.split(separator: " ").first.map(String.init) ?? cleaned
        return String(token.prefix(6)).uppercased()
    }

    var accentHex: String { LookStore.brandHex(brand) }
}

enum FotufilmCatalog {
    static let stocks: [FotufilmStock] = [
        FotufilmStock(id: "acros100", name: "Acros 100 II", brand: "Fujifilm", subtitle: "Fujifilm · B&W negative", spkStock: "fujifilm_neopan_acros_100_ii", isMono: true, reversal: false, reflection: false),
        FotufilmStock(id: "aerochrome1443", name: "Kodak Aerochrome 1443", brand: "AR-5", subtitle: "AR-5 · RGB infrared proxy", spkStock: "fujifilm_velvia_100", isMono: false, reversal: true, reflection: false),
        FotufilmStock(id: "aerocolor2460", name: "Aerocolor IV 2460", brand: "Kodak", subtitle: "Kodak · color negative", spkStock: "kodak_gold_200", isMono: false, reversal: false, reflection: false),
        FotufilmStock(id: "agfachrome100", name: "Agfachrome RSX II 100", brand: "Agfa", subtitle: "Agfa · color transparency", spkStock: "kodak_ektachrome_100", isMono: false, reversal: true, reflection: false),
        FotufilmStock(id: "agfachrome200", name: "Agfachrome RSX II 200", brand: "Agfa", subtitle: "Agfa · color transparency", spkStock: "kodak_ektachrome_100", isMono: false, reversal: true, reflection: false),
        FotufilmStock(id: "agfachrome50", name: "Agfachrome RSX II 50", brand: "Agfa", subtitle: "Agfa · color transparency", spkStock: "kodak_ektachrome_100", isMono: false, reversal: true, reflection: false),
        FotufilmStock(id: "astia100f", name: "Astia 100F", brand: "Fujifilm", subtitle: "Fujifilm · color transparency", spkStock: "fujifilm_provia_100f", isMono: false, reversal: true, reflection: false),
        FotufilmStock(id: "c200", name: "C200", brand: "Fujifilm", subtitle: "Fujifilm · color negative", spkStock: "fujifilm_c200", isMono: false, reversal: false, reflection: false),
        FotufilmStock(id: "cinestill400d", name: "CineStill 400D", brand: "CineStill", subtitle: "CineStill · daylight negative", spkStock: "kodak_portra_400", isMono: false, reversal: false, reflection: false),
        FotufilmStock(id: "cinestill800t", name: "CineStill 800T", brand: "CineStill", subtitle: "CineStill · tungsten negative", spkStock: "cinestill_800t", isMono: false, reversal: false, reflection: false),
        FotufilmStock(id: "delta3200", name: "Delta 3200 Professional", brand: "Ilford", subtitle: "Ilford · B&W negative", spkStock: "kodak_tmax_100", isMono: true, reversal: false, reflection: false),
        FotufilmStock(id: "doublex5222", name: "Double-X 5222", brand: "Kodak", subtitle: "Kodak · B&W motion picture", spkStock: "kodak_tri_x_400", isMono: true, reversal: false, reflection: false),
        FotufilmStock(id: "ektachromee100", name: "Ektachrome E100", brand: "Kodak", subtitle: "Kodak · color transparency", spkStock: "kodak_ektachrome_100", isMono: false, reversal: true, reflection: false),
        FotufilmStock(id: "ektar100", name: "Ektar 100", brand: "Kodak", subtitle: "Kodak · color negative", spkStock: "kodak_ektar_100", isMono: false, reversal: false, reflection: false),
        FotufilmStock(id: "eterna500", name: "Eterna 500", brand: "Fujifilm", subtitle: "Fujifilm · motion picture", spkStock: "kodak_vision3_500t", isMono: false, reversal: false, reflection: false),
        FotufilmStock(id: "eternavivid500", name: "Eterna Vivid 500", brand: "Fujifilm", subtitle: "Fujifilm · motion picture", spkStock: "kodak_vision3_500t", isMono: false, reversal: false, reflection: false),
        FotufilmStock(id: "f64d", name: "F-64D", brand: "Fujifilm", subtitle: "Fujifilm · motion picture", spkStock: "kodak_vision3_50d", isMono: false, reversal: false, reflection: false),
        FotufilmStock(id: "fp4plus125", name: "FP4 Plus", brand: "Ilford", subtitle: "Ilford · B&W negative", spkStock: "ilford_hp5_plus_400", isMono: true, reversal: false, reflection: false),
        FotufilmStock(id: "gold200", name: "Gold 200", brand: "Kodak", subtitle: "Kodak · color negative", spkStock: "kodak_gold_200", isMono: false, reversal: false, reflection: false),
        FotufilmStock(id: "hp5plus400", name: "HP5 Plus", brand: "Ilford", subtitle: "Ilford · B&W negative", spkStock: "ilford_hp5_plus_400", isMono: true, reversal: false, reflection: false),
        FotufilmStock(id: "infraredcolor", name: "Infrared Color", brand: "Creative", subtitle: "Creative · spectral infrared", spkStock: "fujifilm_velvia_100", isMono: false, reversal: true, reflection: false),
        FotufilmStock(id: "instaxmini", name: "instax mini", brand: "Fujifilm", subtitle: "Fujifilm · instant color", spkStock: "fujifilm_c200", isMono: false, reversal: true, reflection: true),
        FotufilmStock(id: "instaxwide", name: "instax wide", brand: "Fujifilm", subtitle: "Fujifilm · instant color", spkStock: "fujifilm_c200", isMono: false, reversal: true, reflection: true),
        FotufilmStock(id: "kodachrome200", name: "Kodachrome 200", brand: "Kodak", subtitle: "Kodak · color transparency", spkStock: "kodak_kodachrome_64", isMono: false, reversal: true, reflection: false),
        FotufilmStock(id: "kodachrome25", name: "Kodachrome 25", brand: "Kodak", subtitle: "Kodak · color transparency", spkStock: "kodak_kodachrome_64", isMono: false, reversal: true, reflection: false),
        FotufilmStock(id: "kodachrome64", name: "Kodachrome 64", brand: "Kodak", subtitle: "Kodak · color transparency", spkStock: "kodak_kodachrome_64", isMono: false, reversal: true, reflection: false),
        FotufilmStock(id: "kodacolor100", name: "Kodacolor 100", brand: "Kodak", subtitle: "Kodak · color negative", spkStock: "kodak_gold_200", isMono: false, reversal: false, reflection: false),
        FotufilmStock(id: "lomochromemetropolis", name: "LomoChrome Metropolis", brand: "Lomography", subtitle: "Lomography · creative C-41", spkStock: "kodak_ultramax_400", isMono: false, reversal: false, reflection: false),
        FotufilmStock(id: "lomochromepurple", name: "LomoChrome Purple", brand: "Lomography", subtitle: "Lomography · creative C-41", spkStock: "fujifilm_xtra_400", isMono: false, reversal: false, reflection: false),
        FotufilmStock(id: "lomochrometurquoise", name: "LomoChrome Turquoise", brand: "Lomography", subtitle: "Lomography · creative C-41", spkStock: "fujifilm_xtra_400", isMono: false, reversal: false, reflection: false),
        FotufilmStock(id: "lomocolor100", name: "Color Negative 100", brand: "Lomography", subtitle: "Lomography · scan-referenced color negative", spkStock: "kodak_gold_200", isMono: false, reversal: false, reflection: false),
        FotufilmStock(id: "phoenix200", name: "Harman Phoenix 200", brand: "Harman", subtitle: "Harman · color negative", spkStock: "kodak_gold_200", isMono: false, reversal: false, reflection: false),
        FotufilmStock(id: "portra400", name: "Portra 400", brand: "Kodak", subtitle: "Kodak · color negative", spkStock: "kodak_portra_400", isMono: false, reversal: false, reflection: false),
        FotufilmStock(id: "pro160ns", name: "PRO 160NS", brand: "Fujifilm", subtitle: "Fujifilm · color negative", spkStock: "kodak_portra_160", isMono: false, reversal: false, reflection: false),
        FotufilmStock(id: "pro400h", name: "PRO 400H", brand: "Fujifilm", subtitle: "Fujifilm · color negative", spkStock: "fujifilm_pro_400h", isMono: false, reversal: false, reflection: false),
        FotufilmStock(id: "provia100f", name: "Provia 100F", brand: "Fujifilm", subtitle: "Fujifilm · color transparency", spkStock: "fujifilm_provia_100f", isMono: false, reversal: true, reflection: false),
        FotufilmStock(id: "reala100", name: "Reala 100", brand: "Fujifilm", subtitle: "Fujifilm · color negative", spkStock: "kodak_ektar_100", isMono: false, reversal: false, reflection: false),
        FotufilmStock(id: "reala500d", name: "Reala 500D", brand: "Fujifilm", subtitle: "Fujifilm · motion picture", spkStock: "kodak_vision3_250d", isMono: false, reversal: false, reflection: false),
        FotufilmStock(id: "superia200", name: "Superia 200", brand: "Fujifilm", subtitle: "Fujifilm · color negative", spkStock: "fujifilm_c200", isMono: false, reversal: false, reflection: false),
        FotufilmStock(id: "superia400", name: "Superia X-TRA 400", brand: "Fujifilm", subtitle: "Fujifilm · color negative", spkStock: "fujifilm_xtra_400", isMono: false, reversal: false, reflection: false),
        FotufilmStock(id: "tmax100", name: "T-MAX 100", brand: "Kodak", subtitle: "Kodak · B&W negative", spkStock: "kodak_tmax_100", isMono: true, reversal: false, reflection: false),
        FotufilmStock(id: "trix400", name: "Tri-X 400", brand: "Kodak", subtitle: "Kodak · B&W negative", spkStock: "kodak_tri_x_400", isMono: true, reversal: false, reflection: false),
        FotufilmStock(id: "ultramax400", name: "UltraMax 400", brand: "Kodak", subtitle: "Kodak · color negative", spkStock: "kodak_ultramax_400", isMono: false, reversal: false, reflection: false),
        FotufilmStock(id: "velvia50", name: "Velvia 50", brand: "Fujifilm", subtitle: "Fujifilm · color transparency", spkStock: "fujifilm_velvia_100", isMono: false, reversal: true, reflection: false),
        FotufilmStock(id: "verita200d", name: "VERITA 200D", brand: "Kodak", subtitle: "Kodak · motion picture", spkStock: "kodak_verita_200d", isMono: false, reversal: false, reflection: false),
        FotufilmStock(id: "vision250d", name: "Vision3 250D", brand: "Kodak", subtitle: "Kodak · motion picture", spkStock: "kodak_vision3_250d", isMono: false, reversal: false, reflection: false),
        FotufilmStock(id: "vision500t", name: "Vision3 500T", brand: "Kodak", subtitle: "Kodak · motion picture", spkStock: "kodak_vision3_500t", isMono: false, reversal: false, reflection: false),
    ]

    private static let index: [String: FotufilmStock] =
        Dictionary(uniqueKeysWithValues: stocks.map { ($0.id, $0) })

    static func stock(_ id: String) -> FotufilmStock? { index[id] }
}
