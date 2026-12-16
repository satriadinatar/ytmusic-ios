import Foundation

/// Pure-Swift RFC 3174 SHA-1 implementation so `SAPISIDHASH` works identically on Linux & iOS
/// without conditional `CryptoKit` / `CommonCrypto` imports.
public enum SHA1 {
    public static func hash(_ data: Data) -> [UInt8] {
        var bytes = [UInt8](data)
        let bitLength = UInt64(bytes.count) * 8

        bytes.append(0x80)
        while bytes.count % 64 != 56 {
            bytes.append(0x00)
        }
        for shift in stride(from: 56, through: 0, by: -8) {
            bytes.append(UInt8((bitLength >> shift) & 0xff))
        }

        var h0: UInt32 = 0x67452301
        var h1: UInt32 = 0xEFCDAB89
        var h2: UInt32 = 0x98BADCFE
        var h3: UInt32 = 0x10325476
        var h4: UInt32 = 0xC3D2E1F0

        var w = [UInt32](repeating: 0, count: 80)

        for chunkStart in stride(from: 0, to: bytes.count, by: 64) {
            for i in 0..<16 {
                let offset = chunkStart + i * 4
                w[i] = (UInt32(bytes[offset]) << 24)
                    | (UInt32(bytes[offset + 1]) << 16)
                    | (UInt32(bytes[offset + 2]) << 8)
                    | UInt32(bytes[offset + 3])
            }
            for i in 16..<80 {
                let val = w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16]
                w[i] = (val << 1) | (val >> 31)
            }

            var a = h0
            var b = h1
            var c = h2
            var d = h3
            var e = h4

            for i in 0..<80 {
                let f: UInt32
                let k: UInt32
                switch i {
                case 0..<20:
                    f = (b & c) | ((~b) & d)
                    k = 0x5A827999
                case 20..<40:
                    f = b ^ c ^ d
                    k = 0x6ED9EBA1
                case 40..<60:
                    f = (b & c) | (b & d) | (c & d)
                    k = 0x8F1BBCDC
                default:
                    f = b ^ c ^ d
                    k = 0xCA62C1D6
                }

                let temp = ((a << 5) | (a >> 27)) &+ f &+ e &+ k &+ w[i]
                e = d
                d = c
                c = (b << 30) | (b >> 2)
                b = a
                a = temp
            }

            h0 = h0 &+ a
            h1 = h1 &+ b
            h2 = h2 &+ c
            h3 = h3 &+ d
            h4 = h4 &+ e
        }

        var digest = [UInt8]()
        digest.reserveCapacity(20)
        for h in [h0, h1, h2, h3, h4] {
            digest.append(UInt8((h >> 24) & 0xff))
            digest.append(UInt8((h >> 16) & 0xff))
            digest.append(UInt8((h >> 8) & 0xff))
            digest.append(UInt8(h & 0xff))
        }
        return digest
    }

    public static func hexDigest(_ string: String) -> String {
        hash(Data(string.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }
}

/// Signed-in YouTube Music cookie session persisted in iOS Keychain.
public struct YTMAuthSession: Codable, Sendable, Equatable {
    public let cookieHeader: String
    public let sessionIndex: Int
    public let pageId: String?
    public let accountEmail: String?
    public let savedAt: Date

    public init(
        cookieHeader: String,
        sessionIndex: Int = 0,
        pageId: String? = nil,
        accountEmail: String? = nil,
        savedAt: Date = Date()
    ) {
        self.cookieHeader = cookieHeader
        self.sessionIndex = sessionIndex
        self.pageId = pageId
        self.accountEmail = accountEmail
        self.savedAt = savedAt
    }

    /// Extracts a cookie value by exact cookie name from `cookieHeader`.
    public func cookieValue(named name: String) -> String? {
        for part in cookieHeader.split(separator: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let eqIdx = trimmed.firstIndex(of: "=") else { continue }
            let key = String(trimmed[..<eqIdx])
            if key == name {
                let value = String(trimmed[trimmed.index(after: eqIdx)...])
                if !value.isEmpty { return value }
            }
        }
        return nil
    }

    /// Returns true if the cookie jar contains a valid first-party `SAPISID` cookie.
    public var hasAuthCookie: Bool {
        cookieValue(named: "SAPISID") != nil || cookieValue(named: "__Secure-1PAPISID") != nil
    }

    /// Computes the `Authorization` header (`SAPISIDHASH` / `SAPISID1PHASH` / `SAPISID3PHASH`)
    /// matching YouTube Music web clients.
    public func authorizationHeader(
        origin: String = InnerTubeClient.webOrigin,
        timestamp: Int64 = Int64(Date().timeIntervalSince1970)
    ) -> String? {
        let mappings: [(scheme: String, cookie: String)] = [
            ("SAPISIDHASH", "SAPISID"),
            ("SAPISID1PHASH", "__Secure-1PAPISID"),
            ("SAPISID3PHASH", "__Secure-3PAPISID"),
        ]

        let parts: [String] = mappings.compactMap { scheme, cookieName in
            guard let sid = cookieValue(named: cookieName) else { return nil }
            let digest = SHA1.hexDigest("\(timestamp) \(sid) \(origin)")
            return "\(scheme) \(timestamp)_\(digest)"
        }

        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: " ")
    }
}
