import Foundation
import zlib

struct TranscriptionUpdate {
    let text: String?
    let isFinal: Bool
}

struct VolcengineSettings {
    var resourceID: String
    var secret: String

    static let defaultResource = "volc.seedasr.sauc.duration"
    private static let endpoint = URL(string: "wss://openspeech.bytedance.com/api/v3/sauc/bigmodel_async")!

    func request() throws -> URLRequest {
        let resource = resourceID.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !resource.isEmpty, !key.isEmpty else {
            throw EdgeNoteError("请在 EdgeNote 设置中填写火山语音 API Key 和 Resource ID。")
        }
        guard [resource, key].allSatisfy({ $0.utf8.allSatisfy { 33...126 ~= $0 } }) else {
            throw EdgeNoteError("语音设置含有空格或无效字符。")
        }
        var request = URLRequest(url: Self.endpoint)
        let connectionID = UUID().uuidString
        request.setValue(connectionID, forHTTPHeaderField: "X-Api-Connect-Id")
        request.setValue(connectionID, forHTTPHeaderField: "X-Api-Request-Id")
        request.setValue("-1", forHTTPHeaderField: "X-Api-Sequence")
        request.setValue(resource, forHTTPHeaderField: "X-Api-Resource-Id")
        request.setValue(key, forHTTPHeaderField: "X-Api-Key")
        return request
    }
}

@MainActor
final class VolcengineSession {
    private let socket: URLSessionWebSocketTask
    private let urlSession: URLSession

    init(settings: VolcengineSettings) throws {
        let request = try settings.request()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 300
        urlSession = URLSession(configuration: configuration)
        socket = urlSession.webSocketTask(with: request)
        socket.maximumMessageSize = 2 * 1024 * 1024
    }

    func start() async throws {
        let frame = try VolcengineFrame.initial()
        socket.resume()
        do { try await socket.send(.data(frame)) }
        catch { throw connectionError(error) }
    }

    func sendAudio(_ audio: Data, isLast: Bool) async throws {
        try await socket.send(.data(try VolcengineFrame.audio(audio, isLast: isLast)))
    }

    func receive() async throws -> TranscriptionUpdate {
        do {
            guard case .data(let data) = try await socket.receive() else {
                throw EdgeNoteError("火山引擎返回了未知消息类型。")
            }
            return try VolcengineFrame.decode(data)
        } catch {
            throw connectionError(error)
        }
    }

    private func connectionError(_ error: Error) -> Error {
        if let response = socket.response as? HTTPURLResponse, response.statusCode != 101 {
            return EdgeNoteError("火山语音连接失败（HTTP \(response.statusCode)），请检查服务权限、API Key 和 Resource ID。")
        }
        return error
    }

    func close() {
        socket.cancel(with: .goingAway, reason: nil)
        urlSession.invalidateAndCancel()
    }
}

enum VolcengineFrame {
    private struct Payload: Decodable {
        struct Result: Decodable { let text: String? }
        let result: Result?
    }

    static func initial() throws -> Data {
        let json = Data(#"{"audio":{"format":"pcm","codec":"raw","rate":16000,"bits":16,"channel":1},"request":{"model_name":"bigmodel","result_type":"full","enable_itn":true,"enable_punc":true}}"#.utf8)
        return try encode(header: 0x10, format: 0x11, payload: json)
    }

    static func audio(_ audio: Data, isLast: Bool) throws -> Data {
        try encode(header: isLast ? 0x22 : 0x20, format: 0x01, payload: audio)
    }

    private static func encode(header: UInt8, format: UInt8, payload: Data) throws -> Data {
        let compressed = try gzip(payload, compress: true)
        var data = Data([0x11, header, format, 0])
        var size = UInt32(compressed.count).bigEndian
        withUnsafeBytes(of: &size) { data.append(contentsOf: $0) }
        data.append(compressed)
        return data
    }

    static func decode(_ data: Data) throws -> TranscriptionUpdate {
        let invalid = EdgeNoteError("火山引擎返回了无效的转写数据。")
        let bytes = [UInt8](data)
        guard bytes.count >= 8, bytes[0] >> 4 == 1 else { throw invalid }
        let headerSize = Int(bytes[0] & 0x0f) * 4
        guard headerSize >= 4, headerSize <= bytes.count - 4 else { throw invalid }
        let type = bytes[1] >> 4
        let flags = bytes[1] & 0x0f
        let compression = bytes[2] & 0x0f
        guard type == 0x09 || type == 0x0f, compression <= 1 else { throw invalid }
        let hasSequence = flags & 1 != 0
        let sizeOffset = headerSize + ((type == 0x0f || hasSequence) ? 4 : 0)
        guard sizeOffset <= bytes.count - 4 else { throw invalid }
        let size = Int(word(bytes, at: sizeOffset))
        guard size == bytes.count - sizeOffset - 4 else { throw invalid }
        let encoded = Data(bytes[(sizeOffset + 4)...])
        if type == 0x0f {
            let code = word(bytes, at: headerSize)
            throw EdgeNoteError("火山转写失败（\(code)）。请检查网络、服务状态与设置后重试。")
        }
        let payload = compression == 1 ? try gzip(encoded, compress: false) : encoded
        let text = try JSONDecoder().decode(Payload.self, from: payload).result?.text
        return TranscriptionUpdate(text: text, isFinal: flags & 2 != 0)
    }

    private static func word(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        bytes[offset..<(offset + 4)].reduce(0) { ($0 << 8) | UInt32($1) }
    }

    private static func gzip(_ input: Data, compress: Bool) throws -> Data {
        let failure = EdgeNoteError("无法处理火山引擎的音频或转写数据压缩格式。")
        var stream = z_stream()
        let status = compress
            ? deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, 31, 8, Z_DEFAULT_STRATEGY,
                            ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
            : inflateInit2_(&stream, 31, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard status == Z_OK else { throw failure }
        defer { if compress { deflateEnd(&stream) } else { inflateEnd(&stream) } }
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 16384)
        let bufferSize = buffer.count
        try input.withUnsafeBytes { raw in
            stream.next_in = UnsafeMutablePointer(mutating: raw.bindMemory(to: UInt8.self).baseAddress)
            stream.avail_in = UInt32(raw.count)
            while true {
                let result = buffer.withUnsafeMutableBufferPointer { bytes in
                    stream.next_out = bytes.baseAddress
                    stream.avail_out = UInt32(bufferSize)
                    return compress ? deflate(&stream, Z_FINISH) : inflate(&stream, Z_NO_FLUSH)
                }
                guard result == Z_OK || result == Z_STREAM_END else { throw failure }
                output.append(contentsOf: buffer.prefix(bufferSize - Int(stream.avail_out)))
                guard output.count <= 4 * 1024 * 1024 else { throw failure }
                if result == Z_STREAM_END { break }
            }
        }
        return output
    }
}
