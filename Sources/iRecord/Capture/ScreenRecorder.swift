import Foundation
import ScreenCaptureKit
import AVFoundation
import CoreMedia
import CoreGraphics
import ControlProtocol
import OSLog

/// High-level recorder state, observable by the UI.
enum RecorderState: Equatable {
    case idle
    case preparing
    case recording
    case paused
    case finishing
    case failed(String)
}

protocol ScreenRecorderDelegate: AnyObject {
    func recorder(_ recorder: ScreenRecorder, didChangeState state: RecorderState)
    /// `interruption` is set when the capture ended by itself (the system or the
    /// user stopped sharing, the disk filled up…); `url` holds what was recorded.
    func recorder(_ recorder: ScreenRecorder, didFinishRecordingTo url: URL, interruption: Error?)
    func recorder(_ recorder: ScreenRecorder, didFailWith error: Error)
}

/// Errors surfaced by the recorder.
enum RecorderError: LocalizedError {
    case noShareableContent
    case targetNotFound
    case writerSetupFailed(String)
    case alreadyRecording
    case notRecording
    case nothingCaptured

    var errorDescription: String? {
        switch self {
        case .noShareableContent: return "No shareable screen content is available."
        case .targetNotFound: return "The selected display or window could not be found."
        case .writerSetupFailed(let m): return "Could not set up the video writer: \(m)"
        case .alreadyRecording: return "A recording is already in progress."
        case .notRecording: return "There is no active recording."
        case .nothingCaptured: return L10n.tr("Recording ended before anything was captured.", "录制在采集到画面之前就结束了。")
        }
    }
}

/// The core recording engine.
///
/// Capture path: `SCStream` delivers uncompressed `CMSampleBuffer`s (BGRA pixel
/// buffers backed by IOSurfaces) on a dedicated queue. We hand them straight to
/// `AVAssetWriterInput`s configured for hardware H.264 / HEVC, so the GPU-captured
/// surfaces flow into VideoToolbox with no intermediate copies. This is what keeps
/// output performance high even at 60fps on a Retina display.
final class ScreenRecorder: NSObject, @unchecked Sendable {
    weak var delegate: ScreenRecorderDelegate?

    private let log = Logger(subsystem: "com.irecord.app", category: "ScreenRecorder")

    // Capture
    private var stream: SCStream?
    private let sampleQueue = DispatchQueue(label: "com.irecord.sample", qos: .userInitiated)

    // Writing
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var systemAudioInput: AVAssetWriterInput?
    private var micAudioInput: AVAssetWriterInput?

    private var sessionStarted = false

    /// Guards `state` transitions, `clock` and the two flags below.
    private let stateLock = NSLock()
    /// Recording timeline without the paused stretches, in host-clock seconds.
    private var clock = RecordingClock()
    /// Stop or interruption that arrived while capture was still starting.
    private var stopRequested = false
    private var pendingInterruption: Error?
    private(set) var state: RecorderState = .idle {
        didSet {
            let s = state
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.delegate?.recorder(self, didChangeState: s)
            }
        }
    }

    private var outputURL: URL?
    private var configuration: RecordingConfiguration?

    // MARK: CFR muxer state
    //
    // ScreenCaptureKit only emits frames when the screen changes, so writing
    // frames as they arrive yields a variable-frame-rate file (static content
    // reports as single-digit fps). Instead we keep the latest frame and a
    // timer appends it at a strict cadence — repeating the previous frame
    // when the screen is static — producing a constant-frame-rate file whose
    // duration matches wall-clock time. Paused time is excluded by `clock`.
    private var latestVideoFrame: CMSampleBuffer?
    private var pixelAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var cfrTimer: DispatchSourceTimer?
    private var frameDuration = CMTime.invalid
    private var framesWritten = 0
    private var firstFramePTS: CMTime?
    /// Seconds between capture and delivery of the first frame (self-test output).
    private(set) var firstFrameLatency = 0.0

    // MARK: - Public API

    var isRecording: Bool {
        if case .recording = state { return true }
        if case .paused = state { return true }
        return false
    }

    /// Begin a recording session with the given configuration.
    func start(configuration config: RecordingConfiguration, outputURL url: URL) {
        guard !isRecording else {
            delegate?.recorder(self, didFailWith: RecorderError.alreadyRecording)
            return
        }
        self.configuration = config
        self.outputURL = url
        self.state = .preparing
        self.latestVideoFrame = nil
        self.framesWritten = 0
        self.firstFramePTS = nil
        self.sessionStarted = false
        self.clock = RecordingClock()
        self.stopRequested = false
        self.pendingInterruption = nil

        Task {
            do {
                try await self.configureAndStart(config: config, url: url)
            } catch {
                if self.writer?.status == .writing { self.writer?.cancelWriting() }
                self.handleFailure(error)
            }
        }
    }

    func pause() {
        stateLock.lock(); defer { stateLock.unlock() }
        guard case .recording = state else { return }
        clock.pause(at: Self.now())
        state = .paused
    }

    func resume() {
        stateLock.lock(); defer { stateLock.unlock() }
        guard case .paused = state else { return }
        clock.resume(at: Self.now())
        state = .recording
    }

    /// Stop recording and finalize the file. While capture is still starting,
    /// the stop takes effect as soon as it has started.
    func stop() { end(interruption: nil) }

    /// The capture ended by itself. Finalizes what was recorded so far instead
    /// of throwing it away.
    func interrupt(_ error: Error) {
        log.error("Capture interrupted: \(error.localizedDescription)")
        end(interruption: error)
    }

    private func end(interruption: Error?) {
        stateLock.lock()
        switch state {
        case .preparing:
            stopRequested = true
            if pendingInterruption == nil { pendingInterruption = interruption }
            stateLock.unlock()
        case .recording, .paused:
            state = .finishing      // only the first caller gets here
            stateLock.unlock()
            Task { await self.finish(interruption: interruption) }
        default:
            stateLock.unlock()
        }
    }

    /// Host-clock seconds: the clock ScreenCaptureKit stamps samples with. It
    /// doesn't advance during sleep or jump when the system time changes.
    private static func now() -> Double {
        CMClockGetTime(CMClockGetHostTimeClock()).seconds
    }

    // MARK: - Setup

    private func configureAndStart(config: RecordingConfiguration, url: URL) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)

        let filter: SCContentFilter
        let pixelSize: CGSize
        let scale: CGFloat

        switch config.target {
        case .display(let displayID):
            guard let display = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first else {
                throw RecorderError.targetNotFound
            }
            filter = SCContentFilter(display: display, excludingWindows: [])
            scale = Self.backingScale(for: displayID)
            pixelSize = CGSize(width: CGFloat(display.width) * scale, height: CGFloat(display.height) * scale)

        case .area(let displayID, let rect):
            guard let display = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first else {
                throw RecorderError.targetNotFound
            }
            filter = SCContentFilter(display: display, excludingWindows: [])
            scale = Self.backingScale(for: displayID)
            pixelSize = CGSize(width: (rect.width * scale).rounded(.down),
                               height: (rect.height * scale).rounded(.down))

        case .window(let windowID):
            guard let window = content.windows.first(where: { $0.windowID == windowID }) else {
                throw RecorderError.targetNotFound
            }
            filter = SCContentFilter(desktopIndependentWindow: window)
            // Use the display the window is on, or most of it.
            let displays = content.displays
            let index = DisplayGeometry.mostOverlapping(window.frame, among: displays.map(\.frame))
            scale = Self.backingScale(for: index.map { displays[$0].displayID } ?? CGMainDisplayID())
            pixelSize = CGSize(width: window.frame.width * scale, height: window.frame.height * scale)
        }

        let streamConfig = SCStreamConfiguration()
        streamConfig.width = max(2, Int(pixelSize.width))
        streamConfig.height = max(2, Int(pixelSize.height))
        // Even dimensions are required by most H.264/HEVC encoders.
        if streamConfig.width % 2 != 0 { streamConfig.width -= 1 }
        if streamConfig.height % 2 != 0 { streamConfig.height -= 1 }

        streamConfig.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(config.fps))
        streamConfig.queueDepth = 6
        streamConfig.showsCursor = config.showsCursor
        // BGRA, IOSurface-backed — the cheapest path into VideoToolbox.
        streamConfig.pixelFormat = kCVPixelFormatType_32BGRA
        streamConfig.colorSpaceName = CGColorSpace.sRGB
        frameDuration = CMTime(value: 1, timescale: CMTimeScale(config.fps))

        // Crop for area capture.
        if case .area(_, let rect) = config.target {
            streamConfig.sourceRect = rect
            streamConfig.scalesToFit = false
        }

        // Audio.
        if config.captureSystemAudio {
            streamConfig.capturesAudio = true
            streamConfig.sampleRate = 48_000
            streamConfig.channelCount = 2
            streamConfig.excludesCurrentProcessAudio = true
        }
        if config.captureMicrophone, #available(macOS 15.0, *) {
            streamConfig.captureMicrophone = true
        }

        try setupWriter(config: config, url: url, pixelSize: CGSize(width: streamConfig.width, height: streamConfig.height))

        let stream = SCStream(filter: filter, configuration: streamConfig, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
        if config.captureSystemAudio {
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: sampleQueue)
        }
        if config.captureMicrophone, #available(macOS 15.0, *) {
            try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: sampleQueue)
        }
        self.stream = stream

        try await stream.startCapture()
        captureDidStart()
        log.info("Recording started: \(streamConfig.width)x\(streamConfig.height) @ \(config.fps)fps")
    }

    private func captureDidStart() {
        stateLock.lock()
        state = .recording
        let stop = stopRequested, interruption = pendingInterruption
        stateLock.unlock()
        if stop { end(interruption: interruption) }
    }

    private func setupWriter(config: RecordingConfiguration, url: URL, pixelSize: CGSize) throws {
        try? FileManager.default.removeItem(at: url)

        // GIF/MP4/MOV all record to a MOV/MP4 first; GIF is converted on finish.
        let fileType: AVFileType = (config.outputFormat == .mov) ? .mov : .mp4
        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: url, fileType: fileType)
        } catch {
            throw RecorderError.writerSetupFailed(error.localizedDescription)
        }

        // Flush a playable fragment regularly, so a crash or power loss costs
        // seconds, not the whole recording. finishWriting() still produces a
        // regular movie.
        if fileType == .mov { writer.movieFragmentInterval = CMTime(value: 5, timescale: 1) }

        let bitrate = config.bitrate > 0
            ? config.bitrate
            : Self.recommendedBitrate(width: Int(pixelSize.width), height: Int(pixelSize.height), fps: config.fps)

        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: bitrate,
            AVVideoExpectedSourceFrameRateKey: config.fps,
            AVVideoMaxKeyFrameIntervalKey: config.fps * 2,
            AVVideoAllowFrameReorderingKey: true
        ]
        if config.codec == .h264 {
            compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
        }

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: config.codec.avCodec,
            AVVideoWidthKey: Int(pixelSize.width),
            AVVideoHeightKey: Int(pixelSize.height),
            AVVideoCompressionPropertiesKey: compression
        ]

        let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        vInput.expectsMediaDataInRealTime = true
        guard writer.canAdd(vInput) else {
            throw RecorderError.writerSetupFailed("cannot add video input")
        }
        writer.add(vInput)
        self.videoInput = vInput
        self.pixelAdaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: vInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: Int(pixelSize.width),
                kCVPixelBufferHeightKey as String: Int(pixelSize.height)
            ])

        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 192_000
        ]

        if config.captureSystemAudio {
            let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            aInput.expectsMediaDataInRealTime = true
            if writer.canAdd(aInput) {
                writer.add(aInput)
                self.systemAudioInput = aInput
            }
        }
        if config.captureMicrophone {
            let mInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            mInput.expectsMediaDataInRealTime = true
            if writer.canAdd(mInput) {
                writer.add(mInput)
                self.micAudioInput = mInput
            }
        }

        guard writer.startWriting() else {
            throw RecorderError.writerSetupFailed(writer.error?.localizedDescription ?? "startWriting failed")
        }
        self.writer = writer
    }

    // MARK: - Finish

    private func finish(interruption: Error?) async {
        // Stop capture first so no new buffers arrive.
        if let stream {
            try? await stream.stopCapture()
        }
        self.stream = nil

        // Stop the cadence timer and flush the frames still due up to now, so
        // the file's duration matches the wall-clock recording length.
        // The encoder may be busy, so give it up to a second to take them all.
        let end = Self.now()
        var captured = false
        for _ in 0..<100 {
            let (flushed, any) = await withCheckedContinuation { (cont: CheckedContinuation<(Bool, Bool), Never>) in
                sampleQueue.async { [self] in
                    cfrTimer?.cancel()
                    cfrTimer = nil
                    let flushed = appendDueFrames(until: end)
                    cont.resume(returning: (flushed, framesWritten > 0))
                }
            }
            captured = any
            if flushed { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }

        guard let writer, let url = outputURL, let config = configuration else {
            state = .idle
            return
        }

        var interruption = interruption
        if writer.status == .writing {
            guard captured else {
                writer.cancelWriting()
                handleFailure(interruption ?? RecorderError.nothingCaptured)
                return
            }
            videoInput?.markAsFinished()
            systemAudioInput?.markAsFinished()
            micAudioInput?.markAsFinished()
            await writer.finishWriting()
        }

        if writer.status != .completed {
            // E.g. the disk filled up. Fragments already on disk may still play.
            let error = writer.error ?? RecorderError.writerSetupFailed("unknown")
            guard await RecordingRecovery.isPlayable(url) else {
                handleFailure(error)
                return
            }
            interruption = interruption ?? error
        }

        // Convert to GIF if requested.
        if config.outputFormat == .gif {
            do {
                let gifURL = url.deletingPathExtension().appendingPathExtension("gif")
                try await GIFExporter.export(from: url, to: gifURL, fps: config.gifFPS)
                try? FileManager.default.removeItem(at: url)
                deliverFinished(gifURL, interruption: interruption)
            } catch {
                handleFailure(error)
            }
        } else {
            deliverFinished(url, interruption: interruption)
        }
    }

    private func deliverFinished(_ url: URL, interruption: Error?) {
        state = .idle
        cleanup()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.delegate?.recorder(self, didFinishRecordingTo: url, interruption: interruption)
        }
    }

    private func handleFailure(_ error: Error) {
        log.error("Recorder failed: \(error.localizedDescription)")
        state = .failed(error.localizedDescription)
        cleanup()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.delegate?.recorder(self, didFailWith: error)
        }
    }

    private func cleanup() {
        writer = nil
        videoInput = nil
        systemAudioInput = nil
        micAudioInput = nil
        pixelAdaptor = nil
        latestVideoFrame = nil
        cfrTimer?.cancel()
        cfrTimer = nil
        framesWritten = 0
        firstFramePTS = nil
        configuration = nil
        sessionStarted = false
    }

    // MARK: - Helpers

    private static func backingScale(for displayID: CGDirectDisplayID) -> CGFloat {
        if let mode = CGDisplayCopyDisplayMode(displayID) {
            let pixelWidth = mode.pixelWidth
            let pointWidth = mode.width
            if pointWidth > 0 { return CGFloat(pixelWidth) / CGFloat(pointWidth) }
        }
        return 2.0
    }

    /// Bitrate heuristic tuned for screen content (sharp text, mostly static
    /// frames): ~0.1 bits per pixel-per-second, clamped to sane bounds.
    static func recommendedBitrate(width: Int, height: Int, fps: Int) -> Int {
        let pixels = Double(width * height)
        let raw = pixels * Double(fps) * 0.1
        let clamped = min(max(raw, 2_000_000), 60_000_000)
        return Int(clamped)
    }
}

// MARK: - SCStreamDelegate

extension ScreenRecorder: SCStreamDelegate {
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        interrupt(error)
    }
}

// MARK: - SCStreamOutput

extension ScreenRecorder: SCStreamOutput {
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard CMSampleBufferDataIsReady(sampleBuffer) else { return }

        switch type {
        case .screen:
            handleVideo(sampleBuffer)
        case .audio:
            append(sampleBuffer, to: systemAudioInput)
        default:
            // .microphone (macOS 15+)
            if #available(macOS 15.0, *), type == .microphone {
                append(sampleBuffer, to: micAudioInput)
            }
        }
    }

    private func handleVideo(_ sampleBuffer: CMSampleBuffer) {
        // Only keep complete frames.
        guard let attachmentsArray = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let attachments = attachmentsArray.first,
              let statusRaw = attachments[.status] as? Int,
              let status = SCFrameStatus(rawValue: statusRaw),
              status == .complete else {
            return
        }

        guard let writer else { return }

        // Always track the newest frame (even while paused, so resume starts
        // fresh); the CFR timer decides what gets written and when.
        latestVideoFrame = sampleBuffer

        if !sessionStarted {
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            writer.startSession(atSourceTime: pts)
            sessionStarted = true
            firstFramePTS = pts
            // Zero is when the frame was captured, not when it got here: audio is
            // placed by capture time too, and the first frame can be slow to arrive.
            firstFrameLatency = Self.now() - pts.seconds
            stateLock.lock()
            clock.start(at: pts.seconds)
            stateLock.unlock()
            startCFRTimer()
        }
    }

    // MARK: CFR muxer

    /// Starts the cadence timer on the sample queue: every tick appends the
    /// latest frame (repeating it when the screen is static) until the
    /// written-frame count catches up with elapsed wall-clock time.
    private func startCFRTimer() {
        let fps = max(1, Int32(configuration?.fps ?? 30))
        let timer = DispatchSource.makeTimerSource(queue: sampleQueue)
        timer.schedule(deadline: .now(),
                       repeating: .milliseconds(Int(1000 / fps)),
                       leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in self?.appendDueFrames() }
        cfrTimer = timer
        timer.resume()
    }

    /// Appends as many frames as wall-clock time says are due. The video PTS
    /// is synthetic (firstPTS + n × frameDuration), so output is strict CFR
    /// and stays locked to real time regardless of capture jitter or drops.
    /// Returns false when frames are still due because the encoder is busy.
    @discardableResult
    private func appendDueFrames(until end: Double? = nil) -> Bool {
        guard sessionStarted, let videoInput, let adaptor = pixelAdaptor,
              let config = configuration, let firstFramePTS else { return true }
        if let writer, writer.status == .failed {
            interrupt(writer.error ?? RecorderError.writerSetupFailed("unknown"))
            return true
        }
        stateLock.lock()
        let elapsed = clock.elapsed(at: end ?? Self.now())
        stateLock.unlock()

        let targetCount = Int(elapsed * Double(config.fps))
        while framesWritten < targetCount {
            guard videoInput.isReadyForMoreMediaData,
                  let buffer = latestVideoFrame,
                  let pixelBuffer = CMSampleBufferGetImageBuffer(buffer) else { return false }
            let pts = CMTimeAdd(firstFramePTS, CMTimeMultiply(frameDuration, multiplier: Int32(framesWritten)))
            if adaptor.append(pixelBuffer, withPresentationTime: pts) {
                framesWritten += 1
            } else {
                return false
            }
        }
        return true
    }

    private func append(_ sampleBuffer: CMSampleBuffer, to input: AVAssetWriterInput?) {
        guard sessionStarted, let input, input.isReadyForMoreMediaData else { return }
        let captured = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        stateLock.lock()
        let offset = clock.offset(forSampleAt: captured)
        stateLock.unlock()
        // nil: captured while paused.
        guard let offset, let shifted = Self.shift(sampleBuffer, back: offset) else { return }
        input.append(shifted)
    }

    /// Moves a sample earlier by `seconds`, closing the gap a pause left.
    private static func shift(_ sampleBuffer: CMSampleBuffer, back seconds: Double) -> CMSampleBuffer? {
        guard seconds > 0 else { return sampleBuffer }
        let delta = CMTime(seconds: seconds, preferredTimescale: 1_000_000_000)
        guard var timing = try? sampleBuffer.sampleTimingInfos() else { return nil }
        for i in timing.indices {
            timing[i].presentationTimeStamp = CMTimeSubtract(timing[i].presentationTimeStamp, delta)
            if timing[i].decodeTimeStamp.isValid {
                timing[i].decodeTimeStamp = CMTimeSubtract(timing[i].decodeTimeStamp, delta)
            }
        }
        return try? CMSampleBuffer(copying: sampleBuffer, withNewTiming: timing)
    }
}
