import AppKit
import Foundation

@MainActor
final class IconProvider: ObservableObject {
    static let shared = IconProvider()

    private var appIconCache: [String: NSImage] = [:]
    @Published private(set) var faviconCache: [String: NSImage] = [:]
    private var inFlightDomains: Set<String> = []

    private init() {}

    func appIcon(for bundleIdentifier: String) -> NSImage {
        if let cached = appIconCache[bundleIdentifier] {
            return cached
        }
        let icon: NSImage
        if let runningIcon = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first?.icon {
            icon = runningIcon
        } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) {
            icon = NSWorkspace.shared.icon(forFile: url.path)
        } else {
            icon = NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil) ?? NSImage()
        }
        icon.size = NSSize(width: 24, height: 24)
        appIconCache[bundleIdentifier] = icon
        return icon
    }

    /// Returns a cached site favicon for Chrome URLs if available, triggering an async fetch if needed.
    func favicon(for urlString: String) -> NSImage? {
        guard let url = URL(string: urlString),
              let host = url.host?.lowercased(),
              !host.isEmpty,
              host != "localhost",
              host != "127.0.0.1" else {
            return nil
        }

        if let cached = faviconCache[host] {
            return cached
        }
        if !inFlightDomains.contains(host) {
            inFlightDomains.insert(host)
            Task { [weak self] in
                await self?.fetchFavicon(for: host)
            }
        }
        return nil
    }

    private func fetchFavicon(for host: String) async {
        defer { inFlightDomains.remove(host) }
        guard let encoded = host.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let requestURL = URL(string: "https://www.google.com/s2/favicons?domain=\(encoded)&sz=64") else {
            return
        }
        var request = URLRequest(url: requestURL)
        request.timeoutInterval = 4
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let image = NSImage(data: data),
                  image.size.width > 0 else {
                return
            }
            image.size = NSSize(width: 20, height: 20)
            faviconCache[host] = image
        } catch {
            // Silently fall back to Chrome app icon when offline or blocked
        }
    }
}
