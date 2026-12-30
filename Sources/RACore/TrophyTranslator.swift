import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Puts trophy text into English with Google Translate's public endpoint (no key, unofficial).
/// Only trophy and game titles and descriptions are sent. Results are kept on disk, so each text goes out once.
actor TrophyTranslator {
    typealias Send = @Sendable (URLRequest) async throws -> Data

    static let shared = TrophyTranslator(
        file: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("SteamRetroAchievements/trophy-translations.json"),
        send: { request in
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            return data
        })

    private let file: URL?
    private let send: Send
    private var cache: [String: String]
    private var retryAt = Date.distantPast

    init(file: URL?, send: @escaping Send) {
        self.file = file
        self.send = send
        cache = file.flatMap { try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: $0)) } ?? [:]
    }

    func translate(_ panel: PanelPayload) async -> PanelPayload {
        guard panel.state == "matched" else { return panel }
        var texts = [panel.game?.title ?? ""]
        for row in panel.achievements {
            // A masked hidden trophy has its real text in the secret fields.
            texts += row.secretTitle == nil ? [row.title, row.description] : [row.secretTitle ?? "", row.secretDescription ?? ""]
        }
        await fetch(texts)

        var out = panel
        let table = cache
        let english = { (s: String) -> String in table[TrophyTranslator.oneLine(s)] ?? s }
        if let title = out.game?.title { out.game?.title = english(title) }
        for i in out.achievements.indices {
            if out.achievements[i].secretTitle == nil {
                out.achievements[i].title = english(out.achievements[i].title)
                out.achievements[i].description = english(out.achievements[i].description)
            } else {
                out.achievements[i].secretTitle = out.achievements[i].secretTitle.map(english)
                out.achievements[i].secretDescription = out.achievements[i].secretDescription.map(english)
            }
        }
        return out
    }

    private func fetch(_ texts: [String]) async {
        var seen = Set<String>()
        let wanted = texts.map(Self.oneLine).filter { !$0.isEmpty && cache[$0] == nil && seen.insert($0).inserted }
        guard !wanted.isEmpty, Date() >= retryAt else { return }
        // A few lines per request, one text per line.
        var batches: [[String]] = [[]], length = 0
        for text in wanted {
            if length + text.count > 1000, !batches[batches.count - 1].isEmpty { batches.append([]); length = 0 }
            batches[batches.count - 1].append(text)
            length += text.count
        }
        do {
            for batch in batches {
                let lines = try await request(batch.joined(separator: "\n"))
                if lines.count == batch.count {
                    for (from, to) in zip(batch, lines) { cache[from] = to }
                } else {
                    // The lines didn't come back one for one: ask for each by itself.
                    for text in batch { cache[text] = try await request(text).joined(separator: " ") }
                }
            }
        } catch {
            retryAt = Date().addingTimeInterval(60)  // offline or refused: show the original for now
        }
        if let file {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONEncoder().encode(cache).write(to: file, options: .atomic)
        }
    }

    private func request(_ text: String) async throws -> [String] {
        var request = URLRequest(url: URL(string: "https://translate.googleapis.com/translate_a/single?client=gtx&sl=auto&tl=en&dt=t")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/x-www-form-urlencoded;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        request.httpBody = Data(("q=" + (text.addingPercentEncoding(withAllowedCharacters: safe) ?? "")).utf8)
        // [[["translated", "original", ...], ...], null, "ja", ...]
        guard let root = try JSONSerialization.jsonObject(with: try await send(request)) as? [Any],
              let parts = root.first as? [[Any]] else { throw URLError(.cannotParseResponse) }
        return parts.compactMap { $0.first as? String }.joined()
            .split(separator: "\n", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
    }

    static func oneLine(_ s: String) -> String {
        s.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }
}
