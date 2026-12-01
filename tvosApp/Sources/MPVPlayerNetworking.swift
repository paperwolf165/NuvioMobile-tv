import Foundation
import Libmpv

extension MPVPlayerController {
    func applyRequestHeaders(_ requestHeaders: [String: String], responseHeaders: [String: String]) {
        guard mpv != nil else { return }
        // Append each header as a single list item. Setting the whole option
        // as one comma-joined string lets a comma inside a header value
        // (Accept, Cookie, User-Agent) split into extra, attacker-shaped
        // headers on the stream request.
        command("change-list", "http-header-fields", "clr", "")
        for field in headerFields(requestHeaders) {
            command("change-list", "http-header-fields", "append", field)
        }
        if !responseHeaders.isEmpty {
            AppLog.playback.notice("Stream declared response header hints count=\(responseHeaders.count)")
        }
    }

    private func headerFields(_ headers: [String: String]) -> [String] {
        headers.compactMap { key, value -> String? in
            let name = key.trimmingCharacters(in: .whitespacesAndNewlines)
            let content = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !content.isEmpty,
                  !name.contains(":"),
                  !name.contains("\n"), !name.contains("\r"),
                  !content.contains("\n"), !content.contains("\r") else { return nil }
            return "\(name): \(content)"
        }
    }
}
