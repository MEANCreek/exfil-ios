//
//  GunsmithBuild.swift
//  Exfil
//
//  A weapon build (which part sits in each slot, all the way down the tree)
//  and the stat math, following how Escape from Tarkov combines mod stats:
//    ergonomics = base ergonomics + sum of every part's ergonomics
//    recoil     = base recoil x (1 + sum of every part's recoil modifier)
//    weight     = base weight + sum of every part's weight
//

import Foundation

struct GSBuild: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var weaponId: String
    /// Slot path ("slotA/slotB") -> installed item id
    var parts: [String: String] = [:]
    var modified = Date()
}

struct GSStats: Equatable {
    var ergonomics: Double
    var recoilVertical: Double
    var recoilHorizontal: Double
    var weight: Double
    var accuracy: Double      // summed modifier, negative is better
    var price: Int
}

/// One row of the slot tree
struct GSNode: Identifiable {
    let path: String
    let depth: Int
    let slot: GSSlot
    let item: GSItem?
    var id: String { path }
}

extension GSBuild {
    static func path(_ parent: String, _ slot: GSSlot) -> String {
        parent.isEmpty ? slot.id : parent + "/" + slot.id
    }

    /// Every slot that's reachable with the parts installed now, depth first
    func nodes(in store: GSCatalog) -> [GSNode] {
        guard let gun = store.items[weaponId] else { return [] }
        var out: [GSNode] = []
        func walk(_ item: GSItem, parent: String, depth: Int) {
            for slot in item.slots {
                let p = Self.path(parent, slot)
                let installed = parts[p].flatMap { store.items[$0] }
                out.append(GSNode(path: p, depth: depth, slot: slot, item: installed))
                if let installed { walk(installed, parent: p, depth: depth + 1) }
            }
        }
        walk(gun, parent: "", depth: 0)
        return out
    }

    /// Parts that are actually attached (ignores leftovers under removed parts)
    func installed(in store: GSCatalog) -> [GSItem] {
        nodes(in: store).compactMap(\.item)
    }

    func stats(in store: GSCatalog) -> GSStats? {
        guard let gun = store.items[weaponId] else { return nil }
        let mods = installed(in: store)
        let recoilScale = 1 + mods.reduce(0) { $0 + $1.recoilModifier }
        return GSStats(
            ergonomics: gun.ergonomics + mods.reduce(0) { $0 + $1.ergonomics },
            recoilVertical: (gun.recoilVertical ?? 0) * recoilScale,
            recoilHorizontal: (gun.recoilHorizontal ?? 0) * recoilScale,
            weight: gun.weight + mods.reduce(0) { $0 + $1.weight },
            accuracy: mods.reduce(0) { $0 + $1.accuracyModifier },
            price: (gun.price ?? 0) + mods.reduce(0) { $0 + ($1.price ?? 0) })
    }

    /// The factory preset this build is identical to, if any (for its assembled picture)
    func matchingPreset(in store: GSCatalog) -> GSPreset? {
        guard let gun = store.items[weaponId], let presets = gun.presets else { return nil }
        let mine = installed(in: store).map(\.id).sorted()
        return presets.first { $0.parts.sorted() == mine }
    }

    /// Installed parts that block `candidate` (checked both ways, like the game does)
    func conflicts(for candidate: GSItem, replacing path: String, in store: GSCatalog) -> [GSItem] {
        let others = nodes(in: store)
            .filter { $0.path != path && !$0.path.hasPrefix(path + "/") }
            .compactMap(\.item)
        return others.filter { candidate.conflicts.contains($0.id) || $0.conflicts.contains(candidate.id) }
    }

    /// Put `item` in the slot at `path` (nil empties it), dropping anything that hung off the old part
    mutating func set(_ item: GSItem?, at path: String) {
        for key in parts.keys where key == path || key.hasPrefix(path + "/") {
            parts.removeValue(forKey: key)
        }
        if let item { parts[path] = item.id }
        modified = Date()
    }

    /// The factory preset, rebuilt into the slot tree
    static func factory(_ gun: GSItem, in store: GSCatalog) -> GSBuild {
        var build = GSBuild(name: gun.shortName, weaponId: gun.id)
        var remaining = gun.defaultParts ?? []
        func fill(_ item: GSItem, parent: String) {
            for slot in item.slots {
                guard let idx = remaining.firstIndex(where: { slot.allowed.contains($0) }),
                      let part = store.items[remaining[idx]] else { continue }
                remaining.remove(at: idx)
                let p = path(parent, slot)
                build.parts[p] = part.id
                fill(part, parent: p)
            }
        }
        fill(gun, parent: "")
        return build
    }
}

// MARK: - Saved builds

@MainActor
final class GunsmithBuilds: ObservableObject {
    static let shared = GunsmithBuilds()
    @Published private(set) var saved: [GSBuild] = []

    private var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("exfil-builds.json")
    }

    init() {
        if let data = try? Data(contentsOf: fileURL),
           let builds = try? JSONDecoder().decode([GSBuild].self, from: data) {
            saved = builds
        }
    }

    func save(_ build: GSBuild) {
        var b = build
        b.modified = Date()
        if let i = saved.firstIndex(where: { $0.id == b.id }) { saved[i] = b } else { saved.insert(b, at: 0) }
        persist()
    }

    func delete(_ build: GSBuild) {
        saved.removeAll { $0.id == build.id }
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(saved) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
