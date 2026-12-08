import Foundation
import Testing
@testable import PlayerCore

// Task 1.5: HMAC-SHA256 over the remote log body (header `X-Player-Sig`), pure Swift.

@Test func logSignatureMatchesKnownVector() {
    // RFC 4231, test case 2.
    let sig = LogSignature.sign(body: Data("what do ya want for nothing?".utf8), secret: "Jefe")
    #expect(sig == "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843")
    // SHA-256 of "abc" (FIPS 180-2) and of the empty input, so the hash itself is checked too.
    #expect(LogSignature.hex(SHA256Digest.hash(Data("abc".utf8)))
            == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    #expect(LogSignature.hex(SHA256Digest.hash(Data()))
            == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    // RFC 4231, test case 6: key longer than one block (131 bytes of 0xaa).
    let longKey = LogSignature.mac(body: Data("Test Using Larger Than Block-Size Key - Hash Key First".utf8),
                                   key: Data(repeating: 0xaa, count: 131))
    #expect(LogSignature.hex(longKey) == "60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54")
}

@Test func logSignatureChangesWithBody() {
    let secret = "nur-ein-test-geheimnis"
    let a = LogSignature.sign(body: Data(#"[{"m":"eins"}]"#.utf8), secret: secret)
    let b = LogSignature.sign(body: Data(#"[{"m":"zwei"}]"#.utf8), secret: secret)
    #expect(a != b)
    #expect(a.count == 64 && a == a.lowercased())
    #expect(LogSignature.sign(body: Data(#"[{"m":"eins"}]"#.utf8), secret: "anderes") != a)
    #expect(LogSignature.verify(body: Data(#"[{"m":"eins"}]"#.utf8), secret: secret, signature: a))
    #expect(LogSignature.verify(body: Data(#"[{"m":"eins"}]"#.utf8), secret: secret, signature: a.uppercased()))
    #expect(!LogSignature.verify(body: Data(#"[{"m":"zwei"}]"#.utf8), secret: secret, signature: a))
    #expect(!LogSignature.verify(body: Data(), secret: secret, signature: ""))
    #expect(LogSignature.header == "X-Player-Sig")
}

// Wave 2 task 7 (SEC-07): the receiver proves the shared secret, log bodies carry a signed timestamp.
// Same fixed vectors as tools/tests/test_logcollector.py (secret "test-secret", nonce 00…01, time 1700000000, body "x").
private let vectorSecret = "test-secret"
private let vectorNonce = "00000000000000000000000000000001"

@Test func testReceiverProofMatchesPythonVector() {
    #expect(LogSignature.receiverProof(nonce: vectorNonce, secret: vectorSecret)
            == "4a891876d9ce6cb8c6f940bda8903640f9662a4fa3110f3ca1c0aa47bdef5141")
}

@Test func testTimedSignatureMatchesPythonVector() {
    #expect(LogSignature.sign(body: Data("x".utf8), time: 1_700_000_000, secret: vectorSecret)
            == "f1ac4aec8b629f439a61389f8e9a336d7b3d069a2d62816f12c27864d1e849cb")
    // The timestamp is part of the signature: same body, other second, other signature.
    #expect(LogSignature.sign(body: Data("x".utf8), time: 1_700_000_001, secret: vectorSecret)
            != LogSignature.sign(body: Data("x".utf8), time: 1_700_000_000, secret: vectorSecret))
}

@Test func logSignatureNonceIs32LowercaseHex() {
    let a = LogSignature.newNonce(), b = LogSignature.newNonce()
    #expect(a.count == 32 && b.count == 32 && a != b)
    #expect(a.allSatisfy { "0123456789abcdef".contains($0) })
}

@Test func logSignatureAcceptsOnlyAValidReceiverProof() {
    let proof = LogSignature.receiverProof(nonce: vectorNonce, secret: vectorSecret)
    let ok = "HTTP/1.0 200 OK\r\nServer: x\r\nx-receiver-proof: \(proof.uppercased())\r\nContent-Length: 0\r\n\r\n"
    #expect(LogSignature.receiverConfirmed(response: Data(ok.utf8), nonce: vectorNonce, secret: vectorSecret))
    // Wrong secret, other nonce, missing header, non-200 status, empty answer.
    #expect(!LogSignature.receiverConfirmed(response: Data(ok.utf8), nonce: vectorNonce, secret: "anderes"))
    #expect(!LogSignature.receiverConfirmed(response: Data(ok.utf8), nonce: "0" + vectorNonce.dropLast(), secret: vectorSecret))
    let missing = "HTTP/1.0 200 OK\r\nContent-Length: 0\r\n\r\n"
    #expect(!LogSignature.receiverConfirmed(response: Data(missing.utf8), nonce: vectorNonce, secret: vectorSecret))
    let notFound = "HTTP/1.0 404 Not Found\r\n\(LogSignature.proofHeader): \(proof)\r\n\r\n"
    #expect(!LogSignature.receiverConfirmed(response: Data(notFound.utf8), nonce: vectorNonce, secret: vectorSecret))
    #expect(!LogSignature.receiverConfirmed(response: Data(), nonce: vectorNonce, secret: vectorSecret))
    #expect(LogSignature.nonceHeader == "X-Player-Nonce" && LogSignature.timeHeader == "X-Player-Time"
            && LogSignature.proofHeader == "X-Receiver-Proof")
}
