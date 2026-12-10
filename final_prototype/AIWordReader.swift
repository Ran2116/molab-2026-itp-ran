//  AIWordReader.swift
//  EXPERIMENT: a vision AI quietly re-reads every word crop right after a photo is loaded
//  and fixes Vision's OCR text (e.g. "Verba" -> "Yerba") before the user sees the word list.
//
//  Offline or Ollama not running: a 2-second check finds that out and the app simply uses
//  Vision's reading, so everything still works without AI.
//  To turn it off: set `isEnabled = false`.
//  To remove it completely: delete this file, and in WordCollectView.swift delete everything
//  marked EXPERIMENT (the pendingAI state, the readWordsWithAI call + function,
//  and the pendingAI checks in the word row and in open()).

import UIKit

nonisolated enum AIWordReader {

    // MARK: - Settings (edit these)

    static let isEnabled = true

    enum Provider { case ollama, gemini, openAICompatible }
    static let provider: Provider = .ollama

    // 1. Ollama: free, runs on your Mac, no key. In Terminal: `ollama pull gemma3`
    //    Simulator: localhost works. Real iPhone: use your Mac's IP on the same Wi-Fi,
    //    e.g. "http://192.168.1.23:11434" (and start Ollama with OLLAMA_HOST=0.0.0.0).
    // Set it once in the target's Info as a new row "OllamaURL" (String), e.g.
    // "http://Ran-MacBook-Pro.local:11434", so replacing this file never resets it.
    static let ollamaURL = (Bundle.main.object(forInfoDictionaryKey: "OllamaURL") as? String)
        ?? "http://localhost:11434"
    static let ollamaModel = "gemma3"

    // 2. Gemini free tier: get a key at Google AI Studio. Check the current model name there.
    static let geminiKey = ""
    static let geminiModel = "gemini-2.5-flash"

    // 3. Groq (or any OpenAI-compatible API): free plan key from console.groq.com.
    //    Check Groq's vision docs for the current model ID.
    static let openAIBaseURL = "https://api.groq.com/openai/v1"
    static let openAIKey = ""
    static let openAIModel = "qwen/qwen3.6-27b"

    // Don't push real keys to GitHub.

    // MARK: - Reachable?

    /// Quick check (at most 2 s) that the AI can be reached right now. The answer is remembered
    /// for 60 s, so offline the app doesn't wait on every photo: it just uses Vision's reading.
    static func isReachable(force: Bool = false) async -> Bool {
        guard isEnabled else { return false }
        if !force, let cached = await reachability.cached() { return cached }
        let ok: Bool
        switch provider {
        case .ollama:
            if let url = URL(string: "\(ollamaURL)/api/tags") {
                let req = URLRequest(url: url, timeoutInterval: 4)   // a .local name can take a moment
                do {
                    let (_, resp) = try await URLSession.shared.data(for: req)
                    ok = (resp as? HTTPURLResponse)?.statusCode == 200
                } catch {
                    ok = false
                    print("AIWordReader: can't reach \(ollamaURL) — \(error.localizedDescription)")
                }
            } else {
                ok = false
                print("AIWordReader: \"\(ollamaURL)\" isn't a valid address")
            }
        case .gemini: ok = !geminiKey.isEmpty
        case .openAICompatible: ok = !openAIKey.isEmpty
        }
        await reachability.store(ok)
        if !ok { print("AIWordReader: \(provider) not reachable, using Vision's reading only") }
        return ok
    }

    private actor Reachability {
        private var ok = false
        private var at: Date?
        func cached() -> Bool? {
            guard let at, Date().timeIntervalSince(at) < 60 else { return nil }
            return ok
        }
        func store(_ value: Bool) {
            ok = value
            at = Date()
        }
    }
    private static let reachability = Reachability()

    // MARK: - Read a word

    /// Returns the AI's reading of the word, or nil (off, error, timeout, or nonsense answer).
    /// Also prints a line to the Xcode console so you can compare OCR vs AI while testing.
    static func read(_ image: CGImage, ocrGuess: String) async -> String? {
        guard isEnabled, let b64 = jpegBase64(image) else { return nil }

        // The OCR guess is NOT shown to the model, so it reads on its own instead of agreeing.
        let prompt = """
        This image is a single word cropped from a photo of a sign or package. \
        Look carefully at each letter, especially letters with tails or loops (y, g, j, p, q, a, e). \
        Reply with ONLY that word written normally as one word, with no spaces between letters, \
        keeping uppercase and lowercase. No quotes, no explanation. \
        If you can't read it, reply with a single question mark.
        """

        let start = Date()
        let raw: String?
        switch provider {
        case .ollama: raw = await askOllama(prompt, [b64])
        case .gemini: raw = await askGemini(prompt, [b64])
        case .openAICompatible: raw = await askOpenAICompatible(prompt, [b64])
        }
        let answer = raw.flatMap(clean)
        print("AIWordReader [\(provider)] OCR: \"\(ocrGuess)\" → AI: \"\(answer ?? "nil")\" (\(String(format: "%.1f", Date().timeIntervalSince(start)))s)")
        return answer
    }

    /// Same as read(_:ocrGuess:), but gives up after `timeout` seconds (returns nil),
    /// so the user never waits long. The request is cancelled when time runs out.
    static func read(_ image: CGImage, ocrGuess: String, timeout: Double) async -> String? {
        await withTaskGroup(of: String?.self) { group in
            group.addTask { await read(image, ocrGuess: ocrGuess) }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeout))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// Keep only a plausible word: first line, no quotes, letters/digits and a few sign characters.
    private static func clean(_ s: String) -> String? {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        t = t.components(separatedBy: .newlines).first ?? t
        t = t.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”‘’`*. "))
        // "Y e r b a" -> "Yerba": if every piece is a single character, join them
        let pieces = t.split(separator: " ")
        if pieces.count > 1, pieces.allSatisfy({ $0.count == 1 }) {
            t = pieces.joined()
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "&-'’!?$#@ "))
        guard !t.isEmpty, t != "?", t.count <= 30,   // "?" = the model couldn't read it
              t.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return t
    }

    // MARK: - Describe a sign's lettering (style tags)

    /// Looks at one word crop and the whole photo, and answers how the lettering is made.
    /// Answers are limited to the fixed lists in LetterTags; anything else is dropped.
    /// Returns nil when off, offline, or the answer makes no sense.
    static func describe(word: CGImage, photo: CGImage?) async -> LetterStyle? {
        guard isEnabled, await isReachable(), let w = jpegBase64(word) else { return nil }
        var images = [w]
        if let photo, let p = jpegBase64(photo, maxSide: 768) { images.append(p) }
        let styles = LetterTags.styles.map { "\"\($0)\"" }.joined(separator: ", ")
        let makes = LetterTags.makes.map { "\"\($0)\"" }.joined(separator: ", ")
        let colors = LetterColors.names.map { "\"\($0.name)\"" }.joined(separator: ", ")
        let prompt = """
        Image 1 is lettering cropped from a photo; image 2 (if given) is the whole photo. \
        Describe the lettering in image 1. Answer with JSON only, using exactly these keys: \
        {"style": one of \(styles), "make": one of \(makes), "color": one of \(colors), \
        "shop": what kind of place this is in 1-3 lowercase words (e.g. "bagel shop", "pharmacy"), or "unknown"}. \
        "style" is the type family: serif = small feet at the ends of strokes; sans-serif = no feet, plain strokes; \
        slab-serif = thick, block-shaped feet; script = joined, cursive or brush handwriting; \
        monospace = typewriter-like, every letter the same width; blackletter = gothic, old-English; \
        display = decorative or novelty letters that fit none of the others. \
        "make" is how the letters were produced: painted by hand, a neon tube, printed on a banner, sticker or package, \
        cut or cast metal, carved or engraved, or cut vinyl. \
        "color" is the colour of the letters themselves (not the background), as it really is, \
        ignoring shadows, glare and the colour of the light. If unsure about any key, pick the closest one.
        """
        let start = Date()
        let raw: String?
        switch provider {
        case .ollama: raw = await askOllama(prompt, images, json: true)
        case .gemini: raw = await askGemini(prompt, images)
        case .openAICompatible: raw = await askOpenAICompatible(prompt, images)
        }
        let style = raw.flatMap(LetterStyle.parse)
        let summary = style.map { "\($0.style ?? "-") / \($0.make ?? "-") / \($0.shop ?? "-")" } ?? "nil"
        print("AIWordReader describe → \(summary) (\(String(format: "%.1f", Date().timeIntervalSince(start)))s)")
        return style
    }

    // MARK: - Providers

    private static func askOllama(_ prompt: String, _ images: [String], json: Bool = false) async -> String? {
        var body: [String: Any] = [
            "model": ollamaModel,
            "stream": false,
            "options": ["temperature": 0],
            "messages": [["role": "user", "content": prompt, "images": images]]
        ]
        if json { body["format"] = "json" }   // Ollama then only answers with valid JSON
        guard let json = await post("\(ollamaURL)/api/chat", body: body, headers: [:]) else { return nil }
        return (json["message"] as? [String: Any])?["content"] as? String
    }

    private static func askGemini(_ prompt: String, _ images: [String]) async -> String? {
        guard !geminiKey.isEmpty else { print("AIWordReader: add geminiKey"); return nil }
        let parts: [[String: Any]] = [["text": prompt]]
            + images.map { ["inline_data": ["mime_type": "image/jpeg", "data": $0]] }
        let body: [String: Any] = [
            "contents": [["parts": parts]],
            "generationConfig": ["temperature": 0]
        ]
        let url = "https://generativelanguage.googleapis.com/v1beta/models/\(geminiModel):generateContent"
        guard let json = await post(url, body: body, headers: ["x-goog-api-key": geminiKey]),
              let candidates = json["candidates"] as? [[String: Any]],
              let content = candidates.first?["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]] else { return nil }
        return parts.first?["text"] as? String
    }

    private static func askOpenAICompatible(_ prompt: String, _ images: [String]) async -> String? {
        guard !openAIKey.isEmpty else { print("AIWordReader: add openAIKey"); return nil }
        let content: [[String: Any]] = [["type": "text", "text": prompt]]
            + images.map { ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\($0)"]] }
        let body: [String: Any] = [
            "model": openAIModel,
            "temperature": 0,
            "messages": [["role": "user", "content": content]]
        ]
        guard let json = await post("\(openAIBaseURL)/chat/completions", body: body,
                                    headers: ["Authorization": "Bearer \(openAIKey)"]),
              let choices = json["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any] else { return nil }
        return message["content"] as? String
    }

    // MARK: - Helpers

    private static func post(_ urlString: String, body: [String: Any], headers: [String: String]) async -> [String: Any]? {
        guard let url = URL(string: urlString),
              let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 25)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = data
        do {
            let (respData, resp) = try await URLSession.shared.data(for: req)
            if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
                print("AIWordReader: HTTP \(http.statusCode) \(String(data: respData, encoding: .utf8)?.prefix(300) ?? "")")
                return nil
            }
            return try JSONSerialization.jsonObject(with: respData) as? [String: Any]
        } catch {
            print("AIWordReader: \(error.localizedDescription)")
            return nil
        }
    }

    /// JPEG, at most maxSide px on the long side (smaller = faster and cheaper).
    private static func jpegBase64(_ image: CGImage, maxSide: CGFloat = 1024) -> String? {
        var ui = UIImage(cgImage: image)
        let long = CGFloat(max(image.width, image.height))
        if long > maxSide {
            let s = maxSide / long
            let size = CGSize(width: CGFloat(image.width) * s, height: CGFloat(image.height) * s)
            ui = UIGraphicsImageRenderer(size: size).image { _ in ui.draw(in: CGRect(origin: .zero, size: size)) }
        }
        return ui.jpegData(compressionQuality: 0.9)?.base64EncodedString()
    }
}

/// What the AI said about a word's lettering.
nonisolated struct LetterStyle {
    var style: String?   // one of LetterTags.styles
    var make: String?    // one of LetterTags.makes
    var shop: String?    // e.g. "bagel shop"
    var color: String?   // one of LetterColors.names

    /// Reads the JSON answer and keeps only values from the fixed lists.
    static func parse(_ raw: String) -> LetterStyle? {
        // models sometimes wrap JSON in ``` fences or add words around it
        guard let open = raw.firstIndex(of: "{"), let close = raw.lastIndex(of: "}"), open < close,
              let data = String(raw[open...close]).data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }

        func pick(_ key: String, _ allowed: [String]) -> String? {
            guard let v = (obj[key] as? String)?.lowercased().trimmingCharacters(in: .whitespaces) else { return nil }
            return allowed.contains(v) ? v : nil
        }

        var shop = (obj["shop"] as? String)?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if let s = shop {
            let okChars = CharacterSet.letters.union(.whitespaces).union(CharacterSet(charactersIn: "-&'"))
            let ok = !s.isEmpty && s != "unknown" && s.split(separator: " ").count <= 3 && s.count <= 30
                && s.unicodeScalars.allSatisfy { okChars.contains($0) }
            if !ok { shop = nil }
        }

        let result = LetterStyle(style: pick("style", LetterTags.styles),
                                 make: pick("make", LetterTags.makes),
                                 shop: shop,
                                 color: pick("color", LetterColors.names.map(\.name)))
        return (result.style == nil && result.make == nil && result.shop == nil && result.color == nil) ? nil : result
    }
}
