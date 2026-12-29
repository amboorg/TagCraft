import AVFoundation
import Foundation

public actor WaveformService {
    public static let shared = WaveformService()

    private struct CacheKey: Hashable, Sendable {
        let path: String
        let mtime: TimeInterval
        let fileSize: Int64
    }

    private var cache: [CacheKey: [Float]] = [:]
    private var insertionOrder: [CacheKey] = []
    private var inFlight: [CacheKey: Task<[Float]?, Never>] = [:]
    private let maxCacheEntries = 160

    public func cachedPeaks(for url: URL) -> [Float]? {
        let key = Self.makeCacheKey(for: url)
        return cache[key]
    }

    public func peaks(for url: URL, bucketCount: Int = 320) async -> [Float]? {
        let key = Self.makeCacheKey(for: url)
        if let hit = cache[key] {
            return hit
        }

        if let existing = inFlight[key] {
            return await existing.value
        }

        let task = Task.detached(priority: .utility) { () -> [Float]? in
            await Self.extractPeaks(url: url, bucketCount: bucketCount)
        }
        inFlight[key] = task

        let result = await task.value
        inFlight[key] = nil

        if let result, !result.isEmpty {
            store(result, for: key)
        }
        return result
    }

    private func store(_ peaks: [Float], for key: CacheKey) {
        if cache[key] == nil {
            insertionOrder.append(key)
            if insertionOrder.count > maxCacheEntries {
                let oldest = insertionOrder.removeFirst()
                cache.removeValue(forKey: oldest)
            }
        }
        cache[key] = peaks
    }

    private nonisolated static func makeCacheKey(for url: URL) -> CacheKey {
        let standardized = url.standardizedFileURL.path
        if let attrs = try? FileManager.default.attributesOfItem(atPath: standardized) {
            let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            return CacheKey(path: standardized, mtime: mtime, fileSize: size)
        }
        return CacheKey(path: standardized, mtime: 0, fileSize: 0)
    }

    private nonisolated static func extractPeaks(url: URL, bucketCount: Int) async -> [Float]? {
        guard bucketCount > 0 else { return nil }
        if let fast = extractWithAVAudioFile(url: url, bucketCount: bucketCount) {
            return fast
        }
        if Task.isCancelled { return nil }
        return await extractWithAVAssetReader(url: url, bucketCount: bucketCount)
    }

    private nonisolated static func extractWithAVAudioFile(url: URL, bucketCount: Int) -> [Float]? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let totalFrames = Int(file.length)
        let format = file.processingFormat
        let channelCount = Int(format.channelCount)
        guard totalFrames > 0, channelCount > 0 else { return nil }

        let chunkSize: AVAudioFrameCount = 65_536
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunkSize) else {
            return nil
        }

        let framesPerBucket = max(1, totalFrames / bucketCount)
        let strideStep = max(1, framesPerBucket / 256)

        var maxPerBucket = [Float](repeating: 0, count: bucketCount)
        var sumSqPerBucket = [Double](repeating: 0, count: bucketCount)
        var countPerBucket = [Int](repeating: 0, count: bucketCount)

        var frameOffset = 0
        while frameOffset < totalFrames {
            if Task.isCancelled { return nil }
            buffer.frameLength = 0
            do {
                try file.read(into: buffer)
            } catch {
                return nil
            }
            let readCount = Int(buffer.frameLength)
            if readCount == 0 { break }

            guard let channelData = buffer.floatChannelData else { return nil }

            var i = 0
            while i < readCount {
                let globalFrame = frameOffset + i
                let bucket = min(bucketCount - 1, (globalFrame * bucketCount) / totalFrames)

                var sampleAbs: Float = 0
                for ch in 0..<channelCount {
                    let v = abs(channelData[ch][i])
                    if v > sampleAbs { sampleAbs = v }
                }

                if sampleAbs > maxPerBucket[bucket] {
                    maxPerBucket[bucket] = sampleAbs
                }
                sumSqPerBucket[bucket] += Double(sampleAbs * sampleAbs)
                countPerBucket[bucket] += 1
                i += strideStep
            }

            frameOffset += readCount
        }

        return normalizeBuckets(
            maxPerBucket: maxPerBucket,
            sumSqPerBucket: sumSqPerBucket,
            countPerBucket: countPerBucket
        )
    }

    private nonisolated static func extractWithAVAssetReader(url: URL, bucketCount: Int) async -> [Float]? {
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio),
              let audioTrack = tracks.first else {
            return nil
        }

        let duration = (try? await asset.load(.duration)) ?? .zero
        let durationSecs = CMTimeGetSeconds(duration)
        guard durationSecs.isFinite && durationSecs > 0 else { return nil }

        guard let reader = try? AVAssetReader(asset: asset) else { return nil }
        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVNumberOfChannelsKey: 1,
            AVSampleRateKey: 16_000
        ]
        let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: outputSettings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }

        let estimatedTotalSamples = max(1, Int(durationSecs * 16_000))
        let strideStep = max(1, (estimatedTotalSamples / bucketCount) / 128)

        var maxPerBucket = [Float](repeating: 0, count: bucketCount)
        var sumSqPerBucket = [Double](repeating: 0, count: bucketCount)
        var countPerBucket = [Int](repeating: 0, count: bucketCount)

        var sampleOffset = 0
        while reader.status == .reading {
            if Task.isCancelled {
                reader.cancelReading()
                return nil
            }
            guard let sampleBuffer = output.copyNextSampleBuffer() else { break }
            guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }

            var length = 0
            var dataPointer: UnsafeMutablePointer<Int8>?
            let status = CMBlockBufferGetDataPointer(
                blockBuffer,
                atOffset: 0,
                lengthAtOffsetOut: nil,
                totalLengthOut: &length,
                dataPointerOut: &dataPointer
            )
            guard status == kCMBlockBufferNoErr, let basePtr = dataPointer, length >= 4 else {
                continue
            }

            let floatCount = length / MemoryLayout<Float>.stride
            basePtr.withMemoryRebound(to: Float.self, capacity: floatCount) { floats in
                var i = 0
                while i < floatCount {
                    let globalIdx = sampleOffset + i
                    let bucket = min(bucketCount - 1, (globalIdx * bucketCount) / max(estimatedTotalSamples, globalIdx + 1))
                    let v = abs(floats[i])
                    if v.isFinite {
                        if v > maxPerBucket[bucket] { maxPerBucket[bucket] = v }
                        sumSqPerBucket[bucket] += Double(v * v)
                        countPerBucket[bucket] += 1
                    }
                    i += strideStep
                }
            }
            sampleOffset += floatCount
        }

        if sampleOffset == 0 { return nil }
        return normalizeBuckets(
            maxPerBucket: maxPerBucket,
            sumSqPerBucket: sumSqPerBucket,
            countPerBucket: countPerBucket
        )
    }

    private nonisolated static func normalizeBuckets(
        maxPerBucket: [Float],
        sumSqPerBucket: [Double],
        countPerBucket: [Int]
    ) -> [Float] {
        let count = maxPerBucket.count
        var raw = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let n = countPerBucket[i]
            let rms = n > 0 ? Float(sqrt(sumSqPerBucket[i] / Double(n))) : 0
            raw[i] = 0.45 * maxPerBucket[i] + 0.55 * rms
        }

        let sorted = raw.sorted()
        let p98Index = min(count - 1, max(0, Int(Double(count) * 0.98)))
        let reference = max(sorted[p98Index], 0.001)

        return raw.map { val in
            let normalized = min(1.0, max(0.0, val / reference))
            let shaped = powf(normalized, 0.72)
            return max(0.08, min(1.0, shaped))
        }
    }
}
