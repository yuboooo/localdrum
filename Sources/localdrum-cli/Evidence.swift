import AVFoundation
import Foundation
import LocaldrumKit

/// Decode lossless recordings in a private directory. Never pass a library path to Python.
private func decodeRecording(_ source: URL, to url: URL) throws {
    do {
        try decodePCM(source, to: url)
    } catch {
        // Some macOS environments have no ALAC AudioConverter. Keep decoding local.
        for path in ["/opt/homebrew/opt/ffmpeg-full/bin/ffmpeg", "/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"]
            where FileManager.default.isExecutableFile(atPath: path) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = ["-nostdin", "-v", "error", "-xerror", "-y", "-i", source.path, "-c:a", "pcm_f32le", url.path]
            guard (try? process.run()) != nil else { continue }
            process.waitUntilExit()
            if process.terminationStatus == 0 { return }
        }
        throw error
    }
}

private func decodePCM(_ source: URL, to url: URL) throws {
    let input = try AVAudioFile(forReading: source)
    let format = input.processingFormat
    var settings = format.settings
    settings[AVLinearPCMIsNonInterleaved] = false
    let output = try AVAudioFile(forWriting: url, settings: settings)
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 65536) else { throw CocoaError(.fileReadCorruptFile) }
    var remaining = input.length
    while remaining > 0 {
        let count = AVAudioFrameCount(min(65536, remaining))
        try input.read(into: buffer, frameCount: count)
        guard buffer.frameLength > 0 else { throw CocoaError(.fileReadCorruptFile) }
        try output.write(from: buffer)
        remaining -= AVAudioFramePosition(buffer.frameLength)
    }
}

func chartEvidence(_ folder: SongFolder, separate: Bool) throws {
    let song = try folder.song()
    guard folder.hasAudio, song.grid != nil else { throw CocoaError(.fileReadNoSuchFile) }
    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.appending(path: UUID().uuidString)
    try fm.createDirectory(at: tmp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: tmp) }
    let mix = tmp.appending(path: "mix.wav"), stem = tmp.appending(path: "stem.wav")
    let request = tmp.appending(path: "request.json"), result = tmp.appending(path: "result.json")
    var data: [String: Any] = ["beats": song.beats, "bars": (0..<song.barCount).map(song.bars.start)]
    try decodeRecording(folder.recordingFile, to: mix)
    if !separate && fm.fileExists(atPath: folder.drumsStemFile.path) {
        try decodeRecording(folder.drumsStemFile, to: stem)
        data["stem"] = stem.path
    }
    try JSONSerialization.data(withJSONObject: data).write(to: request)
    let env = ProcessInfo.processInfo.environment
    let root = env["LOCALDRUM_TRANSCRIBER_ENV"] ?? fm.homeDirectoryForCurrentUser.appending(path: ".local/share/localdrum/transcriber").path
    guard let executable = Bundle.main.executableURL else { throw CocoaError(.fileNoSuchFile) }
    let contents = executable.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()
    let script = env["LOCALDRUM_TRANSCRIBER_SCRIPT"] ?? contents.appending(path: "Resources/transcriber/localdrum_transcribe.py").path
    let process = Process()
    process.executableURL = URL(fileURLWithPath: root + "/bin/python")
    process.arguments = ["-B", script, mix.path, result.path, "--review", request.path]
    process.standardOutput = FileHandle.standardError
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw CocoaError(.executableRuntimeMismatch) }
    FileHandle.standardOutput.write(try Data(contentsOf: result))
}
