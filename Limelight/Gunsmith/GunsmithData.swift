//
//  GunsmithData.swift
//  Exfil
//
//  Weapon and part data for the gun builder, loaded from the community
//  tarkov.dev API (https://tarkov.dev) and cached on the device so the
//  builder still works offline or when the API is down.
//

import Foundation

// MARK: - Models

struct GSSlot: Codable, Hashable, Identifiable {
    let id: String
    let name: String
    let nameId: String?
    let required: Bool
    let allowed: [String]          // item ids that fit this slot
}

/// A factory build of a weapon, with a picture of it fully assembled
struct GSPreset: Codable, Hashable, Identifiable {
    let id: String
    let name: String
    let imageLink: String?      // ~512 px
    let zoomImageLink: String?  // high resolution, for zooming
    let parts: [String]         // every attached part (no ammo, no receiver)
}

struct GSItem: Codable, Hashable, Identifiable {
    enum Kind: String, Codable { case gun, mod }

    let id: String
    let kind: Kind
    let name: String
    let shortName: String
    let weight: Double             // kg
    let iconLink: String?
    let imageLink: String?         // inventory grid picture
    let largeImageLink: String?    // ~512 px picture
    let zoomImageLink: String?     // high resolution, for zooming
    let price: Int?                // average flea price, else trader/base price
    let conflicts: [String]
    let categories: [String]
    let slots: [GSSlot]

    // Mod stats
    let ergonomics: Double         // flat ergonomics change (mods) or base ergonomics (guns)
    let recoilModifier: Double     // fraction, e.g. -0.05 = 5% less recoil
    let accuracyModifier: Double   // fraction

    // Gun stats
    let caliber: String?
    let recoilVertical: Double?
    let recoilHorizontal: Double?
    let fireRate: Int?
    let defaultParts: [String]?    // parts in the factory preset
    let presets: [GSPreset]?       // every factory build of this gun

    var isGun: Bool { kind == .gun }

    /// The most specific category, for grouping ("Assault rifle", "Handguard", ...)
    var category: String {
        let skip: Set<String> = ["Item", "Compound item", "Weapon", "Weapon mod", "Functional mod",
                                 "Gear mod", "Master mod", "Essential mod", "Mods"]
        return categories.first { !skip.contains($0) } ?? categories.first ?? "Other"
    }
}

struct GSCatalog: Codable {
    let fetched: Date
    let items: [String: GSItem]

    var guns: [GSItem] { items.values.filter(\.isGun).sorted { $0.name < $1.name } }
}

// MARK: - Loading

@MainActor
final class GunsmithStore: ObservableObject {
    static let shared = GunsmithStore()

    enum State: Equatable { case idle, loading, ready, failed(String) }

    @Published private(set) var catalog: GSCatalog?
    @Published private(set) var state: State = .idle

    private var cacheURL: URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("exfil-gunsmith-catalog-v2.json")
    }

    func item(_ id: String) -> GSItem? { catalog?.items[id] }

    /// Use the cached catalog right away, then refresh it if it's more than a day old.
    func load(force: Bool = false) async {
        if catalog == nil, let data = try? Data(contentsOf: cacheURL),
           let cached = try? JSONDecoder().decode(GSCatalog.self, from: data) {
            catalog = cached
            state = .ready
        }
        if !force, let c = catalog, Date().timeIntervalSince(c.fetched) < 24 * 3600 {
            return
        }
        if catalog == nil { state = .loading }
        do {
            let fresh = try await fetch()
            catalog = fresh
            state = .ready
            if let data = try? JSONEncoder().encode(fresh) {
                try? data.write(to: cacheURL, options: .atomic)
            }
        } catch {
            if catalog == nil {
                state = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: Data files
    //
    // tarkov.dev publishes its whole item database as JSON files (the same
    // files its website uses). They keep working when its GraphQL API is down.

    enum FetchError: LocalizedError {
        case badData(String)
        var errorDescription: String? {
            switch self { case .badData(let m): return "tarkov.dev: \(m)" }
        }
    }

    private static let itemsURL = URL(string: "https://json.tarkov.dev/regular/items")!
    private static let namesURL = URL(string: "https://json.tarkov.dev/regular/items_en")!

    private func download(_ url: URL) async throws -> [String: Any] {
        var request = URLRequest(url: url, timeoutInterval: 120)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw FetchError.badData("HTTP \(http.statusCode)")
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = json["data"] as? [String: Any] else {
            throw FetchError.badData("unexpected format")
        }
        return payload
    }

    private func fetch() async throws -> GSCatalog {
        async let itemsPayload = download(Self.itemsURL)
        async let namesPayload = download(Self.namesURL)
        let (payload, names) = try await (itemsPayload, namesPayload)
        // Parse off the main thread; the item file is ~17 MB
        return try await Task.detached(priority: .userInitiated) {
            try Self.parse(payload, names: names)
        }.value
    }

    private nonisolated static func parse(_ payload: [String: Any], names: [String: Any]) throws -> GSCatalog {
        guard let raw = payload["items"] as? [String: [String: Any]] else {
            throw FetchError.badData("no items")
        }
        let categories = payload["itemCategories"] as? [String: [String: Any]] ?? [:]
        func text(_ key: Any?) -> String? {
            guard let key = key as? String else { return nil }
            return names[key] as? String ?? key
        }
        func num(_ v: Any?) -> Double { (v as? NSNumber)?.doubleValue ?? 0 }

        let gunType = "ItemPropertiesWeapon"
        let modTypes: Set<String> = ["ItemPropertiesWeaponMod", "ItemPropertiesBarrel",
                                     "ItemPropertiesMagazine", "ItemPropertiesScope"]

        var items: [String: GSItem] = [:]
        for (id, item) in raw {
            guard let props = item["properties"] as? [String: Any],
                  let type = props["propertiesType"] as? String,
                  type == gunType || modTypes.contains(type) else { continue }
            let isGun = type == gunType

            let slots: [GSSlot] = (props["slots"] as? [[String: Any]] ?? []).compactMap { slot in
                guard let slotId = slot["id"] as? String else { return nil }
                let nameId = slot["nameId"] as? String
                let filters = slot["filters"] as? [String: Any]
                return GSSlot(id: slotId,
                              name: Self.slotName(text(slot["name"]), nameId: nameId),
                              nameId: nameId,
                              required: slot["required"] as? Bool ?? false,
                              allowed: filters?["allowedItems"] as? [String] ?? [])
            }

            func presetParts(_ presetId: String) -> [String]? {
                guard let contents = raw[presetId]?["containsItems"] as? [[String: Any]] else { return nil }
                return contents.compactMap { $0["item"] as? String }.filter { part in
                    part != id && ((raw[part]?["properties"] as? [String: Any])?["propertiesType"] as? String) != "ItemPropertiesAmmo"
                }
            }
            var defaultParts: [String]? = nil
            var presets: [GSPreset]? = nil
            if isGun {
                if let presetId = props["defaultPreset"] as? String { defaultParts = presetParts(presetId) }
                presets = (props["presets"] as? [String] ?? []).compactMap { presetId in
                    guard let preset = raw[presetId], let parts = presetParts(presetId) else { return nil }
                    return GSPreset(id: presetId,
                                    name: text(preset["name"]) ?? presetId,
                                    imageLink: preset["image512pxLink"] as? String,
                                    zoomImageLink: preset["image8xLink"] as? String,
                                    parts: parts)
                }
            }

            let categoryNames = (item["categories"] as? [String] ?? []).compactMap { categoryId in
                text(categories[categoryId]?["name"])
            }
            let avg = Int(num(item["avg24hPrice"]))
            let base = Int(num(item["basePrice"]))

            items[id] = GSItem(
                id: id,
                kind: isGun ? .gun : .mod,
                name: text(item["name"]) ?? id,
                shortName: text(item["shortName"]) ?? text(item["name"]) ?? id,
                weight: num(item["weight"]),
                iconLink: item["iconLink"] as? String,
                imageLink: item["gridImageLink"] as? String,
                largeImageLink: item["image512pxLink"] as? String,
                zoomImageLink: item["image8xLink"] as? String,
                price: avg > 0 ? avg : (base > 0 ? base : nil),
                conflicts: item["conflictingItems"] as? [String] ?? [],
                categories: categoryNames,
                slots: slots,
                ergonomics: num(props["ergonomics"]),
                recoilModifier: fraction(num(props["recoilModifier"])),
                accuracyModifier: fraction(num(props["accuracyModifier"])),
                caliber: (props["caliber"] as? String).map(prettyCaliber),
                recoilVertical: isGun ? num(props["recoilVertical"]) : nil,
                recoilHorizontal: isGun ? num(props["recoilHorizontal"]) : nil,
                fireRate: isGun ? Int(num(props["fireRate"])) : nil,
                defaultParts: defaultParts,
                presets: presets)
        }
        if !items.values.contains(where: \.isGun) {
            throw FetchError.badData("no weapons in the data")
        }
        return GSCatalog(fetched: Date(), items: items)
    }

    /// "MOD_PISTOL_GRIP" / "mod_mount_001" -> "Pistol grip" / "Mount"
    private nonisolated static func slotName(_ translated: String?, nameId: String?) -> String {
        if let t = translated, !t.hasPrefix("MOD_"), !t.isEmpty {
            return t.prefix(1).uppercased() + t.dropFirst().lowercased()
        }
        var s = (nameId ?? translated ?? "Slot").lowercased()
        if s.hasPrefix("mod_") { s.removeFirst(4) }
        s = s.split(separator: "_").filter { Int($0) == nil }.joined(separator: " ")
        return s.prefix(1).uppercased() + s.dropFirst()
    }

    /// tarkov.dev reports modifiers as fractions (-0.05); guard against percents (-5)
    private nonisolated static func fraction(_ v: Double) -> Double { abs(v) > 1.5 ? v / 100 : v }

    private nonisolated static func prettyCaliber(_ raw: String) -> String {
        // "Caliber556x45NATO" -> "5.56x45 NATO"
        var s = raw.replacingOccurrences(of: "Caliber", with: "")
        let table = ["556x45NATO": "5.56x45 NATO", "545x39": "5.45x39", "762x39": "7.62x39",
                     "762x51": "7.62x51", "762x54R": "7.62x54R", "9x19PARA": "9x19", "9x39": "9x39",
                     "366TKM": ".366 TKM", "127x55": "12.7x55", "1143x23ACP": ".45 ACP",
                     "46x30": "4.6x30", "57x28": "5.7x28", "762x25TT": "7.62x25 TT", "9x18PM": "9x18 PM",
                     "9x21": "9x21", "12g": "12 gauge", "20g": "20 gauge", "23x75": "23x75",
                     "86x70": ".338 Lapua", "762x35": ".300 BLK", "68x51": "6.8x51", "93x64": "9.3x64",
                     "40x46": "40mm", "26x75": "26x75", "9x33R": ".357 Magnum", "40mmRU": "40mm RU"]
        if let pretty = table[s] { return pretty }
        s = s.replacingOccurrences(of: "NATO", with: " NATO")
        return s
    }
}
