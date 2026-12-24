import AVFoundation
import Speech
import WireKit

// audio.transcribe for any watch app (docs/miniapp-rpc.md, cap `speech`): Apple's speech recognizer on this iPhone,
// on the device only. The audio is never uploaded, stored or logged; the transcript goes back to the watch app that
// asked, which decides where its text goes (an AI service of its choice, through http.request and its own key).

enum SpeechToText {
    static var authorized: Bool { SFSpeechRecognizer.authorizationStatus() == .authorized }

    static func requestAccess() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            SFSpeechRecognizer.requestAuthorization { _ in done.resume() }
        }
    }

    /// The phone's language if it recognizes on the device, else US English if that does; nil if neither.
    static func recognizer() -> SFSpeechRecognizer? {
        for locale in [Locale.current, Locale(identifier: "en-US")] {
            if let r = SFSpeechRecognizer(locale: locale), r.supportsOnDeviceRecognition, r.isAvailable { return r }
        }
        return nil
    }

    /// 8 kHz mono samples to text. Empty text when no speech was heard. DENIED without the user's Speech Recognition
    /// permission; UNAVAILABLE when the phone can't recognize on the device.
    static func transcribe(_ samples: [Int16]) async throws -> String {
        guard authorized else { throw RPCStatus.denied }
        guard let recognizer = recognizer(),
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 8000, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let out = buffer.floatChannelData?[0] else { throw RPCStatus.unavailable }
        for (i, s) in samples.enumerated() { out[i] = Float(s) / 32768 }
        buffer.frameLength = AVAudioFrameCount(samples.count)

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        request.taskHint = .search
        request.append(buffer)
        request.endAudio()

        let once = Once()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<String, Error>) in
                once.task = recognizer.recognitionTask(with: request) { result, error in
                    if let result, result.isFinal {
                        once.finish { done.resume(returning: result.bestTranscription.formattedString) }
                    } else if let error {
                        // "No speech detected" ends the task with an error: answer it as an empty transcript
                        let code = (error as NSError).code
                        once.finish {
                            if code == 1110 || code == 203 { done.resume(returning: "") }
                            else { done.resume(throwing: RPCStatus.unavailable) }
                        }
                    }
                }
            }
        } onCancel: {
            once.cancel()
        }
    }
}

/// Resumes the continuation once; the recognizer calls back on its own queue.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    var task: SFSpeechRecognitionTask?

    func finish(_ resume: () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        guard !done else { return }
        done = true
        resume()
    }

    func cancel() {
        lock.lock()
        let t = task
        lock.unlock()
        t?.cancel()
    }
}
