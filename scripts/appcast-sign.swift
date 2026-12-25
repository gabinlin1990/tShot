#!/usr/bin/env swift
// appcast.json 签名工具（Ed25519 / CryptoKit，零第三方依赖）。
// 用法：
//   swift scripts/appcast-sign.swift generate-key <私钥文件路径>
//     生成新密钥对：私钥写入文件（0600），stdout 打印可嵌入 App 的公钥（base64）
//   swift scripts/appcast-sign.swift public-key <私钥文件路径>
//     从私钥推导公钥（base64）
//   swift scripts/appcast-sign.swift sign <私钥文件路径> <签名原文文件路径>
//     对原文做 Ed25519 签名，stdout 打印签名（base64）
import Foundation
import CryptoKit

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func readTrimmed(_ path: String) -> String {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
        fail("读不到文件：\(path)")
    }
    return text.trimmingCharacters(in: .whitespacesAndNewlines)
}

func loadPrivateKey(_ path: String) -> Curve25519.Signing.PrivateKey {
    let encoded = readTrimmed(path)
    guard let raw = Data(base64Encoded: encoded),
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else {
        fail("私钥格式非法（需要 base64 编码的 32 字节 Ed25519 私钥）：\(path)")
    }
    return key
}

let args = CommandLine.arguments
guard args.count >= 3 else {
    fail("用法：appcast-sign.swift generate-key <key-file> | public-key <key-file> | sign <key-file> <payload-file>")
}

switch args[1] {
case "generate-key":
    let keyPath = args[2]
    let keyURL = URL(fileURLWithPath: keyPath)
    guard !FileManager.default.fileExists(atPath: keyPath) else {
        fail("私钥文件已存在（不会覆盖）：\(keyPath)")
    }
    let key = Curve25519.Signing.PrivateKey()
    do {
        try FileManager.default.createDirectory(at: keyURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try (key.rawRepresentation.base64EncodedString() + "\n")
            .write(to: keyURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyPath)
    } catch {
        fail("写入私钥失败：\(error.localizedDescription)")
    }
    print(key.publicKey.rawRepresentation.base64EncodedString())
case "public-key":
    let key = loadPrivateKey(args[2])
    print(key.publicKey.rawRepresentation.base64EncodedString())
case "sign":
    guard args.count >= 4 else { fail("sign 需要私钥路径与原文文件路径") }
    let key = loadPrivateKey(args[2])
    let payload: Data
    do {
        payload = try Data(contentsOf: URL(fileURLWithPath: args[3]))
    } catch {
        fail("读不到签名原文：\(args[3])（\(error.localizedDescription)）")
    }
    do {
        let signature = try key.signature(for: payload)
        print(signature.base64EncodedString())
    } catch {
        fail("签名失败：\(error.localizedDescription)")
    }
default:
    fail("未知命令：\(args[1])")
}
