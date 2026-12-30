import Foundation

extension RPCS3Trophies {
    /// A game often carries its own English text beside the language RPCS3 installed: better than machine translation.
    func official(_ panel: PanelPayload) -> PanelPayload {
        var english: [String: (name: String, detail: String)] = [:]
        for (id, path) in game.sets {
            guard let archive = PS3File.read(path, limit: 64 << 20).flatMap(PS3File.Archive.init),
                  let metadata = ["TROP_01.SFM", "TROP_18.SFM"].lazy.compactMap({ archive[$0].flatMap(TrophyMetadata.parse) }).first else { continue }
            for entry in metadata.entries { english["rpcs3:\(id):\(entry.id)"] = (entry.name, entry.detail) }
        }
        let foreign = { (s: String) in s.unicodeScalars.contains { !$0.isASCII && $0.properties.isAlphabetic } }
        var out = panel
        if out.state == "noSet", game.sets.isEmpty { out.message = "This PS3 game has no achievements." }
        for i in out.achievements.indices {
            let row = out.achievements[i]
            guard let key = row.localID, let text = english[key] else { continue }
            if row.secretTitle != nil {
                if foreign((row.secretTitle ?? "") + (row.secretDescription ?? "")) {
                    out.achievements[i].secretTitle = text.name
                    out.achievements[i].secretDescription = text.detail
                }
            } else if foreign(row.title + row.description) {
                out.achievements[i].title = text.name
                out.achievements[i].description = text.detail
            }
        }
        return out
    }
}
