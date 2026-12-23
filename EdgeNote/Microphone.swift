import AVFoundation
import Foundation

@MainActor
final class Microphone {
    private let engine = AVAudioEngine()
    private var continuation: AsyncThrowingStream<Data, Error>.Continuation?
    private var changeObserver: NSObjectProtocol?

    func start() throws -> AsyncThrowingStream<Data, Error> {
        let input = engine.inputNode
        let source = input.outputFormat(forBus: 0)
        guard source.sampleRate > 0, source.channelCount > 0,
              let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000,
                                         channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: source, to: format) else {
            throw EdgeNoteError("当前没有可用的麦克风输入。")
        }
        converter.primeMethod = .none
        let (stream, continuation) = AsyncThrowingStream<Data, Error>.makeStream(bufferingPolicy: .bufferingOldest(128))
        self.continuation = continuation
        changeObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
                                                               object: engine, queue: nil) { _ in
            continuation.finish(throwing: EdgeNoteError("麦克风设备已变更，请重新录音。"))
        }
        input.installTap(onBus: 0, bufferSize: 4096, format: source) { buffer, _ in
            let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * 16000 / source.sampleRate)) + 64
            guard let converted = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
                continuation.finish(throwing: EdgeNoteError("无法处理麦克风音频。"))
                return
            }
            var supplied = false
            var error: NSError?
            let status = converter.convert(to: converted, error: &error) { _, inputStatus in
                if supplied {
                    inputStatus.pointee = .noDataNow
                    return nil
                }
                supplied = true
                inputStatus.pointee = .haveData
                return buffer
            }
            if status == .error {
                continuation.finish(throwing: error ?? EdgeNoteError("无法转换麦克风音频。"))
                return
            }
            guard converted.frameLength > 0, let samples = converted.int16ChannelData?[0] else { return }
            let data = Data(bytes: samples, count: Int(converted.frameLength) * MemoryLayout<Int16>.size)
            if case .dropped = continuation.yield(data) {
                continuation.finish(throwing: EdgeNoteError("音频发送跟不上录音，请检查网络后重试。"))
            }
        }
        engine.prepare()
        do { try engine.start() }
        catch {
            stop()
            throw error
        }
        return stream
    }

    func stop() {
        guard let continuation else { return }
        if let changeObserver { NotificationCenter.default.removeObserver(changeObserver) }
        changeObserver = nil
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        continuation.finish()
        self.continuation = nil
    }
}
