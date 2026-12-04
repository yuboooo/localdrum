import AVFoundation
import SwiftUI

/// Camera (+ microphone) capture that records on the same host clock as MIDI.
///
/// Instead of AVCaptureMovieFileOutput (whose file starts at 0 and forgets *when* it started), buffers go through
/// AVAssetWriter, and the first video frame's presentation time is converted from the session clock to the host
/// clock. That instant becomes `VideoRef.start`, so every hit lands on the exact video frame — no audio-matching
/// needed afterwards.
final class Camera: NSObject, @unchecked Sendable, AVCaptureVideoDataOutputSampleBufferDelegate,
                    AVCaptureAudioDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "localdrum.camera")
    private let videoOut = AVCaptureVideoDataOutput()
    private let audioOut = AVCaptureAudioDataOutput()

    // recording state — only touched on `queue`
    private var writer: AVAssetWriter?
    private var videoIn: AVAssetWriterInput?
    private var audioIn: AVAssetWriterInput?
    private var started = false
    private var onFirstFrame: (@Sendable (Double) -> Void)?

    struct Device: Identifiable, Hashable, Sendable { var id: String; var name: String }

    static func cameras() -> [Device] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.continuityCamera, .builtInWideAngleCamera, .external],
                                         mediaType: .video, position: .unspecified)
            .devices.map { Device(id: $0.uniqueID, name: $0.localizedName) }
    }

    static func microphones() -> [Device] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified)
            .devices.map { Device(id: $0.uniqueID, name: $0.localizedName) }
    }

    static func requestAccess() async -> Bool {
        let video = await AVCaptureDevice.requestAccess(for: .video)
        _ = await AVCaptureDevice.requestAccess(for: .audio)
        return video
    }

    override init() {
        super.init()
        videoOut.alwaysDiscardsLateVideoFrames = false
        videoOut.setSampleBufferDelegate(self, queue: queue)
        audioOut.setSampleBufferDelegate(self, queue: queue)
    }

    /// Choose devices (nil = system default) and start the preview.
    func start(cameraID: String?, microphoneID: String?) {
        queue.async { [self] in
            session.beginConfiguration()
            session.inputs.forEach { session.removeInput($0) }
            session.sessionPreset = .high
            let cam = cameraID.flatMap(AVCaptureDevice.init(uniqueID:)) ?? AVCaptureDevice.default(for: .video)
            if let cam, let input = try? AVCaptureDeviceInput(device: cam), session.canAddInput(input) { session.addInput(input) }
            let mic = microphoneID.flatMap(AVCaptureDevice.init(uniqueID:)) ?? AVCaptureDevice.default(for: .audio)
            if let mic, let input = try? AVCaptureDeviceInput(device: mic), session.canAddInput(input) { session.addInput(input) }
            if !session.outputs.contains(videoOut), session.canAddOutput(videoOut) { session.addOutput(videoOut) }
            if !session.outputs.contains(audioOut), session.canAddOutput(audioOut) { session.addOutput(audioOut) }
            session.commitConfiguration()
            if !session.isRunning { session.startRunning() }
        }
    }

    func stop() {
        queue.async { [self] in if session.isRunning { session.stopRunning() } }
    }

    /// Start writing to `url`. `firstFrame` receives the host time (s) of the first recorded frame.
    func startRecording(to url: URL, firstFrame: @escaping @Sendable (Double) -> Void) {
        queue.async { [self] in
            guard let w = try? AVAssetWriter(outputURL: url, fileType: .mov) else { return }
            let vs = videoOut.recommendedVideoSettingsForAssetWriter(writingTo: .mov)
            let v = AVAssetWriterInput(mediaType: .video, outputSettings: vs)
            v.expectsMediaDataInRealTime = true
            if w.canAdd(v) { w.add(v) }
            var a: AVAssetWriterInput?
            if let s = audioOut.recommendedAudioSettingsForAssetWriter(writingTo: .mov), !session.inputs
                .compactMap({ ($0 as? AVCaptureDeviceInput)?.device }).filter({ $0.hasMediaType(.audio) }).isEmpty {
                let ai = AVAssetWriterInput(mediaType: .audio, outputSettings: s)
                ai.expectsMediaDataInRealTime = true
                if w.canAdd(ai) { w.add(ai); a = ai }
            }
            writer = w
            videoIn = v
            audioIn = a
            started = false
            onFirstFrame = firstFrame
        }
    }

    /// Finish the file; `done` gets the URL when it is complete (nil if nothing was recorded).
    func stopRecording(done: @escaping @Sendable (URL?) -> Void) {
        queue.async { [self] in
            guard let w = writer else { done(nil); return }
            writer = nil
            guard started, w.status == .writing else { w.cancelWriting(); done(nil); return }
            videoIn?.markAsFinished()
            audioIn?.markAsFinished()
            nonisolated(unsafe) let finished = w          // AVAssetWriter isn't Sendable; read once it's done
            w.finishWriting { done(finished.status == .completed ? finished.outputURL : nil) }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let w = writer else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        if !started {
            guard output === videoOut else { return }                    // the file starts on a picture
            guard w.startWriting() else { writer = nil; return }
            w.startSession(atSourceTime: pts)
            started = true
            let clock = session.synchronizationClock ?? CMClockGetHostTimeClock()
            let host = CMSyncConvertTime(pts, from: clock, to: CMClockGetHostTimeClock())
            onFirstFrame?(CMTimeGetSeconds(host))
        }
        if output === videoOut, let v = videoIn, v.isReadyForMoreMediaData {
            v.append(sampleBuffer)
        } else if output === audioOut, let a = audioIn, a.isReadyForMoreMediaData {
            a.append(sampleBuffer)
        }
    }
}

/// Live camera preview.
struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        v.layer = layer
        v.wantsLayer = true
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
