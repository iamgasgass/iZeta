import Foundation
import CommonCrypto
import Security

/// Cifratura tradizionale PKWARE ("ZipCrypto").
struct ZipCryptoCipher {
    private var k0: UInt32 = 0x12345678
    private var k1: UInt32 = 0x23456789
    private var k2: UInt32 = 0x34567890

    init(password: String) {
        for b in Self.passwordBytes(password) { updateKeys(b) }
    }

    /// Le password ZIP tradizionali sono byte: UTF-8 è la scelta più comune sui sistemi moderni.
    static func passwordBytes(_ password: String) -> [UInt8] { Array(password.utf8) }

    private mutating func updateKeys(_ c: UInt8) {
        k0 = CRC32.step(k0, c)
        k1 = (k1 &+ (k0 & 0xFF)) &* 134775813 &+ 1
        k2 = CRC32.step(k2, UInt8(truncatingIfNeeded: k1 >> 24))
    }

    private var streamByte: UInt8 {
        let t = UInt16(truncatingIfNeeded: k2 | 2)
        return UInt8(truncatingIfNeeded: (UInt32(t) &* UInt32(t ^ 1)) >> 8)
    }

    mutating func decrypt(_ data: Data) -> Data {
        var out = Data(count: data.count)
        out.withUnsafeMutableBytes { (o: UnsafeMutableRawBufferPointer) in
            data.withUnsafeBytes { (i: UnsafeRawBufferPointer) in
                for idx in 0..<i.count {
                    let p = i[idx] ^ streamByte
                    updateKeys(p)
                    o[idx] = p
                }
            }
        }
        return out
    }

    mutating func encrypt(_ data: Data) -> Data {
        var out = Data(count: data.count)
        out.withUnsafeMutableBytes { (o: UnsafeMutableRawBufferPointer) in
            data.withUnsafeBytes { (i: UnsafeRawBufferPointer) in
                for idx in 0..<i.count {
                    let p = i[idx]
                    o[idx] = p ^ streamByte
                    updateKeys(p)
                }
            }
        }
        return out
    }
}

/// Cifratura AES di WinZip (AE-1/AE-2): PBKDF2-HMAC-SHA1, AES-CTR con contatore little-endian, HMAC-SHA1 a 10 byte.
final class WinZipAES {
    enum Strength: UInt8 {
        case aes128 = 1, aes192 = 2, aes256 = 3
        var keyLength: Int { [16, 24, 32][Int(rawValue) - 1] }
        var saltLength: Int { keyLength / 2 }
    }

    let strength: Strength
    private var cryptor: CCCryptorRef?
    private var hmac = CCHmacContext()
    private var counter = [UInt8](repeating: 0, count: 16)
    private var keystream = [UInt8](repeating: 0, count: 16)
    private var keystreamPos = 16
    private let encrypting: Bool
    let passwordVerifier: [UInt8]

    /// Deriva le chiavi; `salt` va letto dall'archivio (decifratura) o generato (cifratura).
    init(password: String, salt: [UInt8], strength: Strength, encrypting: Bool) throws {
        self.strength = strength
        self.encrypting = encrypting
        let keyLen = strength.keyLength
        let total = keyLen * 2 + 2
        var derived = [UInt8](repeating: 0, count: total)
        let pw = Array(password.utf8)
        let status = pw.withUnsafeBufferPointer { pwp in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                 UnsafeRawPointer(pwp.baseAddress ?? UnsafePointer<UInt8>(bitPattern: 1)!).assumingMemoryBound(to: Int8.self),
                                 pw.count, salt, salt.count,
                                 CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 1000, &derived, total)
        }
        guard status == kCCSuccess else { throw ArchiveError.io("derivazione della chiave non riuscita") }
        let encKey = Array(derived[0..<keyLen])
        let macKey = Array(derived[keyLen..<(keyLen * 2)])
        passwordVerifier = Array(derived[(keyLen * 2)..<total])
        var ref: CCCryptorRef?
        let st = CCCryptorCreate(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode),
                                 encKey, keyLen, nil, &ref)
        guard st == kCCSuccess else { throw ArchiveError.io("inizializzazione AES non riuscita") }
        cryptor = ref
        CCHmacInit(&hmac, CCHmacAlgorithm(kCCHmacAlgSHA1), macKey, macKey.count)
    }

    deinit { if let cryptor { CCCryptorRelease(cryptor) } }

    static func randomSalt(_ strength: Strength) -> [UInt8] {
        var s = [UInt8](repeating: 0, count: strength.saltLength)
        _ = SecRandomCopyBytes(kSecRandomDefault, s.count, &s)
        return s
    }

    private func nextKeystream() {
        // contatore little-endian a 128 bit che parte da 1
        for i in 0..<16 {
            counter[i] &+= 1
            if counter[i] != 0 { break }
        }
        var moved = 0
        CCCryptorUpdate(cryptor, counter, 16, &keystream, 16, &moved)
        keystreamPos = 0
    }

    private func xor(_ data: Data) -> Data {
        var out = Data(count: data.count)
        out.withUnsafeMutableBytes { (o: UnsafeMutableRawBufferPointer) in
            data.withUnsafeBytes { (i: UnsafeRawBufferPointer) in
                for idx in 0..<i.count {
                    if keystreamPos == 16 { nextKeystream() }
                    o[idx] = i[idx] ^ keystream[keystreamPos]
                    keystreamPos += 1
                }
            }
        }
        return out
    }

    func process(_ data: Data) -> Data {
        if encrypting {
            let c = xor(data)
            c.withUnsafeBytes { CCHmacUpdate(&hmac, $0.baseAddress, c.count) }
            return c
        } else {
            data.withUnsafeBytes { CCHmacUpdate(&hmac, $0.baseAddress, data.count) }
            return xor(data)
        }
    }

    /// Codice di autenticazione (primi 10 byte di HMAC-SHA1 del testo cifrato).
    func authCode() -> [UInt8] {
        var mac = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
        CCHmacFinal(&hmac, &mac)
        return Array(mac.prefix(10))
    }
}
