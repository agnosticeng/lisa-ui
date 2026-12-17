import AVFoundation
import Speech
import SwiftUI

/// Dictation, on the device only, and spoken replies.
@MainActor final class SpeechController: ObservableObject {
    @Published private(set) var recording = false
    private let audio = AVAudioEngine()
    private let synthesizer = AVSpeechSynthesizer()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?

    func record(onText: @escaping (String) -> Void, onError: @escaping (String) -> Void) async {
        stop()
        do {
            let allowed = await withCheckedContinuation { done in SFSpeechRecognizer.requestAuthorization { done.resume(returning: $0 == .authorized) } }
            guard allowed else { throw LisaError("Enable Speech Recognition for Lisa in system settings.") }
            guard await AVAudioApplication.requestRecordPermission() else { throw LisaError("Enable Microphone access for Lisa in system settings.") }
            guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable, recognizer.supportsOnDeviceRecognition
            else { throw LisaError("On-device speech recognition is unavailable for the current language.") }
#if os(iOS)
            // iOS gives the microphone to an app whose session asks for it.
            try AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .measurement, options: [.duckOthers, .defaultToSpeaker])
            try AVAudioSession.sharedInstance().setActive(true, options: .notifyOthersOnDeactivation)
#endif
            let input = audio.inputNode, format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else { throw LisaError("No microphone was found.") }

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.requiresOnDeviceRecognition = true
            request.addsPunctuation = true
            self.request = request
            task = recognizer.recognitionTask(with: request) { [weak self] result, error in
                Task { @MainActor in
                    guard let self, self.recording else { return }
                    if let result { onText(result.bestTranscription.formattedString) }
                    if result?.isFinal ?? true { self.stop() }
                    if result == nil, let error { onError(error.localizedDescription) }
                }
            }
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in request.append(buffer) }
            audio.prepare()
            try audio.start()
            recording = true
        } catch { stop(); onError(error.localizedDescription) }
    }
    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
        guard let request else { return }
        recording = false
        audio.inputNode.removeTap(onBus: 0)
        audio.stop()
        request.endAudio()
        task?.cancel()
        (self.request, task) = (nil, nil)
    }
    func speak(_ text: String) { stop(); synthesizer.speak(AVSpeechUtterance(string: text)) }
}

struct VoiceButton: View {
    @ObservedObject var speech: SpeechController
    let onText, onError: (String) -> Void
    var body: some View {
        Button {
            if speech.recording { speech.stop() } else { Task { await speech.record(onText: onText, onError: onError) } }
        } label: {
            Image(systemName: speech.recording ? "mic.fill" : "mic").contentTransition(.symbolEffect(.replace))
                .font(.ui(15)).frame(width: controlSide, height: controlSide)
        }
        .foregroundStyle(speech.recording ? Color.red : .secondary)
        .help(speech.recording ? "Stop dictation" : "Dictate a message").accessibilityLabel(speech.recording ? "Stop dictation" : "Dictate")
    }
}
