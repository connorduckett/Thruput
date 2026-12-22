import AppKit
import CryptoKit

/// Finds newer versions on GitHub Releases and replaces the running app with them.
/// An update is a release tagged vX.Y.Z with Thruput.zip attached (scripts/release.sh makes one).
final class Updater: ObservableObject {
    static let shared = Updater(), repo = "connorduckett/Thruput", asset = "Thruput.zip"
    struct Release: Equatable { let version, notes: String, zip: URL, sha256: String? }
    enum State: Equatable { case idle, checking, current, available(Release), installing(Release, String), failed(String) }
    @Published private(set) var state = State.idle; @Published private(set) var lastCheck: Date?
    static var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0" }
    struct Problem: LocalizedError { let errorDescription: String?; init(_ s: String) { errorDescription = s } }

    @MainActor func check(quiet: Bool = false) async {
        if case .installing = state { return }; if !quiet { state = .checking }
        do {
            var r = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest")!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15); r.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept"); r.setValue("Thruput", forHTTPHeaderField: "User-Agent")
            let (d, resp) = try await URLSession.shared.data(for: r), code = (resp as? HTTPURLResponse)?.statusCode ?? 0; lastCheck = Date(); if code == 404 { state = .current; return }; if code == 403 || code == 429 { throw Problem("GitHub is limiting requests from this network. Try again in an hour.") }; guard code == 200 else { throw Problem("GitHub returned an error (\(code)).") }
            guard let j = try JSONSerialization.jsonObject(with: d) as? [String: Any], let tag = j["tag_name"] as? String else { throw Problem("GitHub's answer couldn't be read.") }; let v = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag; guard Self.newer(v, than: Self.version) else { state = .current; return }
            guard let a = (j["assets"] as? [[String: Any]])?.first(where: { $0["name"] as? String == Self.asset }), let u = (a["browser_download_url"] as? String).flatMap(URL.init(string:)), u.scheme == "https" else { throw Problem("Version \(v) doesn't include a download yet.") }
            state = .available(Release(version: v, notes: j["body"] as? String ?? "", zip: u, sha256: (a["digest"] as? String).flatMap { $0.hasPrefix("sha256:") ? String($0.dropFirst(7)) : nil }))
        } catch { if !quiet { state = .failed(error is URLError ? "Couldn't reach GitHub. Check the internet connection." : error.localizedDescription) } }
    }
    @MainActor func install(_ r: Release) async {
        if Session.shared.recording || Session.shared.playing { warn("Stop the transport first", "Thruput restarts to finish an update."); return }; let app = Bundle.main.bundleURL, fm = FileManager.default
        do {
            guard app.pathExtension == "app" else { throw Problem("Updates work when Thruput is running as an app.") }; guard !app.path.contains("/AppTranslocation/"), fm.isWritableFile(atPath: app.deletingLastPathComponent().path) else { throw Problem("Move Thruput to your Applications folder, open it from there, and try again.") }
            state = .installing(r, "Downloading…"); let (tmp, resp) = try await URLSession.shared.download(from: r.zip); guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw Problem("The download failed.") }
            state = .installing(r, "Checking the download…"); let dir = fm.temporaryDirectory.appendingPathComponent("ThruputUpdate-\(UUID().uuidString)"), id = Bundle.main.bundleIdentifier
            let new = try await Task.detached { () -> URL in
                try fm.createDirectory(at: dir, withIntermediateDirectories: true); let zip = dir.appendingPathComponent(Self.asset); try fm.moveItem(at: tmp, to: zip)
                if let want = r.sha256 { let got = SHA256.hash(data: try Data(contentsOf: zip, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined(); guard got == want.lowercased() else { throw Problem("The download was damaged. Try again.") } }
                try Self.run("/usr/bin/ditto", ["-x", "-k", zip.path, dir.path]); let n = dir.appendingPathComponent("Thruput.app"); guard let b = Bundle(url: n), b.bundleIdentifier == id, b.infoDictionary?["CFBundleShortVersionString"] as? String == r.version else { throw Problem("The download isn't Thruput \(r.version).") }
                try Self.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", n.path]); return n
            }.value
            state = .installing(r, "Restarting…"); Session.shared.save()
            // Runs after this process exits. The old copy is put back if the new one can't be moved into place.
            let sh = #"while kill -0 "$1" 2>/dev/null; do sleep 0.2; done; if mv "$3" "$4/old.app"; then if mv "$2" "$3"; then xattr -dr com.apple.quarantine "$3" 2>/dev/null; else mv "$4/old.app" "$3"; fi; fi; open "$3"; rm -rf "$4""#
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = ["-c", sh, "sh", "\(ProcessInfo.processInfo.processIdentifier)", new.path, app.path, dir.path]; try p.run(); NSApp.terminate(nil)
        } catch { state = .failed(error is URLError ? "The download was interrupted. Check the internet connection." : error.localizedDescription) }
    }
    static func newer(_ a: String, than b: String) -> Bool { let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }; for i in 0..<max(x.count, y.count) { let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0; if p != q { return p > q } }; return false }
    private static func run(_ t: String, _ a: [String]) throws { let p = Process(); p.executableURL = URL(fileURLWithPath: t); p.arguments = a; p.standardError = FileHandle.nullDevice; try p.run(); p.waitUntilExit(); guard p.terminationStatus == 0 else { throw Problem("The download couldn't be verified.") } }
}
