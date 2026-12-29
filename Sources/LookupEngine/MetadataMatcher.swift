import Foundation

public enum MetadataMatcher {
    private static let undesirableKeywords: [String] = [
        "karaoke", "tribute", "ringtone", "8-bit", "lullaby", "made famous by",
        "originally performed by", "instrumental version", "cover version", "piano version",
        "workout", "top 100", "hits 20", "best of 20", "summer hits", "party hits",
        "greatest hits", "compilation", "now that's what i call", "club hits", "mega mix",
        "tik tok", "tiktok", "sped up", "slowed + reverb"
    ]

    /// Normalizes Latin & Cyrillic text for fuzzy matching
    public static func normalize(_ input: String) -> String {
        var s = input.lowercased()
            .replacingOccurrences(of: "ё", with: "е")
            .folding(options: [.diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))

        // Remove parenthetical suffixes like (feat. ...), [Remastered], etc. for base comparison
        s = s.replacingOccurrences(of: #"[\(\[].*?[\)\]]"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\b(?:feat|ft|featuring|prod|with)\.?\b.*"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"[^\p{L}\p{N}\s]"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Extracts canonical volume/disc tokens (e.g. "vol:75", "disc:2") so archival/live series
    /// and multi-disc releases never collapse into other volumes or studio albums.
    public static func extractVolumeDiscTokens(_ input: String) -> [String] {
        let lower = input.lowercased()
        var tokens = Set<String>()

        if let volRegex = try? NSRegularExpression(pattern: #"\bvol(?:ume)?\.?\s*0*(\d{1,4})\b"#, options: []) {
            let ns = lower as NSString
            for m in volRegex.matches(in: lower, range: NSRange(location: 0, length: ns.length)) {
                if m.numberOfRanges > 1 {
                    let num = ns.substring(with: m.range(at: 1))
                    if let n = Int(num) { tokens.insert("vol:\(n)") }
                }
            }
        }

        if let discRegex = try? NSRegularExpression(pattern: #"\b(?:disc|disk|cd)\s*0*(\d{1,3})\b"#, options: []) {
            let ns = lower as NSString
            for m in discRegex.matches(in: lower, range: NSRange(location: 0, length: ns.length)) {
                if m.numberOfRanges > 1 {
                    let num = ns.substring(with: m.range(at: 1))
                    if let n = Int(num) { tokens.insert("disc:\(n)") }
                }
            }
        }

        return tokens.sorted()
    }

    /// Extracts canonical edition markers (Anniversary, Deluxe, Digital Deluxe, Remastered, Expanded, etc.)
    public static func extractEditionMarkers(_ input: String) -> [String] {
        let lower = input.lowercased()
        var markers = Set<String>()

        let patterns: [(String, String)] = [
            ("digital_deluxe", #"\bdigital\s+deluxe\b"#),
            ("super_deluxe", #"\bsuper\s+deluxe\b"#),
            ("deluxe", #"\bdeluxe\b"#),
            ("anniversary", #"\banniversary\b"#),
            ("remastered", #"\bremaster(?:ed)?\b"#),
            ("expanded", #"\bexpanded\b"#),
            ("special_edition", #"\bspecial\s+edition\b"#),
            ("collectors", #"\bcollector'?s?\s+edition\b"#)
        ]

        for (tag, pattern) in patterns {
            if lower.range(of: pattern, options: .regularExpression) != nil {
                markers.insert(tag)
            }
        }
        return markers.sorted()
    }

    /// Edition- and volume-aware canonical album key for consensus grouping and candidate deduplication.
    public static func albumConsensusKey(_ album: String) -> String {
        let base = normalize(album)
        guard !base.isEmpty else { return "" }
        let vols = extractVolumeDiscTokens(album)
        let eds = extractEditionMarkers(album)
        var key = base
        if !vols.isEmpty {
            key += "|v:" + vols.joined(separator: ",")
        }
        if !eds.isEmpty {
            key += "|e:" + eds.joined(separator: ",")
        }
        return key
    }

    /// Returns true if two album titles have compatible volume/disc and edition markers.
    public static func areAlbumEditionsCompatible(_ a: String, _ b: String) -> Bool {
        let va = extractVolumeDiscTokens(a)
        let vb = extractVolumeDiscTokens(b)
        if (!va.isEmpty || !vb.isEmpty) && va != vb {
            return false
        }
        let ea = extractEditionMarkers(a)
        let eb = extractEditionMarkers(b)
        if (!ea.isEmpty || !eb.isEmpty) && ea != eb {
            return false
        }
        return true
    }

    /// Score adjustment rewarding exact volume/disc and edition marker matches and penalizing mismatches.
    public static func albumVersionAdjustment(queryAlbum: String, candidateAlbum: String) -> Double {
        guard !queryAlbum.isEmpty, !candidateAlbum.isEmpty else { return 0.0 }
        var adj = 0.0

        let qVols = extractVolumeDiscTokens(queryAlbum)
        let cVols = extractVolumeDiscTokens(candidateAlbum)
        if !qVols.isEmpty && !cVols.isEmpty {
            adj += (qVols == cVols) ? 0.10 : -0.30
        } else if !qVols.isEmpty && cVols.isEmpty {
            adj -= 0.22
        } else if qVols.isEmpty && !cVols.isEmpty {
            adj -= 0.08
        }

        let qEds = extractEditionMarkers(queryAlbum)
        let cEds = extractEditionMarkers(candidateAlbum)
        if !qEds.isEmpty {
            let overlap = Set(qEds).intersection(cEds).count
            if overlap > 0 {
                let ratio = Double(overlap) / Double(max(qEds.count, cEds.count))
                adj += 0.08 + 0.08 * ratio
            } else {
                adj -= 0.12
            }
        } else if !cEds.isEmpty {
            adj -= 0.03
        }

        return adj
    }

    /// Computes 0.0...1.0 similarity combining token Jaccard + Levenshtein ratio
    public static func stringSimilarity(_ a: String, _ b: String) -> Double {
        let na = normalize(a)
        let nb = normalize(b)
        if na.isEmpty && nb.isEmpty { return 0.0 }
        if na.isEmpty || nb.isEmpty { return 0.0 }
        if na == nb { return 1.0 }

        // Containment check
        if na.contains(nb) || nb.contains(na) {
            let ratio = Double(min(na.count, nb.count)) / Double(max(na.count, nb.count))
            return 0.72 + 0.25 * ratio
        }

        let tokensA = Set(na.split(separator: " ").map(String.init))
        let tokensB = Set(nb.split(separator: " ").map(String.init))
        let intersection = tokensA.intersection(tokensB).count
        let union = tokensA.union(tokensB).count
        let jaccard = union > 0 ? Double(intersection) / Double(union) : 0.0

        let lev = levenshteinRatio(na, nb)
        return max(jaccard * 0.65 + lev * 0.35, lev * 0.9)
    }

    public static func score(
        candidate: SearchCandidate,
        query: ParsedTrackQuery,
        trackDuration: TimeInterval
    ) -> Double {
        let titleSim = stringSimilarity(query.title, candidate.metadata.title)
        let artistSim: Double
        if !query.artist.isEmpty {
            artistSim = stringSimilarity(query.artist, candidate.metadata.artist)
        } else {
            // If artist wasn't known in filename, test if query text contains candidate artist
            let qNorm = normalize(query.title)
            let aNorm = normalize(candidate.metadata.artist)
            artistSim = (!aNorm.isEmpty && qNorm.contains(aNorm)) ? 0.85 : 0.55
        }

        var score: Double
        if !query.artist.isEmpty {
            score = titleSim * 0.46 + artistSim * 0.30
        } else {
            score = titleSim * 0.64 + artistSim * 0.12
        }

        // Duration match bonus / penalty (up to +0.10 / -0.18, rewarding ±5s match)
        if trackDuration > 10, let candDur = candidate.duration, candDur > 10 {
            let diff = abs(trackDuration - candDur)
            if diff <= 2.5 {
                score += 0.10
            } else if diff <= 5.0 {
                score += 0.08
            } else if diff <= 14.0 {
                score += 0.03
            } else if diff > 35.0 {
                score -= 0.18
            } else if diff > 20.0 {
                score -= 0.08
            }
        } else {
            score += 0.04 // neutral when duration unavailable
        }

        // Album hint match boost (existing album tag and/or cleaned parent folder name)
        if !candidate.metadata.album.isEmpty {
            let tagSim = !query.albumHint.isEmpty
                ? stringSimilarity(query.albumHint, candidate.metadata.album)
                : 0.0
            let folderSim = !query.folderAlbumHint.isEmpty
                ? stringSimilarity(query.folderAlbumHint, candidate.metadata.album)
                : 0.0
            let bestAlbumSim = max(tagSim, folderSim)

            let primaryHint = !query.albumHint.isEmpty ? query.albumHint : query.folderAlbumHint
            let versionAdj = albumVersionAdjustment(queryAlbum: primaryHint, candidateAlbum: candidate.metadata.album)

            if versionAdj >= 0.0 {
                if bestAlbumSim >= 0.80 {
                    score += 0.12
                } else if bestAlbumSim >= 0.58 {
                    score += 0.07
                } else if bestAlbumSim >= 0.42 {
                    score += 0.03
                }

                // Synergy when both existing album tag and folder name agree with candidate
                if !query.albumHint.isEmpty && !query.folderAlbumHint.isEmpty && tagSim >= 0.75 && folderSim >= 0.75 {
                    score += 0.02
                }
            }

            score += versionAdj
        }

        // Artwork availability slight tiebreaker
        if candidate.artworkURL != nil {
            score += 0.02
        }

        // Penalize compilations / karaoke / tributes unless the query itself asks for them
        let queryLower = (query.title + " " + query.artist + " " + query.albumHint + " " + query.folderAlbumHint).lowercased()
        let candLower = (candidate.metadata.title + " " + candidate.metadata.album + " " + candidate.metadata.artist).lowercased()

        if candidate.isCompilation && !queryLower.contains("hits") && !queryLower.contains("compilation") {
            score -= 0.10
        }

        for bad in undesirableKeywords {
            if candLower.contains(bad) && !queryLower.contains(bad) {
                score -= 0.22
                break
            }
        }

        // Penalize remix / live / acoustic mismatch if original query doesn't mention it
        let versionTags = ["remix", "live", "acoustic", "instrumental", "acapella", "demo", "radio edit"]
        for tag in versionTags {
            let inQuery = queryLower.contains(tag)
            let inCand = candLower.contains(tag)
            if inCand && !inQuery {
                score -= 0.12
            } else if inQuery && inCand {
                score += 0.06
            }
        }

        return min(max(score, 0.0), 1.0)
    }

    private static func levenshteinRatio(_ s1: String, _ s2: String) -> Double {
        let a = Array(s1)
        let b = Array(s2)
        let n = a.count
        let m = b.count
        if n == 0 || m == 0 { return 0.0 }
        // Guard against huge strings
        if n > 120 || m > 120 { return 0.0 }

        var prev = Array(0...m)
        var curr = [Int](repeating: 0, count: m + 1)

        for i in 1...n {
            curr[0] = i
            for j in 1...m {
                let cost = (a[i - 1] == b[j - 1]) ? 0 : 1
                curr[j] = min(
                    prev[j] + 1,
                    curr[j - 1] + 1,
                    prev[j - 1] + cost
                )
            }
            swap(&prev, &curr)
        }
        let dist = prev[m]
        return 1.0 - (Double(dist) / Double(max(n, m)))
    }
}
