import Foundation

public enum DebianMirror {
    public static let fallback = "deb.debian.org"
    public static let candidates = [fallback, "ftp.acc.umu.se", "ftp.de.debian.org", "ftp.uk.debian.org", "ftp.us.debian.org"]

    public static func fastest(candidates: [String] = candidates, timeout: TimeInterval = 6) -> String {
        let results = Results()
        let group = DispatchGroup()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: config)
        for host in candidates {
            guard let url = URL(string: "http://\(host)/debian/ls-lR.gz") else { continue }
            var request = URLRequest(url: url)
            request.setValue("bytes=0-1048575", forHTTPHeaderField: "Range")
            let start = Date()
            group.enter()
            session.dataTask(with: request) { data, response, _ in
                defer { group.leave() }
                guard let data, data.count > 100_000, ((response as? HTTPURLResponse)?.statusCode ?? 0) / 100 == 2 else { return }
                results.record(host, Double(data.count) / max(Date().timeIntervalSince(start), 0.001))
            }.resume()
        }
        _ = group.wait(timeout: .now() + timeout + 1)
        session.invalidateAndCancel()
        return results.best ?? fallback
    }

    private final class Results: @unchecked Sendable {
        private let lock = NSLock()
        private var speeds: [String: Double] = [:]

        func record(_ host: String, _ bytesPerSecond: Double) {
            lock.lock(); speeds[host] = bytesPerSecond; lock.unlock()
        }

        var best: String? {
            lock.lock(); defer { lock.unlock() }
            return speeds.max { $0.value < $1.value }?.key
        }
    }
}
