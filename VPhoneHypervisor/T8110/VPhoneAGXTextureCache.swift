import Metal

/// Per renderer, confined to its serial submission path. A render works
/// on a copy so pending GPU conversions are only visible to later command
/// buffers after a successful completion.
struct VPhoneAGXTextureCache {
    private struct Entry {
        let snapshot: VPhoneAGXTexture
        let texture: MTLTexture
        let cost: Int
    }

    private let budget: Int
    private var entries: [Entry] = []
    private(set) var cost = 0
    private(set) var hits = 0
    private(set) var uploads = 0

    init(budget: Int = VPhoneDeviceRAM.transferLimit) {
        self.budget = budget
    }

    mutating func resolve(_ snapshot: VPhoneAGXTexture, upload: () throws -> MTLTexture) rethrows -> MTLTexture {
        let previous = entries.firstIndex { $0.snapshot.surface.address == snapshot.surface.address }
        if let index = previous {
            let entry = entries[index]
            // Cache raw storage. The draw engine binds a channel view
            // after lookup, so two draws can select different channels.
            if entry.snapshot.surface == snapshot.surface, entry.snapshot.tile == snapshot.tile,
               entry.snapshot.pixels == snapshot.pixels {
                hits += 1
                entries.remove(at: index)
                entries.append(entry)
                return entry.texture
            }
        }
        let texture = try upload()
        uploads += 1
        if let index = previous {
            cost -= entries.remove(at: index).cost
        }
        let size = texture.allocatedSize + snapshot.pixels.count
        guard size <= budget else { return texture }
        while entries.count >= 32 || cost > budget - size {
            cost -= entries.removeFirst().cost
        }
        entries.append(Entry(snapshot: snapshot, texture: texture, cost: size))
        cost += size
        return texture
    }
}
