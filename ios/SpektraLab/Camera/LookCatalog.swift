//  LookCatalog.swift — the unified roll library for the camera.
//
//  M2 brings TRED-FilmCamera's single shelf together: the 33 OpenDRT
//  direct-digital profiles (直出), the 25 SpektraLab darkroom stocks (暗房)
//  and the 22 custom style LUTs (LUT) live in one catalogue with categories,
//  engine badges, search, favourites and recents. (The 47 Fotufilm silver
//  stocks join the same catalogue in M3.)

import SwiftUI
import UIKit

/// Shelf categories, in TRED's order. `recommended` and `all` are virtual
/// buckets; the rest are item categories.
enum LookCategory: String, CaseIterable, Identifiable, Hashable, Sendable {
    case recommended = "精选推荐"
    case all = "全部"
    case clearAiry = "清透日常"
    case retroCam = "经典相机"
    case fujiSim = "富士色彩"
    case cineMood = "电影光影"
    case colorNeg = "彩色负片"
    case bw = "黑白"
    case slide = "反转片"
    case cine = "电影卷"
    case instant = "拍立得"

    var id: String { rawValue }
}

/// Which engine develops a look.
enum LookEngine: String, CaseIterable, Identifiable, Hashable, Sendable {
    case drt, film, style, fotufilm

    var id: String { rawValue }

    /// Badge printed on cards and rows.
    var badge: String {
        switch self {
        case .drt: return "直出"
        case .film: return "暗房"
        case .style: return "LUT"
        case .fotufilm: return "银盐"
        }
    }

    var title: String {
        switch self {
        case .drt: return "数码直出"
        case .film: return "暗房胶片"
        case .style: return "特调 LUT"
        case .fotufilm: return "Fotufilm 银盐"
        }
    }
}

/// One selectable look on the shelf.
struct LookItem: Identifiable, Hashable, Sendable {
    /// Globally unique id: "drt:<profile>", "spk:<stock>", "lut:<style>".
    let id: String
    let engine: LookEngine
    /// Engine-native id (profile id / stock id / style id).
    let nativeID: String
    let name: String
    let brand: String
    let subtitle: String
    let category: LookCategory
    let accentHex: String
    let shortTag: String
    let isMono: Bool
    /// The darkroom stock, for film artwork (nil for 直出 / LUT).
    let stock: Stock?
}

/// Observable shelf state: the catalogue plus persistent favourites, recents
/// and the last selected look.
final class LookStore: ObservableObject {
    @Published private(set) var items: [LookItem] = []
    @Published private(set) var favorites: Set<String> = []
    @Published private(set) var recents: [String] = []
    @Published private(set) var isBuilt = false

    private var byID: [String: LookItem] = [:]
    private var recommendedIDs: [String] = []

    private static let favKey = "camera.look.favorites"
    private static let recentKey = "camera.look.recents"
    private static let selectedKey = "camera.look.selected"

    init() {
        if let saved = UserDefaults.standard.stringArray(forKey: Self.favKey) {
            favorites = Set(saved)
        }
        if let saved = UserDefaults.standard.stringArray(forKey: Self.recentKey) {
            recents = saved
        }
    }

    func build(films: [Stock]) {
        guard !isBuilt else { return }
        var list: [LookItem] = []

        // 1) OpenDRT direct-digital profiles (original first).
        for profile in OpenDrtEngine.profiles {
            list.append(LookItem(id: "drt:\(profile.id)", engine: .drt,
                                 nativeID: profile.id, name: profile.name,
                                 brand: profile.brand, subtitle: profile.subtitle,
                                 category: profile.category, accentHex: profile.accentHex,
                                 shortTag: profile.shortTag, isMono: profile.isMono,
                                 stock: nil))
        }

        // 2) SpektraLab darkroom stocks.
        for stock in films where stock.id != StockCatalog.noEffectID {
            let brand = Self.filmBrand(stock)
            let category: LookCategory
            if stock.monochrome {
                category = .bw
            } else if stock.type == .positive {
                category = .slide
            } else if stock.id.contains("vision") || stock.id.contains("cinestill") {
                category = .cine
            } else {
                category = .colorNeg
            }
            let suffix = stock.name.hasPrefix(brand)
                ? String(stock.name.dropFirst(brand.count)).trimmingCharacters(in: .whitespaces)
                : stock.name
            let tag = String(suffix.replacingOccurrences(of: " ", with: "").uppercased().prefix(4))
            list.append(LookItem(id: "spk:\(stock.id)", engine: .film,
                                 nativeID: stock.id, name: stock.name,
                                 brand: brand, subtitle: "\(brand) · 暗房胶片",
                                 category: category, accentHex: Self.brandHex(brand),
                                 shortTag: tag.isEmpty ? "FILM" : tag,
                                 isMono: stock.monochrome, stock: stock))
        }

        // 3) Fotufilm 47 silver stocks (developed by the matching darkroom
        //    stock; see FotufilmCatalog).
        for stock in FotufilmCatalog.stocks {
            let mapped = films.first { $0.id == stock.spkStock }
            list.append(LookItem(id: "fotufilm:\(stock.id)", engine: .fotufilm,
                                 nativeID: stock.id, name: stock.name,
                                 brand: stock.brand, subtitle: stock.subtitle,
                                 category: stock.category, accentHex: stock.accentHex,
                                 shortTag: stock.shortTag, isMono: stock.isMono,
                                 stock: mapped))
        }

        // 4) Custom LUT styles.
        for style in StyleLUTLibrary.shared.styles {
            list.append(LookItem(id: "lut:\(style.id)", engine: .style,
                                 nativeID: style.id, name: style.name,
                                 brand: style.brand, subtitle: style.subtitle,
                                 category: Self.styleCategory(style.category),
                                 accentHex: style.accentHex, shortTag: style.shortTag,
                                 isMono: false, stock: nil))
        }

        items = list
        byID = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
        recommendedIDs = Self.defaultRecommended.filter { byID[$0] != nil }
        if recommendedIDs.isEmpty { recommendedIDs = list.prefix(18).map(\.id) }
        isBuilt = true
    }

    var selectedLookID: String? {
        get { UserDefaults.standard.string(forKey: Self.selectedKey) }
        set {
            if let newValue {
                UserDefaults.standard.set(newValue, forKey: Self.selectedKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.selectedKey)
            }
        }
    }

    func item(_ id: String) -> LookItem? { byID[id] }

    func toggleFavorite(_ id: String) {
        if favorites.contains(id) {
            favorites.remove(id)
        } else {
            favorites.insert(id)
        }
        UserDefaults.standard.set(Array(favorites), forKey: Self.favKey)
    }

    func noteUsed(_ id: String) {
        recents.removeAll { $0 == id }
        recents.insert(id, at: 0)
        if recents.count > 16 { recents = Array(recents.prefix(16)) }
        UserDefaults.standard.set(recents, forKey: Self.recentKey)
    }

    /// Items after category, engine, favourites and text filters.
    func filtered(category: LookCategory, engine: LookEngine?,
                  query: String, favoritesOnly: Bool) -> [LookItem] {
        var list: [LookItem]
        if category == .recommended {
            list = recommendedIDs.compactMap { byID[$0] }
        } else if category == .all {
            list = items
        } else {
            list = items.filter { $0.category == category }
        }
        if let engine {
            list = list.filter { $0.engine == engine }
        }
        if favoritesOnly {
            list = list.filter { favorites.contains($0.id) }
        }
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if !q.isEmpty {
            list = list.filter {
                $0.name.lowercased().contains(q)
                    || $0.brand.lowercased().contains(q)
                    || $0.subtitle.lowercased().contains(q)
                    || $0.shortTag.lowercased().contains(q)
                    || $0.nativeID.lowercased().contains(q)
            }
        }
        return list
    }

    // MARK: - derivation helpers

    private static let defaultRecommended: [String] = [
        "drt:original_direct",
        "spk:cinestill_800t",
        "spk:fujifilm_c200",
        "lut:sfl_agfa_vista_100",
        "lut:sfl_fuji_natura_1600",
        "lut:sfl_fuji_fp100c",
        "lut:sfl_portra800_duraflex",
        "lut:sfl_vision3_3513di",
        "lut:sfl_fuji_pro_160s",
        "lut:sfl_eterna_vivid_3523",
        "lut:sfl_ektachrome_radiance",
        "lut:sfl_kodak_5277_320t",
        "lut:sfl_kodak_vericolor_iii",
        "spk:kodak_portra_400",
        "spk:kodak_gold_200",
        "spk:kodak_vision3_200t",
        "spk:fujifilm_pro_400h",
        "spk:ilford_hp5_plus_400",
        "drt:gloam_airy_sea",
        "drt:gloam_ivory_milk",
        "drt:fuji_classic_neg",
        "drt:leica_chrome",
    ]

    static func filmBrand(_ stock: Stock) -> String {
        for brand in ["Kodak", "Fujifilm", "Ilford", "CineStill", "Agfa", "Foma",
                      "Lomography", "Polaroid", "Rollei", "Leica"] where stock.name.hasPrefix(brand) {
            return brand
        }
        return String(stock.name.split(separator: " ").first ?? "暗房")
    }

    static func brandHex(_ brand: String) -> String {
        switch brand {
        case "Kodak": return "#E5B84B"
        case "Fujifilm": return "#4CAF7D"
        case "Ilford": return "#9AA0A6"
        case "CineStill": return "#E0663C"
        case "Polaroid": return "#D98CA4"
        default: return "#C9A227"
        }
    }

    static func styleCategory(_ raw: String) -> LookCategory {
        switch raw {
        case "COLOR_NEG": return .colorNeg
        case "INSTANT": return .instant
        case "CINE": return .cine
        case "FUJI_SIM": return .fujiSim
        case "SLIDE": return .slide
        case "RETRO_CAM": return .retroCam
        case "BW": return .bw
        default: return .colorNeg
        }
    }
}

/// Full-screen library sheet: search, categories, engine filter, favourites.
struct LookLibrarySheet: View {
    @ObservedObject var store: LookStore
    let selectedID: String
    let onSelect: (LookItem) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var category: LookCategory = .recommended
    @State private var engine: LookEngine?
    @State private var query = ""
    @State private var favoritesOnly = false

    private let amber = Color(red: 0.84, green: 0.66, blue: 0.33)

    private var visible: [LookItem] {
        store.filtered(category: category, engine: engine,
                       query: query, favoritesOnly: favoritesOnly)
    }

    var body: some View {
        ZStack {
            Color(red: 0.05, green: 0.05, blue: 0.06).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 10) {
                header
                searchField
                categoryRow
                filterRow
                if visible.isEmpty {
                    Spacer()
                    Text("没有匹配的胶卷或风格")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.55))
                        .frame(maxWidth: .infinity)
                    Spacer()
                } else {
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(visible) { item in
                                row(item)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 28)
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("LOOK LIBRARY")
                    .font(.system(size: 9, weight: .bold))
                    .tracking(1.6)
                    .foregroundStyle(amber.opacity(0.85))
                Text("胶卷与直出库 · \(store.items.count) 款")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(.white.opacity(0.95))
            }
            Spacer()
            Button("完成") { dismiss() }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .frame(height: 34)
                .background(Color.white.opacity(0.08), in: Capsule())
                .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.55))
            TextField("搜索胶卷 / 直出 / LUT", text: $query)
                .font(.system(size: 13))
                .foregroundStyle(.white)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.45))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 16)
    }

    private var categoryRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(LookCategory.allCases) { item in
                    Button {
                        category = item
                    } label: {
                        Text(item.rawValue)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(category == item ? Color.black : Color.white.opacity(0.82))
                            .padding(.horizontal, 12)
                            .frame(height: 30)
                            .background(category == item ? amber : Color.white.opacity(0.08), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private var filterRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                enginePill(title: "全部引擎", value: nil)
                ForEach(LookEngine.allCases) { value in
                    enginePill(title: value.badge, value: value)
                }
                Rectangle()
                    .fill(Color.white.opacity(0.16))
                    .frame(width: 1, height: 16)
                    .padding(.horizontal, 2)
                Button {
                    favoritesOnly.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: favoritesOnly ? "star.fill" : "star")
                            .font(.system(size: 10, weight: .semibold))
                        Text("收藏 \(store.favorites.count)")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(favoritesOnly ? Color.black : Color.white.opacity(0.82))
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(favoritesOnly ? amber : Color.white.opacity(0.08), in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
        }
    }

    private func enginePill(title: String, value: LookEngine?) -> some View {
        let active = engine == value
        return Button {
            engine = value
        } label: {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(active ? Color.black : Color.white.opacity(0.82))
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(active ? amber : Color.white.opacity(0.08), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func row(_ item: LookItem) -> some View {
        let selected = item.id == selectedID
        let isFav = store.favorites.contains(item.id)
        let tint = Color(lookHex: item.accentHex) ?? amber
        return Button {
            onSelect(item)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                tile(item, tint: tint)
                    .frame(width: 46, height: 46)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(item.name)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.95))
                            .lineLimit(1)
                        Text(item.engine.badge)
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(selected ? Color.black : tint.opacity(0.95))
                            .padding(.horizontal, 5)
                            .frame(height: 14)
                            .background(selected ? amber : tint.opacity(0.16), in: Capsule())
                    }
                    Text(item.subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                    Text("\(item.brand) · \(item.category.rawValue)")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.white.opacity(0.38))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: isFav ? "star.fill" : "star")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(isFav ? amber : Color.white.opacity(0.35))
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
                    .onTapGesture { store.toggleFavorite(item.id) }
                    .accessibilityLabel(isFav ? "取消收藏" : "收藏")
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(amber)
                }
            }
            .padding(10)
            .background(selected ? amber.opacity(0.14) : Color.white.opacity(0.05),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(selected ? amber.opacity(0.6) : Color.white.opacity(0.08), lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.name)
    }

    @ViewBuilder
    private func tile(_ item: LookItem, tint: Color) -> some View {
        if let stock = item.stock {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.white.opacity(0.07))
                StockArtwork(stock: stock)
                    .frame(width: 26, height: 34)
            }
        } else {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(tint.opacity(0.30))
                .overlay {
                    Text(item.shortTag)
                        .font(.system(size: 10, weight: .heavy))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(1)
                        .minimumScaleFactor(0.55)
                        .padding(.horizontal, 3)
                }
        }
    }
}

extension Color {
    /// "#RRGGBB" / "RRGGBB" → Color.
    init?(lookHex hex: String) {
        var value = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("#") { value.removeFirst() }
        guard value.count == 6, let raw = UInt32(value, radix: 16) else { return nil }
        self.init(red: Double((raw >> 16) & 0xFF) / 255.0,
                  green: Double((raw >> 8) & 0xFF) / 255.0,
                  blue: Double(raw & 0xFF) / 255.0)
    }
}
