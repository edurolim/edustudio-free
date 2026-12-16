import AVFoundation
import Foundation
import Security

/// The OpenAI key, kept in the macOS Keychain and never written to project files.
enum APIKey {
    static var service = "EduStudio OpenAI"

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: "api-key"]
    }

    /// Does not read the secret, so it never makes macOS ask for permission.
    static var exists: Bool {
        var item = query
        item[kSecReturnAttributes as String] = true
        var result: AnyObject?
        return SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess
    }

    static func load() -> String? {
        var item = query
        item[kSecReturnData as String] = true
        var result: AnyObject?
        guard SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ key: String) throws {
        delete()
        var item = query
        item[kSecValueData as String] = Data(key.utf8)
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw AppError("Não foi possível guardar a chave no Chaveiro (erro \(status)).")
        }
    }

    static func delete() {
        SecItemDelete(query as CFDictionary)
    }
}

/// Turns the microphone track into captions. The transcription model returns no timing,
/// so the audio is cut at the pauses and each phrase is sent on its own: the cut points
/// are the caption times.
enum Transcriber {
    static let endpoint = URL(string: "https://api.openai.com/v1/audio/transcriptions")!
    static let model = "gpt-transcribe"
    private static let rate = 16_000.0
    /// Longest phrase sent at once. Shorter means better timing.
    private static let longest = 5.0

    struct Span: Equatable {
        var start: Double
        var end: Double
        var length: Double { end - start }
    }

    /// `progress` receives (phrases done, total phrases).
    static func generate(project: Project, folder: URL, key: String, keywords: String,
                         endpoint: URL = Transcriber.endpoint,
                         progress: @escaping (Int, Int) -> Void) async throws -> [Caption] {
        guard let file = project.micFile else { throw AppError("Essa gravação não tem microfone.") }
        let samples = try await load(folder.appendingPathComponent(file))
        let offset = project.micOffset

        // Only what is still in the video, so removed parts are neither paid for nor shown.
        var spans: [Span] = []
        for phrase in phrases(samples) {
            for clip in project.segments {
                let start = max(phrase.start, clip.start - offset)
                let end = min(phrase.end, clip.end - offset)
                if end - start >= 0.25 { spans.append(Span(start: start, end: end)) }
            }
        }
        guard !spans.isEmpty else { return [] }

        let words = keywords
            .components(separatedBy: CharacterSet(charactersIn: ",;\n\r"))
            .map { $0.replacingOccurrences(of: "<", with: "").replacingOccurrences(of: ">", with: "")
                .trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        var texts = [String](repeating: "", count: spans.count)
        progress(0, spans.count)
        try await withThrowingTaskGroup(of: (Int, String).self) { group in
            var next = 0
            var done = 0
            func addNext() {
                guard next < spans.count else { return }
                let index = next
                next += 1
                let span = spans[index]
                let from = max(0, Int(span.start * rate))
                let to = min(samples.count, Int(span.end * rate))
                let audio = wav(samples[from..<max(from, to)])
                group.addTask {
                    (index, try await transcribe(audio, key: key, keywords: words, endpoint: endpoint))
                }
            }
            // A few at a time, to stay under the rate limits.
            for _ in 0..<4 { addNext() }
            while let (index, text) = try await group.next() {
                texts[index] = text
                done += 1
                progress(done, spans.count)
                addNext()
            }
        }

        return zip(spans, texts).flatMap { span, text in
            lines(text, start: span.start + offset, end: span.end + offset)
        }
    }

    // MARK: Audio

    /// The whole track as 16 kHz mono 16-bit samples.
    static func load(_ url: URL) async throws -> [Int16] {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw AppError("Não encontrei áudio no arquivo do microfone.")
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(output)
        guard reader.startReading() else {
            throw reader.error ?? AppError("Não consegui ler o áudio.")
        }
        var samples: [Int16] = []
        while let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            var chunk = [Int16](repeating: 0, count: length / 2)
            chunk.withUnsafeMutableBytes { bytes in
                _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes.count, destination: bytes.baseAddress!)
            }
            samples += chunk
        }
        if reader.status == .failed { throw reader.error ?? AppError("Não consegui ler o áudio.") }
        return samples
    }

    /// Where somebody is speaking, in seconds from the start of the audio.
    static func phrases(_ samples: [Int16]) -> [Span] {
        let size = Int(rate * 0.03)
        guard samples.count >= size else { return [] }
        let seconds = Double(size) / rate
        let loudness: [Double] = stride(from: 0, to: samples.count - size + 1, by: size).map { start in
            var sum = 0.0
            for i in start..<(start + size) { sum += Double(samples[i]) * Double(samples[i]) }
            return (sum / Double(size)).squareRoot()
        }
        let sorted = loudness.sorted()
        let noise = sorted[sorted.count / 10]
        let peak = sorted[sorted.count * 99 / 100]
        guard peak > 100 else { return [] }
        let threshold = min(max(noise * 3, peak * 0.08, 80), peak * 0.4)

        // Runs of loud frames, ignoring pauses too short to split a sentence.
        var runs: [(from: Int, to: Int)] = []
        for (i, value) in loudness.enumerated() where value >= threshold {
            if let last = runs.last, Double(i - last.to) * seconds < 0.3 {
                runs[runs.count - 1].to = i + 1
            } else {
                runs.append((i, i + 1))
            }
        }
        runs.removeAll { Double($0.to - $0.from) * seconds < 0.2 }

        // Long stretches are split at their quietest moment.
        var split: [(from: Int, to: Int)] = []
        let limit = Int(longest / seconds)
        for var run in runs {
            while run.to - run.from > limit {
                let window = (run.from + limit * 2 / 5)..<(run.from + limit)
                let cut = window.min { loudness[$0] < loudness[$1] } ?? run.from + limit
                split.append((run.from, cut))
                run.from = cut
            }
            split.append(run)
        }

        // Very short neighbours go together: the model hears them better with context.
        var spans: [Span] = []
        for run in split {
            let span = Span(start: Double(run.from) * seconds, end: Double(run.to) * seconds)
            if let last = spans.last, span.start - last.end < 0.5, span.end - last.start <= longest {
                spans[spans.count - 1].end = span.end
            } else {
                spans.append(span)
            }
        }

        // A little air around each one, without overlapping.
        let total = Double(samples.count) / rate
        var padded = spans
        for i in spans.indices {
            let floor = i > 0 ? padded[i - 1].end : 0
            let ceiling = i + 1 < spans.count ? spans[i + 1].start : total
            padded[i].start = max(floor, spans[i].start - 0.15)
            padded[i].end = min(ceiling, spans[i].end + 0.2)
        }
        return padded
    }

    private static func wav(_ samples: ArraySlice<Int16>) -> Data {
        var data = Data()
        func text(_ value: String) { data.append(contentsOf: Array(value.utf8)) }
        func number<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        let bytes = UInt32(samples.count * 2)
        text("RIFF"); number(36 + bytes); text("WAVE")
        text("fmt "); number(UInt32(16)); number(UInt16(1)); number(UInt16(1))
        number(UInt32(rate)); number(UInt32(rate) * 2); number(UInt16(2)); number(UInt16(16))
        text("data"); number(bytes)
        samples.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }

    // MARK: OpenAI

    private static func transcribe(_ audio: Data, key: String, keywords: [String], endpoint: URL) async throws -> String {
        let boundary = "edustudio-\(UUID().uuidString)"
        var body = Data()
        func append(_ value: String) { body.append(contentsOf: Array(value.utf8)) }
        func field(_ name: String, _ value: String) {
            append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n")
        }
        field("model", model)
        field("languages[]", "pt")
        keywords.forEach { field("keywords[]", $0) }
        append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"fala.wav\"\r\n")
        append("Content-Type: audio/wav\r\n\r\n")
        body.append(audio)
        append("\r\n--\(boundary)--\r\n")

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        struct Answer: Decodable { let text: String }
        struct Failure: Decodable {
            struct Detail: Decodable {
                let message: String
                let code: String?
            }
            let error: Detail
        }

        var attempt = 0
        while true {
            try Task.checkCancellation()
            let (data, response) = try await URLSession.shared.upload(for: request, from: body)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200 {
                return try JSONDecoder().decode(Answer.self, from: data).text
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let failure = try? JSONDecoder().decode(Failure.self, from: data)
            let noCredit = failure?.error.code == "insufficient_quota"
            // Busy or too many requests: wait and try again.
            if (status == 429 && !noCredit) || status >= 500, attempt < 3 {
                attempt += 1
                try await Task.sleep(nanoseconds: UInt64(attempt * attempt) * 2_000_000_000)
                continue
            }
            if status == 401 { throw AppError("A OpenAI recusou a chave. Confira em “Trocar chave”.") }
            if noCredit { throw AppError("Sua conta da OpenAI está sem créditos.") }
            throw AppError("OpenAI respondeu \(status): \(failure?.error.message ?? "sem detalhes")")
        }
    }

    // MARK: Text

    /// Breaks a phrase into short captions. Each gets time in proportion to its length.
    static func lines(_ text: String, start: Double, end: Double) -> [Caption] {
        var pieces: [String] = []
        var current = ""
        for word in text.split(whereSeparator: \.isWhitespace).map(String.init) {
            if !current.isEmpty && current.count + word.count + 1 > 34 {
                pieces.append(current)
                current = ""
            }
            current += current.isEmpty ? word : " " + word
            if let last = word.last, ".?!".contains(last), current.count > 12 {
                pieces.append(current)
                current = ""
            }
        }
        if !current.isEmpty { pieces.append(current) }

        let total = max(1, pieces.reduce(0) { $0 + $1.count })
        var time = start
        return pieces.map { piece in
            let length = (end - start) * Double(piece.count) / Double(total)
            defer { time += length }
            return Caption(start: time, end: time + length, text: piece)
        }
    }
}
