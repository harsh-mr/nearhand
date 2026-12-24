import AVFoundation
import CoreAudio
import Foundation

/// Detects macOS's silent-buffer behavior when System Audio Recording permission is denied
/// (`AudioHardwareCreateProcessTap` still returns `noErr` but delivers zero-filled buffers).
public enum AudioSilenceDetector {
    public static func isLikelyPermissionDeniedOrSilent(peakAmplitude: Float, callbacksReceived: Int) -> Bool {
        callbacksReceived >= 20 && peakAmplitude < 0.001
    }

    public static func peakAmplitude(in samples: [Float]) -> Float {
        var peak: Float = 0
        for sample in samples {
            let mag = abs(sample)
            if mag > peak { peak = mag }
        }
        return peak
    }

    public static func peakAmplitude(from ptr: UnsafePointer<Float>, count: Int) -> Float {
        var peak: Float = 0
        for i in 0..<count {
            let mag = abs(ptr[i])
            if mag > peak { peak = mag }
        }
        return peak
    }
}

public enum SystemAudioTapError: LocalizedError {
    case unsupportedOS
    case tapCreationFailed(OSStatus)
    case aggregateDeviceFailed(OSStatus)
    case formatUnavailable
    case ioProcFailed(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .unsupportedOS:
            return "Bot-free system audio capture requires macOS 14.2 or later."
        case .tapCreationFailed(let status):
            return "Could not create CoreAudio process tap (status \(status))."
        case .aggregateDeviceFailed(let status):
            return "Could not create private aggregate audio device (status \(status))."
        case .formatUnavailable:
            return "Could not read system audio tap stream format."
        case .ioProcFailed(let status):
            return "Could not start system audio IO callback (status \(status))."
        }
    }
}

/// Captures remote call audio (Zoom, Meet, Teams) without virtual audio drivers or meeting bots
/// using macOS 14.2+ CoreAudio Process Taps (`CATapDescription` + private aggregate device).
public final class SystemAudioTap: @unchecked Sendable {
    private let lock = NSLock()
    private let callbackQueue = DispatchQueue(label: "com.nearhand.system-audio-tap", qos: .userInitiated)
    private var tapID: AudioObjectID = kAudioObjectUnknown
    private var aggregateDeviceID: AudioObjectID = kAudioObjectUnknown
    private var ioProcID: AudioDeviceIOProcID?
    private var callbacksReceived = 0
    private var maxPeakAmplitude: Float = 0
    private var didEmitPermissionHint = false

    public private(set) var isRunning = false
    public var onBuffer: ((AVAudioPCMBuffer) -> Void)?
    public var onPermissionHint: ((String) -> Void)?

    public init() {}

    deinit {
        stop()
    }

    public func start() throws {
        guard #available(macOS 14.2, *) else {
            throw SystemAudioTapError.unsupportedOS
        }
        stop()

        let description = CATapDescription(monoGlobalTapButExcludeProcesses: [])
        description.uuid = UUID()
        description.name = "Nearhand Call Audio Tap"
        description.isPrivate = true
        description.muteBehavior = .unmuted

        var newTapID: AudioObjectID = kAudioObjectUnknown
        let tapStatus = AudioHardwareCreateProcessTap(description, &newTapID)
        guard tapStatus == noErr, newTapID != kAudioObjectUnknown else {
            throw SystemAudioTapError.tapCreationFailed(tapStatus)
        }

        // Query tap stream format before attaching to private aggregate device.
        var asbd = AudioStreamBasicDescription()
        var asbdSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var formatAddress = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let formatStatus = AudioObjectGetPropertyData(newTapID, &formatAddress, 0, nil, &asbdSize, &asbd)
        guard formatStatus == noErr else {
            AudioHardwareDestroyProcessTap(newTapID)
            throw SystemAudioTapError.formatUnavailable
        }
        let sampleRate = asbd.mSampleRate > 0 ? asbd.mSampleRate : 48_000
        let inputChannels = max(1, Int(asbd.mChannelsPerFrame))
        let inputIsInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) == 0
        guard let outputFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: false
        ) else {
            AudioHardwareDestroyProcessTap(newTapID)
            throw SystemAudioTapError.formatUnavailable
        }

        let aggregateDesc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "NearhandTapAggregate",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: description.uuid.uuidString,
                    kAudioSubTapDriftCompensationKey: true,
                ]
            ],
        ]

        var newAggregateID: AudioObjectID = kAudioObjectUnknown
        let aggStatus = AudioHardwareCreateAggregateDevice(aggregateDesc as CFDictionary, &newAggregateID)
        guard aggStatus == noErr, newAggregateID != kAudioObjectUnknown else {
            AudioHardwareDestroyProcessTap(newTapID)
            throw SystemAudioTapError.aggregateDeviceFailed(aggStatus)
        }

        var newIOProcID: AudioDeviceIOProcID?
        let ioCreateStatus = AudioDeviceCreateIOProcIDWithBlock(&newIOProcID, newAggregateID, callbackQueue) {
            [weak self] _, inInputData, _, _, _ in
            guard let self else { return }
            self.handleInputBufferList(
                inInputData,
                outputFormat: outputFormat,
                inputChannels: inputChannels,
                inputIsInterleaved: inputIsInterleaved
            )
        }
        guard ioCreateStatus == noErr, let validIOProc = newIOProcID else {
            AudioHardwareDestroyAggregateDevice(newAggregateID)
            AudioHardwareDestroyProcessTap(newTapID)
            throw SystemAudioTapError.ioProcFailed(ioCreateStatus)
        }

        let startStatus = AudioDeviceStart(newAggregateID, validIOProc)
        guard startStatus == noErr else {
            AudioDeviceDestroyIOProcID(newAggregateID, validIOProc)
            AudioHardwareDestroyAggregateDevice(newAggregateID)
            AudioHardwareDestroyProcessTap(newTapID)
            throw SystemAudioTapError.ioProcFailed(startStatus)
        }

        lock.withLock {
            tapID = newTapID
            aggregateDeviceID = newAggregateID
            ioProcID = validIOProc
            callbacksReceived = 0
            maxPeakAmplitude = 0
            didEmitPermissionHint = false
            isRunning = true
        }
    }

    public func stop() {
        let state = lock.withLock { () -> (AudioObjectID, AudioObjectID, AudioDeviceIOProcID?) in
            let current = (tapID, aggregateDeviceID, ioProcID)
            tapID = kAudioObjectUnknown
            aggregateDeviceID = kAudioObjectUnknown
            ioProcID = nil
            isRunning = false
            return current
        }

        if let proc = state.2, state.1 != kAudioObjectUnknown {
            AudioDeviceStop(state.1, proc)
            AudioDeviceDestroyIOProcID(state.1, proc)
        }
        if state.1 != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(state.1)
        }
        if #available(macOS 14.2, *), state.0 != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(state.0)
        }
    }

    private func handleInputBufferList(
        _ inputData: UnsafePointer<AudioBufferList>,
        outputFormat: AVAudioFormat,
        inputChannels: Int,
        inputIsInterleaved: Bool
    ) {
        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
        guard let firstBuffer = list.first, let rawData = firstBuffer.mData, firstBuffer.mDataByteSize > 0 else {
            return
        }
        let totalFloats = Int(firstBuffer.mDataByteSize) / MemoryLayout<Float>.size
        guard totalFloats > 0 else { return }

        let floatPtr = rawData.assumingMemoryBound(to: Float.self)
        let peak = AudioSilenceDetector.peakAmplitude(from: floatPtr, count: totalFloats)

        let shouldWarn: Bool = lock.withLock {
            callbacksReceived += 1
            if peak > maxPeakAmplitude { maxPeakAmplitude = peak }
            if !didEmitPermissionHint && AudioSilenceDetector.isLikelyPermissionDeniedOrSilent(peakAmplitude: maxPeakAmplitude, callbacksReceived: callbacksReceived) {
                didEmitPermissionHint = true
                return true
            }
            return false
        }

        if shouldWarn {
            onPermissionHint?("System audio tap is receiving silence. Allow Nearhand in System Settings → Privacy & Security → System Audio Recording.")
        }

        let channels = max(1, inputIsInterleaved ? inputChannels : Int(firstBuffer.mNumberChannels))
        let frameCount = inputIsInterleaved ? (totalFloats / channels) : totalFloats
        guard frameCount > 0,
              let pcmBuffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: AVAudioFrameCount(frameCount)),
              let dst = pcmBuffer.floatChannelData?[0]
        else { return }
        pcmBuffer.frameLength = AVAudioFrameCount(frameCount)

        if channels == 1 {
            dst.update(from: floatPtr, count: frameCount)
        } else if inputIsInterleaved {
            let inv = 1.0 / Float(channels)
            for frame in 0..<frameCount {
                var sum: Float = 0
                let base = frame * channels
                for ch in 0..<channels {
                    sum += floatPtr[base + ch]
                }
                dst[frame] = sum * inv
            }
        } else {
            // Non-interleaved multi-channel buffers: average across buffers.
            let bufferCount = list.count
            let inv = 1.0 / Float(max(1, bufferCount))
            for frame in 0..<frameCount {
                var sum: Float = 0
                for buf in list {
                    if let mData = buf.mData, frame < Int(buf.mDataByteSize) / MemoryLayout<Float>.size {
                        sum += mData.assumingMemoryBound(to: Float.self)[frame]
                    }
                }
                dst[frame] = sum * inv
            }
        }
        onBuffer?(pcmBuffer)
    }
}
