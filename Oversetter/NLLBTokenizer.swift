import Foundation

/// Tokenizer for NLLB-200, skrevet i ren Swift.
///
/// Leser `tokenizer.json` fra Hugging Face (facebook/nllb-200-distilled-600M).
/// NLLB bruker en SentencePiece BPE-modell: hvert ord deles først i enkelttegn,
/// og deretter slås nabobiter sammen i den rekkefølgen `merges` angir.
/// Unigram-formatet støttes også, i tilfelle en annen tokenizer brukes.
final class NLLBTokenizer {
    static let bosId = 0   // <s>
    static let padId = 1   // <pad>
    static let eosId = 2   // </s>
    static let unkId = 3   // <unk>

    private static let space = "\u{2581}" // ▁ (SentencePiece sitt mellomrom)

    private enum Kind { case bpe, unigram }

    private var kind: Kind = .bpe
    private var pieceToId: [String: Int] = [:]
    private var idToPiece: [Int: String] = [:]
    private var specialIds: Set<Int> = []

    // BPE
    private var mergeRanks: [String: Int] = [:]

    // Unigram
    private var scores: [Float] = []
    private var maxPieceLength = 1
    private var minScore: Float = 0

    init(tokenizerURL: URL) throws {
        try autoreleasepool {
            let data = try Data(contentsOf: tokenizerURL)
            guard
                let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                let model = root["model"] as? [String: Any]
            else {
                throw TranslatorError.tokenizer("tokenizer.json is missing \"model\"")
            }

            let type = model["type"] as? String ?? ""
            if type == "BPE", let vocab = model["vocab"] as? [String: Any] {
                kind = .bpe
                pieceToId.reserveCapacity(vocab.count + 256)
                idToPiece.reserveCapacity(vocab.count + 256)
                for (piece, value) in vocab {
                    guard let id = (value as? NSNumber)?.intValue else { continue }
                    pieceToId[piece] = id
                    idToPiece[id] = piece
                }
                let merges = model["merges"] as? [Any] ?? []
                mergeRanks.reserveCapacity(merges.count)
                for (rank, merge) in merges.enumerated() {
                    // Nyere tokenizer.json: ["a", "b"]. Eldre: "a b".
                    let pair: (String, String)?
                    if let array = merge as? [String], array.count == 2 {
                        pair = (array[0], array[1])
                    } else if let string = merge as? String, let split = string.firstIndex(of: " ") {
                        pair = (String(string[..<split]), String(string[string.index(after: split)...]))
                    } else {
                        pair = nil
                    }
                    if let pair {
                        let key = Self.mergeKey(pair.0, pair.1)
                        if mergeRanks[key] == nil { mergeRanks[key] = rank }
                    }
                }
            } else if type == "Unigram", let vocab = model["vocab"] as? [[Any]] {
                kind = .unigram
                scores.reserveCapacity(vocab.count)
                for (id, entry) in vocab.enumerated() {
                    guard entry.count >= 2, let piece = entry[0] as? String else { continue }
                    let score = (entry[1] as? NSNumber)?.floatValue ?? 0
                    scores.append(score)
                    pieceToId[piece] = id
                    idToPiece[id] = piece
                    maxPieceLength = max(maxPieceLength, piece.unicodeScalars.count)
                    minScore = min(minScore, score)
                }
                maxPieceLength = min(maxPieceLength, 32)
            } else {
                throw TranslatorError.tokenizer("tokenizer.json has an unknown format (\"\(type)\")")
            }

            // Spesialtokens og språkkoder (f.eks. "nob_Latn") ligger i added_tokens.
            if let added = root["added_tokens"] as? [[String: Any]] {
                for token in added {
                    guard let id = (token["id"] as? NSNumber)?.intValue,
                          let content = token["content"] as? String else { continue }
                    pieceToId[content] = id
                    idToPiece[id] = content
                    specialIds.insert(id)
                }
            }
        }
        specialIds.formUnion([Self.bosId, Self.padId, Self.eosId, Self.unkId])
    }

    /// Token-id for en språkkode, f.eks. "ben_Beng".
    func languageId(_ code: String) throws -> Int {
        guard let id = pieceToId[code] else {
            throw TranslatorError.tokenizer("Language code \(code) not found in the tokenizer")
        }
        return id
    }

    /// Gjør tekst om til token-id-er (uten språkkode og </s>).
    func encode(_ text: String) -> [Int] {
        // Normalisering omtrent som NLLB: NFKC, ingen innledende mellomrom,
        // og flere mellomrom etter hverandre teller som ett.
        var normalized = text.precomposedStringWithCompatibilityMapping
        while let first = normalized.unicodeScalars.first, CharacterSet.whitespacesAndNewlines.contains(first) {
            normalized.unicodeScalars.removeFirst()
        }
        let words = normalized
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }

        var ids: [Int] = []
        for word in words {
            let piece = Self.space + word
            switch kind {
            case .bpe: ids.append(contentsOf: bpe(piece))
            case .unigram: ids.append(contentsOf: viterbi(piece))
            }
        }
        if let last = normalized.unicodeScalars.last,
           CharacterSet.whitespacesAndNewlines.contains(last),
           let spaceId = pieceToId[Self.space] {
            ids.append(spaceId)
        }
        return ids
    }

    /// Gjør token-id-er om til tekst. Hopper over spesialtokens og språkkoder.
    func decode(_ ids: [Int]) -> String {
        var text = ""
        for id in ids where !specialIds.contains(id) {
            if let piece = idToPiece[id] { text += piece }
        }
        return text
            .replacingOccurrences(of: Self.space, with: " ")
            .trimmingCharacters(in: .whitespaces)
    }

    // MARK: - BPE

    private static func mergeKey(_ a: String, _ b: String) -> String {
        a + "\u{1}" + b
    }

    /// Slår sammen tegn til større biter, alltid det nabopar som har lavest rang først.
    private func bpe(_ word: String) -> [Int] {
        var symbols = word.unicodeScalars.map { String($0) }

        while symbols.count > 1 {
            var bestRank = Int.max
            var bestIndex = -1
            for i in 0..<(symbols.count - 1) {
                if let rank = mergeRanks[Self.mergeKey(symbols[i], symbols[i + 1])], rank < bestRank {
                    bestRank = rank
                    bestIndex = i
                }
            }
            if bestIndex < 0 { break }
            symbols[bestIndex] += symbols[bestIndex + 1]
            symbols.remove(at: bestIndex + 1)
        }

        var ids: [Int] = []
        for symbol in symbols {
            var id = pieceToId[symbol] ?? Self.unkId
            if specialIds.contains(id) { id = Self.unkId }
            // Slå sammen påfølgende <unk> til én, slik Hugging Face gjør.
            if !(id == Self.unkId && ids.last == Self.unkId) {
                ids.append(id)
            }
        }
        return ids
    }

    // MARK: - Unigram

    /// Finner den mest sannsynlige oppdelingen av ett ord (Unigram + Viterbi).
    private func viterbi(_ word: String) -> [Int] {
        let scalars = Array(word.unicodeScalars)
        let n = scalars.count
        guard n > 0 else { return [] }

        let unkPenalty = minScore - 10
        var best = [Float](repeating: -.infinity, count: n + 1)
        var backPointer = [(start: Int, id: Int)](repeating: (0, Self.unkId), count: n + 1)
        best[0] = 0

        for end in 1...n {
            let lowest = max(0, end - maxPieceLength)
            for start in lowest..<end where best[start] > -.infinity {
                var view = String.UnicodeScalarView()
                view.append(contentsOf: scalars[start..<end])
                let piece = String(view)
                if let id = pieceToId[piece], id < scores.count, !specialIds.contains(id) {
                    let candidate = best[start] + scores[id]
                    if candidate > best[end] {
                        best[end] = candidate
                        backPointer[end] = (start, id)
                    }
                }
            }
            if best[end] == -.infinity, best[end - 1] > -.infinity {
                best[end] = best[end - 1] + unkPenalty
                backPointer[end] = (end - 1, Self.unkId)
            }
        }

        var ids: [Int] = []
        var position = n
        while position > 0 {
            let (start, id) = backPointer[position]
            if !(id == Self.unkId && ids.last == Self.unkId) {
                ids.append(id)
            }
            position = start
        }
        return ids.reversed()
    }
}
