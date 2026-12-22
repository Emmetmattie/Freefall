import Foundation
import CoreMedia
import AudioToolbox

public enum MicSamples {
    /// The first channel of a capture buffer (32-bit float or 16-bit, interleaved or not) as 16 kHz floats.
    public static func mono16k(_ b: CMSampleBuffer) -> [Float]? {
        guard let f = CMSampleBufferGetFormatDescription(b), let d = CMAudioFormatDescriptionGetStreamBasicDescription(f)?.pointee else { return nil }
        var size = 0
        guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(b, bufferListSizeNeededOut: &size, bufferListOut: nil, bufferListSize: 0,
                blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, blockBufferOut: nil) == noErr, size > 0 else { return nil }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        defer { raw.deallocate() }
        let list = UnsafeMutableAudioBufferListPointer(raw.bindMemory(to: AudioBufferList.self, capacity: 1))
        var block: CMBlockBuffer?
        guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(b, bufferListSizeNeededOut: nil, bufferListOut: list.unsafeMutablePointer,
                bufferListSize: size, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil,
                flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment, blockBufferOut: &block) == noErr,
              let first = list.first, let data = first.mData else { return nil }
        let n = CMSampleBufferGetNumSamples(b)
        let stride = d.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0 ? 1 : Int(max(1, first.mNumberChannels))
        var mono = [Float](repeating: 0, count: n)
        if d.mFormatFlags & kAudioFormatFlagIsFloat != 0, d.mBitsPerChannel == 32 {
            let p = data.assumingMemoryBound(to: Float.self), count = Int(first.mDataByteSize) / 4
            for i in 0..<n where i * stride < count { mono[i] = p[i * stride] }
        } else if d.mBitsPerChannel == 16 {
            let p = data.assumingMemoryBound(to: Int16.self), count = Int(first.mDataByteSize) / 2
            for i in 0..<n where i * stride < count { mono[i] = Float(p[i * stride]) / 32768 }
        } else { return nil }
        return VoiceID.resample(mono, from: d.mSampleRate)
    }

    /// Builds a capture-style buffer, for tests.
    public static func makeBuffer(_ samples: [Float], rate: Double, channels: Int, interleaved: Bool) -> CMSampleBuffer? {
        var asbd = AudioStreamBasicDescription(
            mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | (interleaved ? 0 : kAudioFormatFlagIsNonInterleaved),
            mBytesPerPacket: UInt32(4 * (interleaved ? channels : 1)), mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(4 * (interleaved ? channels : 1)), mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
        var fmt: CMAudioFormatDescription?
        guard CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                             magicCookie: nil, extensions: nil, formatDescriptionOut: &fmt) == noErr, let fmt else { return nil }
        let frames = samples.count
        // Channel 0 carries the signal; other channels carry its negative, to catch reading the wrong one.
        var bytes = [Float](repeating: 0, count: frames * channels)
        for i in 0..<frames { for c in 0..<channels {
            let v = c == 0 ? samples[i] : -samples[i]
            bytes[interleaved ? i * channels + c : c * frames + i] = v
        } }
        var block: CMBlockBuffer?
        let len = bytes.count * 4
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: len, blockAllocator: nil, customBlockSource: nil,
                                                 offsetToData: 0, dataLength: len, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr,
              let block, bytes.withUnsafeBytes({ CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: len) }) == noErr
        else { return nil }
        var out: CMSampleBuffer?
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: fmt, sampleCount: frames,
                presentationTimeStamp: .zero, packetDescriptions: nil, sampleBufferOut: &out) == noErr else { return nil }
        return out
    }
}
