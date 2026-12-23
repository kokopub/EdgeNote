import AVFoundation
import Foundation
import Observation

@MainActor @Observable
final class Dictation {
    enum Phase { case idle, connecting, recording, finishing }

    private(set) var phase: Phase = .idle
    private(set) var noteID: UUID?
    private(set) var recordingStartedAt: Date?
    private(set) var partial = ""
    private(set) var feedback: Feedback?

    struct Feedback {
        let noteID: UUID
        let text: String
    }
    var onComplete: ((UUID, String) -> Void)?
    var onCancel: ((UUID) -> Void)?

    @ObservationIgnored private let microphone = Microphone()
    @ObservationIgnored private var session: VolcengineSession?
    @ObservationIgnored private var runID: UUID?
    @ObservationIgnored private var startup: Task<Void, Never>?
    @ObservationIgnored private var sender: Task<Void, Never>?
    @ObservationIgnored private var receiver: Task<Void, Never>?
    @ObservationIgnored private var deadline: Task<Void, Never>?

    func start(in noteID: UUID, configuration: SpeechConfiguration) {
        guard phase == .idle else { return }
        feedback = nil
        partial = ""
        self.noteID = noteID
        let id = UUID()
        runID = id
        phase = .connecting

        startup = Task { [weak self] in
            guard let self, runID == id, !Task.isCancelled else { return }
            do {
                let session = try VolcengineSession(settings: configuration.connectionSettings())
                self.session = session
                let granted = await AVCaptureDevice.requestAccess(for: .audio)
                guard runID == id else { return }
                guard granted else {
                    throw EdgeNoteError("请在系统设置的「隐私与安全性 → 麦克风」中允许 EdgeNote 访问。")
                }
                setDeadline(for: id, seconds: 15, error: "连接火山语音超时。")
                try await session.start()
                guard runID == id else { return }
                let audio = try microphone.start()
                recordingStartedAt = Date()
                phase = .recording
                deadline?.cancel()
                deadline = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(60)) }
                    catch { return }
                    if self?.runID == id { self?.stop() }
                }
                stream(audio, through: session, run: id)
            } catch {
                finish(run: id, text: nil, message: error.localizedDescription)
            }
        }
    }

    func stop() {
        guard phase == .recording, let runID else { return }
        phase = .finishing
        recordingStartedAt = nil
        microphone.stop()
        setDeadline(for: runID, seconds: 12, error: "等待最终转写超时。")
    }

    func finishOnClosingEditor(_ id: UUID) {
        guard noteID == id, let runID else { return }
        if phase == .connecting {
            cancel()
        } else {
            // Closing the editor keeps the text already received and ends the stream now.
            finish(run: runID, text: partial, message: nil)
        }
    }

    func cancel() {
        guard let noteID else { return }
        reset()
        feedback = nil
        onCancel?(noteID)
    }

    func clearMessage() {
        if phase == .idle { feedback = nil }
    }

    private func stream(_ audio: AsyncThrowingStream<Data, Error>, through session: VolcengineSession, run id: UUID) {
        sender = Task { [weak self] in
            do {
                let packetSize = 6400
                var pending = Data()
                for try await chunk in audio {
                    try Task.checkCancellation()
                    pending.append(chunk)
                    while pending.count > packetSize {
                        try await session.sendAudio(Data(pending.prefix(packetSize)), isLast: false)
                        pending.removeFirst(packetSize)
                    }
                }
                try Task.checkCancellation()
                if pending.isEmpty {
                    self?.finish(run: id, text: "", message: "没有识别到语音。")
                } else {
                    try await session.sendAudio(pending, isLast: true)
                }
            } catch {
                self?.finish(run: id, text: nil, message: error.localizedDescription)
            }
        }

        receiver = Task { [weak self] in
            do {
                while !Task.isCancelled {
                    let update = try await session.receive()
                    guard let self, runID == id else { return }
                    if let text = update.text, !text.isEmpty { partial = text }
                    if update.isFinal {
                        let error = phase == .finishing ? nil : "语音连接提前结束。"
                        finish(run: id, text: partial, message: error)
                        return
                    }
                }
            } catch {
                self?.finish(run: id, text: nil, message: error.localizedDescription)
            }
        }
    }

    private func setDeadline(for id: UUID, seconds: Int, error: String) {
        deadline?.cancel()
        deadline = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) }
            catch { return }
            self?.finish(run: id, text: nil, message: error)
        }
    }

    private func finish(run id: UUID, text: String?, message: String?) {
        guard runID == id, let noteID else { return }
        let result = (text ?? partial).trimmingCharacters(in: .whitespacesAndNewlines)
        reset()
        let detail = message.map { result.isEmpty ? $0 : "\($0) 已将收到的文字插入笔记。" }
            ?? (result.isEmpty ? "没有识别到语音。" : nil)
        feedback = detail.map { Feedback(noteID: noteID, text: $0) }
        onComplete?(noteID, result)
    }

    private func reset() {
        runID = nil
        noteID = nil
        recordingStartedAt = nil
        phase = .idle
        partial = ""
        startup?.cancel()
        sender?.cancel()
        receiver?.cancel()
        deadline?.cancel()
        startup = nil
        sender = nil
        receiver = nil
        deadline = nil
        microphone.stop()
        session?.close()
        session = nil
    }
}
