import Foundation

struct LinkMetadata: Codable, Sendable {
    let url: String
    let title: String
    let siteName: String
    let description: String
    let imageUrl: String?
    let faviconDataUrl: String?
    let fetchedAt: Date

    func toDictionary() -> [String: Any] {
        var dict: [String: Any] = [
            "url": url,
            "title": title,
            "siteName": siteName,
            "description": description
        ]
        if let imageUrl, !imageUrl.isEmpty {
            dict["imageUrl"] = imageUrl
        }
        if let faviconDataUrl, !faviconDataUrl.isEmpty {
            dict["faviconDataUrl"] = faviconDataUrl
        }
        return dict
    }
}

/// 原生网页元信息抓取与磁盘缓存引擎（供 Notion 风格「提及」与「书签卡片」秒级展示）
actor LinkMetadataService {
    static let shared = LinkMetadataService()

    private var memoryCache: [String: LinkMetadata] = [:]
    private var inFlightTasks: [String: Task<LinkMetadata, Never>] = [:]
    private let cacheFileURL: URL
    private let session: URLSession
    private var loadedFromDisk = false

    private init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = caches.appendingPathComponent("ObsidianNotes", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.cacheFileURL = dir.appendingPathComponent("link-metadata-v1.json")

        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 6.5
        config.timeoutIntervalForResource = 8.0
        config.httpMaximumConnectionsPerHost = 4
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.httpAdditionalHeaders = [
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15",
            "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
            "Accept-Language": "zh-CN,zh;q=0.9,en;q=0.8"
        ]
        self.session = URLSession(configuration: config)
    }

    func fetch(rawURL: String) async -> LinkMetadata {
        loadCacheIfNeeded()

        let normalized = Self.normalizeURLString(rawURL)
        if let cached = memoryCache[normalized],
           Date().timeIntervalSince(cached.fetchedAt) < 7 * 24 * 3600 {
            let fixed = Self.normalizeTwitterMetadata(cached)
            if fixed.title != cached.title || fixed.siteName != cached.siteName {
                memoryCache[normalized] = fixed
                saveCacheToDisk()
            }
            return fixed
        }

        if let existingTask = inFlightTasks[normalized] {
            return await existingTask.value
        }

        let task = Task<LinkMetadata, Never> { [session] in
            await Self.performFetch(normalizedURL: normalized, session: session)
        }
        inFlightTasks[normalized] = task
        let result = await task.value
        inFlightTasks.removeValue(forKey: normalized)

        memoryCache[normalized] = result
        saveCacheToDisk()
        return result
    }

    private func loadCacheIfNeeded() {
        guard !loadedFromDisk else { return }
        loadedFromDisk = true
        guard let data = try? Data(contentsOf: cacheFileURL),
              let decoded = try? JSONDecoder().decode([String: LinkMetadata].self, from: data) else {
            return
        }
        memoryCache = decoded
    }

    private func saveCacheToDisk() {
        // 控制缓存最多保留最近 400 条，防止文件无限膨胀
        if memoryCache.count > 400 {
            let sortedKeys = memoryCache.sorted { $0.value.fetchedAt > $1.value.fetchedAt }.prefix(300).map(\.key)
            let keep = Set(sortedKeys)
            memoryCache = memoryCache.filter { keep.contains($0.key) }
        }
        if let data = try? JSONEncoder().encode(memoryCache) {
            try? data.write(to: cacheFileURL, options: .atomic)
        }
    }

    static func normalizeURLString(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("://") {
            return trimmed
        }
        return "https://\(trimmed)"
    }

    private static func performFetch(normalizedURL: String, session: URLSession) async -> LinkMetadata {
        guard let url = URL(string: normalizedURL) ?? normalizedURL.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap({ URL(string: $0) }) else {
            return LinkMetadata(
                url: normalizedURL,
                title: normalizedURL,
                siteName: "",
                description: "",
                imageUrl: nil,
                faviconDataUrl: nil,
                fetchedAt: Date()
            )
        }

        let host = cleanHost(from: url)
        var pageTitle = ""
        var siteName = ""
        var desc = ""
        var imageUrl: String? = nil
        var iconCandidateURLs: [URL] = []

        var req = URLRequest(url: url)
        req.timeoutInterval = 6.5

        if let (data, response) = try? await session.data(for: req) {
            let finalURL = response.url ?? url
            let cappedData = data.count > 262_144 ? data.prefix(262_144) : data[...]
            let html = decodeHTML(Data(cappedData))

            if !html.isEmpty {
                pageTitle = firstNonEmpty([
                    extractMetaContent(html: html, key: "og:title"),
                    extractMetaContent(html: html, key: "twitter:title"),
                    extractTitleTag(html: html)
                ])
                siteName = firstNonEmpty([
                    extractMetaContent(html: html, key: "og:site_name"),
                    extractMetaContent(html: html, key: "application-name")
                ])
                desc = firstNonEmpty([
                    extractMetaContent(html: html, key: "og:description"),
                    extractMetaContent(html: html, key: "twitter:description"),
                    extractMetaContent(html: html, key: "description")
                ])

                let rawImage = firstNonEmpty([
                    extractMetaContent(html: html, key: "og:image"),
                    extractMetaContent(html: html, key: "twitter:image"),
                    extractMetaContent(html: html, key: "twitter:image:src")
                ])
                if !rawImage.isEmpty, let resolvedImg = resolveRelativeURL(rawImage, base: finalURL) {
                    imageUrl = resolvedImg.absoluteString
                }

                for iconHref in extractIconHrefs(html: html) {
                    if let resolvedIcon = resolveRelativeURL(iconHref, base: finalURL) {
                        iconCandidateURLs.append(resolvedIcon)
                    }
                }
            }

            if let originFavicon = URL(string: "\(finalURL.scheme ?? "https")://\(finalURL.host ?? host)/favicon.ico") {
                iconCandidateURLs.append(originFavicon)
            }
        } else if let originFavicon = URL(string: "\(url.scheme ?? "https")://\(url.host ?? host)/favicon.ico") {
            iconCandidateURLs.append(originFavicon)
        }

        // 兜底高清晰度 Favicon 服务
        if let hostForFav = url.host,
           let gFav = URL(string: "https://www.google.com/s2/favicons?domain=\(hostForFav)&sz=64") {
            iconCandidateURLs.append(gFav)
        }

        let faviconDataUrl = await fetchFirstValidFaviconDataURL(candidates: iconCandidateURLs, session: session)

        let cleanTitle = cleanWhitespace(decodeHTMLEntities(pageTitle))
        let cleanSite = cleanWhitespace(decodeHTMLEntities(siteName))
        let cleanDesc = cleanWhitespace(decodeHTMLEntities(desc))

        // 如果标题是类似 "文章名 - 站点名"，站点名缺失时可保留干净域名
        let finalSiteName = cleanSite.isEmpty ? host : cleanSite
        let finalTitle = cleanTitle.isEmpty ? friendlyFallbackTitle(url: url, host: host) : cleanTitle

        let meta = LinkMetadata(
            url: normalizedURL,
            title: finalTitle,
            siteName: finalSiteName,
            description: cleanDesc,
            imageUrl: imageUrl,
            faviconDataUrl: faviconDataUrl,
            fetchedAt: Date()
        )
        return normalizeTwitterMetadata(meta)
    }

    private static func isTwitterHost(_ urlString: String) -> Bool {
        guard let host = URL(string: urlString)?.host?.lowercased() else { return false }
        let stripped = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        return stripped == "x.com" || stripped == "twitter.com" || stripped == "mobile.x.com" || stripped == "mobile.twitter.com"
    }

    private static func normalizeTwitterMetadata(_ meta: LinkMetadata) -> LinkMetadata {
        guard isTwitterHost(meta.url) else { return meta }
        let t = meta.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let s = meta.siteName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let newTitle = (t.isEmpty || t == "x" || t == "x.com" || t == "twitter.com") ? "Twitter" : meta.title
        let newSite = (s.isEmpty || s == "x" || s == "x.com" || s == "twitter.com") ? "Twitter" : meta.siteName
        if newTitle == meta.title && newSite == meta.siteName {
            return meta
        }
        return LinkMetadata(
            url: meta.url,
            title: newTitle,
            siteName: newSite,
            description: meta.description,
            imageUrl: meta.imageUrl,
            faviconDataUrl: meta.faviconDataUrl,
            fetchedAt: meta.fetchedAt
        )
    }

    private static func fetchFirstValidFaviconDataURL(candidates: [URL], session: URLSession) async -> String? {
        var seen: Set<String> = []
        for candidate in candidates {
            guard seen.insert(candidate.absoluteString).inserted else { continue }
            var req = URLRequest(url: candidate)
            req.timeoutInterval = 3.5
            guard let (data, resp) = try? await session.data(for: req),
                  let http = resp as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  data.count > 40, data.count < 260_000 else {
                continue
            }
            let mime = (http.mimeType ?? "").lowercased()
            let resolvedMime: String
            if mime.hasPrefix("image/") {
                resolvedMime = mime
            } else if candidate.pathExtension.lowercased() == "svg" {
                resolvedMime = "image/svg+xml"
            } else if candidate.pathExtension.lowercased() == "png" {
                resolvedMime = "image/png"
            } else if candidate.pathExtension.lowercased() == "ico" {
                resolvedMime = "image/x-icon"
            } else if isLikelyImageBytes(data) {
                resolvedMime = "image/png"
            } else {
                continue
            }
            return "data:\(resolvedMime);base64,\(data.base64EncodedString())"
        }
        return nil
    }

    private static func isLikelyImageBytes(_ data: Data) -> Bool {
        let bytes = [UInt8](data.prefix(8))
        guard bytes.count >= 4 else { return false }
        // PNG / JPEG / GIF / ICO / WEBP / SVG
        if bytes[0] == 0x89 && bytes[1] == 0x50 { return true }
        if bytes[0] == 0xFF && bytes[1] == 0xD8 { return true }
        if bytes[0] == 0x47 && bytes[1] == 0x49 { return true }
        if bytes[0] == 0x00 && bytes[1] == 0x00 && bytes[2] == 0x01 && bytes[3] == 0x00 { return true }
        if bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46 { return true }
        if let str = String(data: data.prefix(64), encoding: .utf8), str.contains("<svg") { return true }
        return false
    }

    private static func decodeHTML(_ data: Data) -> String {
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        let gbkEncoding = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        if let gbk = String(data: data, encoding: String.Encoding(rawValue: gbkEncoding)) {
            return gbk
        }
        return String(data: data, encoding: .isoLatin1) ?? ""
    }

    private static func extractMetaContent(html: String, key: String) -> String {
        let escaped = NSRegularExpression.escapedPattern(for: key)
        let patterns = [
            #"<meta[^>]+(?:property|name)\s*=\s*["']\#(escaped)["'][^>]+content\s*=\s*["']([^"']+)["'][^>]*>"#,
            #"<meta[^>]+content\s*=\s*["']([^"']+)["'][^>]+(?:property|name)\s*=\s*["']\#(escaped)["'][^>]*>"#
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) {
                let ns = html as NSString
                if let match = regex.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)),
                   match.numberOfRanges > 1 {
                    let val = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !val.isEmpty { return val }
                }
            }
        }
        return ""
    }

    private static func extractTitleTag(html: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"<title[^>]*>(.*?)</title>"#, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return ""
        }
        let ns = html as NSString
        if let match = regex.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)),
           match.numberOfRanges > 1 {
            return ns.substring(with: match.range(at: 1))
        }
        return ""
    }

    private static func extractIconHrefs(html: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"<link\b[^>]*>"#, options: [.caseInsensitive]) else {
            return []
        }
        let ns = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        var appleIcons: [String] = []
        var normalIcons: [String] = []

        for m in matches {
            let tag = ns.substring(with: m.range)
            let lower = tag.lowercased()
            guard lower.contains("rel="), lower.contains("icon") else { continue }
            if let hrefRegex = try? NSRegularExpression(pattern: #"href\s*=\s*["']([^"']+)["']"#, options: [.caseInsensitive]),
               let hm = hrefRegex.firstMatch(in: tag, range: NSRange(location: 0, length: (tag as NSString).length)),
               hm.numberOfRanges > 1 {
                let href = (tag as NSString).substring(with: hm.range(at: 1))
                if lower.contains("apple-touch-icon") {
                    appleIcons.append(href)
                } else {
                    normalIcons.append(href)
                }
            }
        }
        return appleIcons + normalIcons
    }

    private static func resolveRelativeURL(_ raw: String, base: URL) -> URL? {
        let cleaned = decodeHTMLEntities(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("//") {
            return URL(string: "\(base.scheme ?? "https"):\(cleaned)")
        }
        return URL(string: cleaned, relativeTo: base)?.absoluteURL
    }

    private static func cleanHost(from url: URL) -> String {
        let host = (url.host ?? "").lowercased()
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    private static func friendlyFallbackTitle(url: URL, host: String) -> String {
        let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if path.isEmpty {
            return host.isEmpty ? url.absoluteString : host
        }
        let last = path.components(separatedBy: "/").last ?? path
        let decoded = last.removingPercentEncoding ?? last
        return decoded.isEmpty ? host : decoded
    }

    private static func firstNonEmpty(_ items: [String]) -> String {
        items.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? ""
    }

    private static func cleanWhitespace(_ text: String) -> String {
        text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func decodeHTMLEntities(_ text: String) -> String {
        var s = text
        let named: [(String, String)] = [
            ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"),
            ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"),
            ("&nbsp;", " "), ("&mdash;", "—"), ("&ndash;", "–"),
            ("&middot;", "·"), ("&hellip;", "…")
        ]
        for (entity, char) in named {
            s = s.replacingOccurrences(of: entity, with: char)
        }
        // 处理数字实体 &#x...; 与 &#...;
        if let regex = try? NSRegularExpression(pattern: #"&#(x?[0-9a-fA-F]+);"#) {
            let ns = s as NSString
            let matches = regex.matches(in: s, range: NSRange(location: 0, length: ns.length))
            for m in matches.reversed() {
                let codeStr = ns.substring(with: m.range(at: 1))
                let value: UInt32?
                if codeStr.lowercased().hasPrefix("x") {
                    value = UInt32(codeStr.dropFirst(), radix: 16)
                } else {
                    value = UInt32(codeStr, radix: 10)
                }
                if let value, let scalar = UnicodeScalar(value) {
                    s = (s as NSString).replacingCharacters(in: m.range, with: String(scalar))
                }
            }
        }
        return s
    }
}
