import AVFoundation
import Foundation

public enum AudioTagError: LocalizedError {
    case unsupportedFormat(String)
    case invalidFileFormat(String)
    case corruptedFile(String)
    case writeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let ext):
            return String(localized: "Format .\(ext) is not supported", comment: "Error message when audio file format is unsupported")
        case .invalidFileFormat(let msg): return msg
        case .corruptedFile(let msg): return msg
        case .writeFailed(let msg):
            return String(localized: "Save failed: \(msg)", comment: "Error message when writing tags to disk fails")
        }
    }
}

public enum AtomicFileWriter {
    public static func write(_ data: Data, to destinationURL: URL) throws {
        let fm = FileManager.default
        let dir = destinationURL.deletingLastPathComponent()
        let tempURL = dir.appendingPathComponent(".tagcraft-\(UUID().uuidString).tmp")

        do {
            try data.write(to: tempURL, options: .withoutOverwriting)
            // Otherwise a power loss right after the replacement could leave an empty file
            try syncToDisk(tempURL)
            _ = try fm.replaceItemAt(destinationURL, withItemAt: tempURL)
        } catch {
            try? fm.removeItem(at: tempURL)
            throw AudioTagError.writeFailed(error.localizedDescription)
        }
    }

    /// Like `write`, but never replaces a file: returns false when one exists, even if it appeared just now
    public static func writeNew(_ data: Data, to destinationURL: URL) throws -> Bool {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: destinationURL.path) else { return false }
        let dir = destinationURL.deletingLastPathComponent()
        let tempURL = dir.appendingPathComponent(".tagcraft-\(UUID().uuidString).tmp")
        do {
            try data.write(to: tempURL, options: .withoutOverwriting)
            try syncToDisk(tempURL)
            try fm.moveItem(at: tempURL, to: destinationURL)
            return true
        } catch {
            try? fm.removeItem(at: tempURL)
            if (error as? CocoaError)?.code == .fileWriteFileExists { return false }
            throw AudioTagError.writeFailed(error.localizedDescription)
        }
    }

    public static func syncToDisk(_ url: URL) throws {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        // Network and FAT volumes may not support F_FULLFSYNC
        if fcntl(fd, F_FULLFSYNC) != 0 && fsync(fd) != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    /// Removes a temporary file left behind by a crash or power loss. Fresh ones may belong to a running save.
    public static func removeStaleTempFile(at url: URL, now: Date = Date()) {
        // ".tagcraft-<uuid>.tmp"; versions up to 1.4.1 used ".<file>.tagcraft-<8 digits>.tmp"
        let name = url.lastPathComponent
        guard name.hasPrefix("."), name.hasSuffix(".tmp"),
              let marker = name.range(of: ".tagcraft-", options: .backwards)
        else { return }
        let id = name[marker.upperBound...].dropLast(".tmp".count)
        guard id.count == 8 || id.count == 36, id.allSatisfy({ $0.isHexDigit || $0 == "-" }),
              let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
              values.isRegularFile == true, let modified = values.contentModificationDate,
              now.timeIntervalSince(modified) > 24 * 3600
        else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

public enum AudioTagEngine {
    public static func loadTrack(from url: URL) async throws -> AudioTrack {
        guard let format = AudioFormat.from(url: url) else {
            throw AudioTagError.unsupportedFormat(url.pathExtension)
        }

        var metadata: AudioMetadata
        var props = AudioProperties()

        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? NSNumber {
            props.fileSizeBytes = size.int64Value
        }

        switch format {
        case .mp3:
            metadata = try ID3Codec.read(from: url)
        case .flac:
            let (m, flacProps) = try FLACCodec.read(from: url)
            metadata = m
            if let flacProps { props = flacProps }
        case .m4a:
            metadata = try MP4Codec.read(from: url)
        case .wav:
            metadata = try RIFFCodec.readWAV(from: url)
        case .aiff:
            metadata = try RIFFCodec.readAIFF(from: url)
        case .ogg, .opus:
            metadata = try OggCodec.read(from: url)
        }

        // Enrich duration, sample rate, bitrate via AVURLAsset when available
        if props.duration <= 0 || props.bitrateKbps <= 0 {
            let avProps = await readAudioProperties(url: url, fileSize: props.fileSizeBytes)
            if props.duration <= 0 { props.duration = avProps.duration }
            if props.bitrateKbps <= 0 { props.bitrateKbps = avProps.bitrateKbps }
            if props.sampleRateHz <= 0 { props.sampleRateHz = avProps.sampleRateHz }
            if props.channels <= 0 { props.channels = avProps.channels }
        }

        return AudioTrack(url: url, format: format, properties: props, metadata: metadata)
    }

    /// Writes only `changedFields`; everything else in the file is preserved as it is
    public static func saveTrack(
        metadata: AudioMetadata,
        changedFields: Set<TagField>,
        format: AudioFormat,
        to url: URL
    ) throws {
        guard !changedFields.isEmpty else { return }
        switch format {
        case .mp3:
            try ID3Codec.writeMP3(metadata: metadata, changedFields: changedFields, to: url)
        case .flac:
            try FLACCodec.write(metadata: metadata, changedFields: changedFields, to: url)
        case .m4a:
            try MP4Codec.write(metadata: metadata, changedFields: changedFields, to: url)
        case .wav:
            try RIFFCodec.writeWAV(metadata: metadata, changedFields: changedFields, to: url)
        case .aiff:
            try RIFFCodec.writeAIFF(metadata: metadata, changedFields: changedFields, to: url)
        case .ogg, .opus:
            try OggCodec.write(metadata: metadata, changedFields: changedFields, to: url)
        }
    }

    private static func readAudioProperties(url: URL, fileSize: Int64) async -> AudioProperties {
        var props = AudioProperties()
        props.fileSizeBytes = fileSize

        let asset = AVURLAsset(url: url)
        if let durationCM = try? await asset.load(.duration) {
            let secs = CMTimeGetSeconds(durationCM)
            if secs.isFinite && secs > 0 {
                props.duration = secs
            }
        }

        if let tracks = try? await asset.loadTracks(withMediaType: .audio),
           let audioTrack = tracks.first {
            if let rate = try? await audioTrack.load(.estimatedDataRate), rate > 0 {
                props.bitrateKbps = Int((rate / 1000.0).rounded())
            }
            if let descs = try? await audioTrack.load(.formatDescriptions),
               let firstDesc = descs.first {
                let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(firstDesc)?.pointee
                if let asbd {
                    props.sampleRateHz = Int(asbd.mSampleRate)
                    props.channels = Int(asbd.mChannelsPerFrame)
                }
            }
        }

        if props.bitrateKbps <= 0 && props.duration > 0 && fileSize > 0 {
            props.bitrateKbps = Int((Double(fileSize) * 8.0 / props.duration) / 1000.0)
        }

        return props
    }
}
