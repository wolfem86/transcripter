import AVFoundation
import CoreMedia

extension CMSampleBuffer {
    /// Converts a captured `CMSampleBuffer` to an `AVAudioPCMBuffer`.
    ///
    /// The bug that lived here for a while: ScreenCaptureKit's system-audio
    /// tap delivers 2-channel, non-interleaved Float32 audio (matching the
    /// `channelCount = 2` requested in `SCStreamConfiguration`). A
    /// non-interleaved buffer needs *one `AudioBuffer` per channel* inside
    /// the `AudioBufferList` -- i.e. 2 of them here. The original code
    /// allocated a bare `AudioBufferList()`, which only has room for a
    /// single `AudioBuffer` (its `mBuffers` field is a fixed one-element
    /// slot, not a real array), and passed
    /// `bufferListSize: MemoryLayout<AudioBufferList>.size` -- exactly
    /// enough for that one slot. `CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer`
    /// then failed on every single call with a non-`noErr` status because
    /// the list it was asked to fill into was too small for 2 buffers, so
    /// `asPCMBuffer` returned `nil` for every sample buffer ScreenCaptureKit
    /// delivered -- even though capture itself was working fine.
    ///
    /// Fixed by sizing the `AudioBufferList` allocation to the channel count
    /// implied by the format itself (1 for interleaved, N for
    /// non-interleaved), via `AudioBufferList.allocate(maximumBuffers:)`.
    var asPCMBuffer: AVAudioPCMBuffer? {
        guard let formatDescription = CMSampleBufferGetFormatDescription(self),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(formatDescription) else {
            Log.capture.error("System audio: no format description on sample buffer")
            return nil
        }
        guard let audioFormat = AVAudioFormat(streamDescription: asbd) else {
            Log.capture.error("System audio: AVAudioFormat init failed for ASBD (channels=\(asbd.pointee.mChannelsPerFrame, privacy: .public), sampleRate=\(asbd.pointee.mSampleRate, privacy: .public))")
            return nil
        }

        let numSamples = CMSampleBufferGetNumSamples(self)
        guard numSamples > 0 else { return nil }

        // Non-interleaved formats need one AudioBuffer slot per channel;
        // interleaved formats need exactly one (all channels share it).
        let isNonInterleaved = (asbd.pointee.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        let numBuffers = isNonInterleaved ? max(Int(asbd.pointee.mChannelsPerFrame), 1) : 1

        let listPointer = AudioBufferList.allocate(maximumBuffers: numBuffers)
        defer { free(listPointer.unsafeMutablePointer) }

        var blockBuffer: CMBlockBuffer?
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            self,
            bufferListSizeNeededOut: nil,
            bufferListOut: listPointer.unsafeMutablePointer,
            bufferListSize: AudioBufferList.sizeInBytes(maximumBuffers: numBuffers),
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr else {
            Log.capture.error("System audio: CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer failed, status=\(status, privacy: .public), numBuffers requested=\(numBuffers, privacy: .public)")
            return nil
        }

        guard let pcmBuffer = AVAudioPCMBuffer(pcmFormat: audioFormat, frameCapacity: AVAudioFrameCount(numSamples)) else {
            Log.capture.error("System audio: AVAudioPCMBuffer allocation failed (frameCapacity=\(numSamples, privacy: .public))")
            return nil
        }
        pcmBuffer.frameLength = AVAudioFrameCount(numSamples)

        let srcBuffers = listPointer
        let dstBuffers = UnsafeMutableAudioBufferListPointer(pcmBuffer.mutableAudioBufferList)
        let copyCount = min(srcBuffers.count, dstBuffers.count)
        guard copyCount > 0 else {
            Log.capture.error("System audio: no buffers to copy (src=\(srcBuffers.count, privacy: .public), dst=\(dstBuffers.count, privacy: .public))")
            return nil
        }
        for i in 0..<copyCount {
            if let srcData = srcBuffers[i].mData, let dstData = dstBuffers[i].mData {
                let byteCount = min(Int(srcBuffers[i].mDataByteSize), Int(dstBuffers[i].mDataByteSize))
                memcpy(dstData, srcData, byteCount)
                dstBuffers[i].mDataByteSize = UInt32(byteCount)
            }
        }

        return pcmBuffer
    }
}
