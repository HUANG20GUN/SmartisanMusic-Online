import CommonCrypto
import Foundation

/// 网易云 weapi 请求体加密（AES-CBC 双层 + RSA 无填充）。
///
/// 常量与算法全部照抄安卓版 `NetEaseWeapi.kt`：
/// - 第一次 AES 用固定 presetKey，第二次用每次随机的 16 位 secretKey；
/// - encSecKey 是 secretKey 反转后的裸 RSA（e=65537），结果补零到 256 位十六进制。
enum Weapi {
    static let iv = "0102030405060708"
    static let presetKey = "0CoJUm6Qyw8W8jud"
    static let base62 = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
    /// 1024 位模数取自安卓 NetEaseWeapi 里那串 X.509 公钥（MIGfMA0GCSq...）的模数部分。
    static let modulusHex =
        "E0B509F6259DF8642DBC35662901477DF22677EC152B5FF68ACE615BB7B725152B3AB17A876AEA8A5A" +
        "A76D2E417629EC4EE341F56135FCCF695280104E0312ECBDA92557C93870114AF6C9D05C4F7F0C3685" +
        "B7A46BEE255932575CCE10B424D813CFE4875D3E82047B97DDEF52741D546B8E289DC6935B3ECE04" +
        "62DB0A22B8E7"

    static func encrypt(_ json: String) -> (params: String, encSecKey: String) {
        let secretKey = randomSecretKey()
        let first = aesCBC(text: json, key: presetKey)
        let paramsData = aesCBC(data: first, key: secretKey)
        let params = String(data: paramsData, encoding: .utf8) ?? ""
        let encSecKey = rsaNoPadding(String(secretKey.reversed()))
        return (params: params, encSecKey: encSecKey)
    }

    static func randomSecretKey() -> String {
        var key = ""
        let chars = Array(base62)
        for _ in 0 ..< 16 {
            key.append(chars[Int.random(in: 0 ..< chars.count)])
        }
        return key
    }

    // MARK: - AES

    static func aesCBC(text: String, key: String) -> Data {
        aesCBC(data: Data(text.utf8), key: key)
    }

    /// AES/CBC/PKCS7，输出 Base64 文本的 Data（调用方会再当字节做第二层）。
    static func aesCBC(data: Data, key: String) -> Data {
        let encrypted = aesRaw(data, key: key)
        return Data(encrypted.base64EncodedString().utf8)
    }

    private static func aesRaw(_ data: Data, key: String) -> Data {
        let keyBytes = Array(key.utf8)
        let ivBytes = Array(iv.utf8)
        guard keyBytes.count == 16, ivBytes.count == 16 else { return Data() }
        var outLength = 0
        var out = Data(count: data.count + kCCBlockSizeAES128)
        let outCapacity = out.count
        let status: CCCryptorStatus = out.withUnsafeMutableBytes { outPtr in
            data.withUnsafeBytes { dataPtr in
                keyBytes.withUnsafeBytes { keyPtr in
                    ivBytes.withUnsafeBytes { ivPtr in
                        CCCrypt(
                            CCOperation(kCCEncrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyPtr.baseAddress, keyBytes.count,
                            ivPtr.baseAddress,
                            dataPtr.baseAddress, data.count,
                            outPtr.baseAddress, outCapacity,
                            &outLength
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else { return Data() }
        out.removeSubrange(outLength ..< out.count)
        return out
    }

    // MARK: - RSA（无填充，自己做 modPow）

    static func rsaNoPadding(_ message: String) -> String {
        let bytes = Array(message.utf8)
        var block = [UInt8](repeating: 0, count: 128 - bytes.count)
        block.append(contentsOf: bytes)
        let encrypted = modPow(block, exponent: 65537, modulusHex: modulusHex)
        return encrypted.map { String(format: "%02x", $0) }.joined()
    }

    /// message 必须正好 128 字节（大端），返回 128 字节。
    static func modPow(_ message: [UInt8], exponent: UInt32, modulusHex: String) -> [UInt8] {
        let n = limbsFromHex(modulusHex)                  // 32 个小端 UInt32
        var base = limbsFromBytes(message)                // 32 个小端 UInt32
        var result = [UInt32](repeating: 0, count: n.count)
        result[0] = 1
        var e = exponent
        while e > 0 {
            if e & 1 == 1 {
                result = mulMod(result, base, n)
            }
            base = mulMod(base, base, n)
            e >>= 1
        }
        return bytesFromLimbs(result)
    }

    // 32 limb 小端表示
    private static func limbsFromHex(_ hex: String) -> [UInt32] {
        var bytes = [UInt8]()
        var index = hex.startIndex
        while index < hex.endIndex, let next = hex.index(index, offsetBy: 2, limitedBy: hex.endIndex) {
            bytes.append(UInt8(hex[index ..< next], radix: 16) ?? 0)
            index = next
        }
        return limbsFromBytes(bytes)
    }

    /// 大端字节 → 32 个小端 UInt32
    private static func limbsFromBytes(_ bytes: [UInt8]) -> [UInt32] {
        var padded = bytes
        if padded.count < 128 {
            padded = [UInt8](repeating: 0, count: 128 - padded.count) + padded
        }
        var limbs = [UInt32](repeating: 0, count: 32)
        for i in 0 ..< 32 {
            let start = padded.count - (i + 1) * 4
            if start < 0 { break }
            var value: UInt32 = 0
            for j in 0 ..< 4 {
                value = (value << 8) | UInt32(padded[start + j])
            }
            limbs[i] = value
        }
        return limbs
    }

    private static func bytesFromLimbs(_ limbs: [UInt32]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: limbs.count * 4)
        for i in 0 ..< limbs.count {
            let value = limbs[limbs.count - 1 - i]
            out[i * 4] = UInt8((value >> 24) & 0xFF)
            out[i * 4 + 1] = UInt8((value >> 16) & 0xFF)
            out[i * 4 + 2] = UInt8((value >> 8) & 0xFF)
            out[i * 4 + 3] = UInt8(value & 0xFF)
        }
        return out
    }

    private static func mulMod(_ a: [UInt32], _ b: [UInt32], _ m: [UInt32]) -> [UInt32] {
        let product = multiply(a, b)          // 64 limb 小端
        return reduce(product, m)
    }

    private static func multiply(_ a: [UInt32], _ b: [UInt32]) -> [UInt32] {
        var result = [UInt64](repeating: 0, count: a.count + b.count)
        for i in 0 ..< a.count {
            var carry: UInt64 = 0
            for j in 0 ..< b.count {
                let current = result[i + j] + UInt64(a[i]) * UInt64(b[j]) + carry
                result[i + j] = current & 0xFFFF_FFFF
                carry = current >> 32
            }
            var k = i + b.count
            while carry > 0 && k < result.count {
                let current = result[k] + carry
                result[k] = current & 0xFFFF_FFFF
                carry = current >> 32
                k += 1
            }
        }
        return result.map { UInt32($0) }
    }

    /// 二进制模约简：逐位从高到低把被除数移进余数，余数够大就减一次模数。
    private static func reduce(_ value: [UInt32], _ modulus: [UInt32]) -> [UInt32] {
        let limbCount = modulus.count                 // 32
        var remainder = [UInt32](repeating: 0, count: limbCount + 1)
        let totalBits = value.count * 32
        for bit in stride(from: totalBits - 1, through: 0, by: -1) {
            // remainder <<= 1
            var carry: UInt32 = 0
            for i in 0 ..< remainder.count {
                let shifted = (remainder[i] << 1) | carry
                carry = remainder[i] >> 31
                remainder[i] = shifted
            }
            let limb = value[bit / 32]
            if (limb >> UInt32(bit % 32)) & 1 == 1 {
                remainder[0] |= 1
            }
            if compare(remainder, modulus) >= 0 {
                remainder = subtract(remainder, modulus)
            }
        }
        return Array(remainder.prefix(limbCount))
    }

    /// 比较小端 limb 数组，返回 -1/0/1
    private static func compare(_ a: [UInt32], _ b: [UInt32]) -> Int {
        let count = max(a.count, b.count)
        var i = count - 1
        while i >= 0 {
            let left = i < a.count ? a[i] : 0
            let right = i < b.count ? b[i] : 0
            if left != right { return left > right ? 1 : -1 }
            i -= 1
        }
        return 0
    }

    /// a - b（要求 a >= b），小端
    private static func subtract(_ a: [UInt32], _ b: [UInt32]) -> [UInt32] {
        var result = a
        var borrow: Int64 = 0
        for i in 0 ..< result.count {
            let right = i < b.count ? Int64(b[i]) : 0
            var value = Int64(result[i]) - right - borrow
            if value < 0 {
                value += 1 << 32
                borrow = 1
            } else {
                borrow = 0
            }
            result[i] = UInt32(truncatingIfNeeded: value)
        }
        return result
    }
}
