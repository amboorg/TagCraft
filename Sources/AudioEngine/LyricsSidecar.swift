import Foundation

/// `<track>.lrc` next to the audio file
public enum LyricsSidecar {
    public enum Outcome: Equatable, Sendable {
        case saved
        case skipped
    }

    public static func url(for audioURL: URL) -> URL {
        audioURL.deletingPathExtension().appendingPathExtension("lrc")
    }

    public static func exists(for audioURL: URL) -> Bool {
        FileManager.default.fileExists(atPath: url(for: audioURL).path)
    }

    /// UTF-8 without a byte order mark. An existing file is only replaced with `overwrite`.
    public static func write(_ lyrics: String, for audioURL: URL, overwrite: Bool) throws -> Outcome {
        guard let text = LRC.normalized(lyrics) else { return .skipped }
        let target = url(for: audioURL)
        let data = Data((text + "\n").utf8)
        if overwrite {
            try AtomicFileWriter.write(data, to: target)
            return .saved
        }
        return try AtomicFileWriter.writeNew(data, to: target) ? .saved : .skipped
    }
}
