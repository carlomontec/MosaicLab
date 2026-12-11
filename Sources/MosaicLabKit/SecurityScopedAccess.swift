import Foundation

/// Manages security-scoped file/folder access and persistent bookmarks across macOS and iOS/iPadOS.
public final class SecurityScopedAccessManager: @unchecked Sendable {
    public static let shared = SecurityScopedAccessManager()

    private let lock = NSLock()
    private var activeURLs: [String: URL] = [:]

    public init() {}

    /// Starts security-scoped access for `url` if not already active.
    /// Returns `true` if already tracked, if access was granted, or if the URL does not require scoping.
    @discardableResult
    public func startAccessing(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let key = url.standardizedFileURL.path

        lock.lock()
        if activeURLs[key] != nil {
            lock.unlock()
            return true
        }
        lock.unlock()

        if url.startAccessingSecurityScopedResource() {
            lock.lock()
            activeURLs[key] = url
            lock.unlock()
            return true
        }
        return false
    }

    /// Stops security-scoped access for `url` if currently tracked.
    public func stopAccessing(_ url: URL) {
        guard url.isFileURL else { return }
        let key = url.standardizedFileURL.path

        lock.lock()
        let stored = activeURLs.removeValue(forKey: key)
        lock.unlock()

        stored?.stopAccessingSecurityScopedResource()
    }

    /// Stops security-scoped access for all currently tracked URLs.
    public func stopAccessingAll() {
        lock.lock()
        let urls = Array(activeURLs.values)
        activeURLs.removeAll()
        lock.unlock()

        for url in urls {
            url.stopAccessingSecurityScopedResource()
        }
    }

    /// Creates a persistent bookmark for `url`, using security-scoped options on macOS when available.
    public func createBookmark(for url: URL, readOnly: Bool = true) -> Data? {
        guard url.isFileURL else { return nil }
        #if os(macOS)
        let scopedOptions: URL.BookmarkCreationOptions = readOnly
            ? [.withSecurityScope, .securityScopeAllowOnlyReadAccess]
            : [.withSecurityScope]
        if let data = try? url.bookmarkData(
            options: scopedOptions,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) {
            return data
        }
        return try? url.bookmarkData(
            options: [],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        #else
        if let data = try? url.bookmarkData(
            options: .minimalBookmark,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) {
            return data
        }
        return try? url.bookmarkData(
            options: [],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        #endif
    }

    /// Resolves bookmark `data` back into a file URL and staleness flag.
    public func resolveBookmark(_ data: Data) -> (url: URL, isStale: Bool)? {
        var isStale = false
        #if os(macOS)
        if let url = try? URL(
            resolvingBookmarkData: data,
            options: [.withSecurityScope],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) {
            return (url, isStale)
        }
        if let url = try? URL(
            resolvingBookmarkData: data,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) {
            return (url, isStale)
        }
        return nil
        #else
        if let url = try? URL(
            resolvingBookmarkData: data,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) {
            return (url, isStale)
        }
        return nil
        #endif
    }
}
