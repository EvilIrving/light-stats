//
//  UpdateService.swift
//  Light Stats
//
//  自研更新器的执行层（actor 隔离）：检查 GitHub 最新发布、下载 DMG、
//  三重安全校验（codesign 验签 + spctl 验公证 + 校验 Team ID），再把新 .app
//  暂存并写一个脱离进程的替换脚本——主进程退出后由脚本完成替换并重启。
//
//  设计红线：自动改写自身二进制，必须确认下载产物确由本团队签名+公证，
//  否则一律拒绝安装。
//

import Foundation
import CryptoKit
import os
import Darwin

actor UpdateService {

    /// 面向用户的公开仓库（About 与官网均指向此处）。
    static let repo = "EvilIrving/light-stats"
    /// 本团队的 Developer ID Team ID，校验下载产物归属。
    static let expectedTeamID = "QZZ878S3NS"

    private let logger = AppLogger(category: "Update", mirrorsToJournal: false)

    enum UpdateError: LocalizedError {
        case network
        case noRelease
        case download
        case mountFailed
        case appNotFound
        case destinationNotWritable
        case verificationFailed(String)

        var errorDescription: String? {
            switch self {
            case .network: return "update.error.network".localized
            case .noRelease: return "update.error.noRelease".localized
            case .download: return "update.error.download".localized
            case .destinationNotWritable: return "update.error.location".localized
            case .mountFailed, .appNotFound: return "update.error.install".localized
            case .verificationFailed(let detail):
                return "update.error.verification".localized + " (\(detail))"
            }
        }
    }

    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    // MARK: - 检查最新版本

    /// R2 渠道优先（`latest-stable.json` / `latest-beta.json`，Cloudflare CDN 边缘）；
    /// 失败时回退 GitHub Releases API，保证单点故障不阻塞更新。
    func fetchLatest(includePrereleases: Bool = false) async throws -> ReleaseInfo {
        if let release = try? await fetchLatestFromR2(includePrereleases: includePrereleases) {
            return release
        }
        return try await fetchLatestFromGitHub(includePrereleases: includePrereleases)
    }

    /// R2 标记文件：`includePrereleases == true` 读 beta 通道，否则读 stable 通道。
    private func fetchLatestFromR2(includePrereleases: Bool) async throws -> ReleaseInfo {
        let marker = includePrereleases ? "latest-beta.json" : "latest-stable.json"
        let endpoint = "\(ReleaseInfo.r2BaseURL.absoluteString)/\(marker)"
        guard let url = URL(string: endpoint) else { throw UpdateError.network }
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let release = ReleaseInfo(manifest: data) else { throw UpdateError.noRelease }
        return release
    }

    /// GitHub Releases：`includePrereleases == true` 打 `/releases` 列表并接受 prerelease；
    /// 否则打 `/releases/latest`，GitHub 天然只回稳定版。
    private func fetchLatestFromGitHub(includePrereleases: Bool) async throws -> ReleaseInfo {
        let path = includePrereleases ? "releases?per_page=20" : "releases/latest"
        let endpoint = "https://api.github.com/repos/\(Self.repo)/\(path)"
        guard let url = URL(string: endpoint) else { throw UpdateError.network }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw UpdateError.noRelease
            }
            let release = includePrereleases
                ? ReleaseInfo.first(fromListJSON: data, allowPrerelease: true)
                : ReleaseInfo(json: data)
            guard let release else { throw UpdateError.noRelease }
            return release
        } catch let error as UpdateError {
            throw error
        } catch {
            throw UpdateError.network
        }
    }

    // MARK: - 下载（带进度，0...1）

    func download(_ release: ReleaseInfo, onProgress: @Sendable @escaping (Double) -> Void) async throws -> URL {
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("LightStatsUpdate-\(UUID().uuidString).dmg")
        do {
            let (stream, response) = try await session.bytes(from: release.downloadURL)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw UpdateError.download
            }
            let total = response.expectedContentLength
            FileManager.default.createFile(atPath: destination.path, contents: nil)
            let handle = try FileHandle(forWritingTo: destination)
            defer { try? handle.close() }

            var buffer = Data()
            buffer.reserveCapacity(64 * 1024)
            var received: Int64 = 0
            for try await byte in stream {
                buffer.append(byte)
                if buffer.count >= 64 * 1024 {
                    try handle.write(contentsOf: buffer)
                    received += Int64(buffer.count)
                    buffer.removeAll(keepingCapacity: true)
                    if total > 0 { onProgress(min(1.0, Double(received) / Double(total))) }
                }
            }
            if !buffer.isEmpty { try handle.write(contentsOf: buffer) }
            onProgress(1.0)
            if let sha256URL = release.sha256URL {
                try await verifySHA256(of: destination, against: sha256URL)
            }
            return destination
        } catch {
            try? FileManager.default.removeItem(at: destination)
            if let updateError = error as? UpdateError { throw updateError }
            throw UpdateError.download
        }
    }

    /// R2 通道附带 `<DMG>.sha256` 校验文件；比对不通过视为下载产物损坏，拒绝进入安装流程。
    private func verifySHA256(of file: URL, against remoteURL: URL) async throws {
        do {
            let (data, response) = try await session.data(from: remoteURL)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let line = String(data: data, encoding: .utf8)?
                      .split(separator: "\n").first,
                  let expected = line.split(separator: " ").first else {
                throw UpdateError.verificationFailed("sha256-unavailable")
            }
            let handle = try FileHandle(forReadingFrom: file)
            let digest = SHA256.hash(data: try handle.readToEnd() ?? Data())
            let actual = digest.map { String(format: "%02x", $0) }.joined()
            handle.closeFile()
            guard actual == String(expected) else {
                throw UpdateError.verificationFailed("sha256-mismatch")
            }
        } catch let error as UpdateError {
            throw error
        } catch {
            throw UpdateError.verificationFailed("sha256-unavailable")
        }
    }

    // MARK: - 挂载 + 三重校验 + 暂存

    /// 挂载 DMG，定位 .app，做三重安全校验，把新 app ditto 到独立暂存目录后卸载 DMG。
    /// 返回暂存的 .app 路径，供 `installAndRelaunch` 使用。
    func verifyAndStage(dmgURL: URL, expectedVersion: SemanticVersion) async throws -> URL {
        let mountPoint = FileManager.default.temporaryDirectory
            .appendingPathComponent("LightStatsMount-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)

        let attach = await run("/usr/bin/hdiutil", [
            "attach", dmgURL.path, "-nobrowse", "-noautoopen", "-readonly", "-quiet",
            "-mountpoint", mountPoint.path
        ])
        guard attach.status == 0 else {
            try? FileManager.default.removeItem(at: dmgURL)
            throw UpdateError.mountFailed
        }

        do {
            guard let mountedApp = locateApp(in: mountPoint) else { throw UpdateError.appNotFound }
            try await verifySignature(of: mountedApp)
            guard let bundle = Bundle(url: mountedApp),
                  bundle.bundleIdentifier == Bundle.main.bundleIdentifier,
                  let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                  SemanticVersion(version) == expectedVersion else {
                throw UpdateError.verificationFailed("bundle-identity-or-version")
            }

            let stagingDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("LightStatsStage-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            let staged = stagingDir.appendingPathComponent(mountedApp.lastPathComponent)
            let copy = await run("/usr/bin/ditto", [mountedApp.path, staged.path])
            guard copy.status == 0 else { throw UpdateError.verificationFailed("ditto") }
            await detach(mountPoint: mountPoint, dmgURL: dmgURL)
            return staged
        } catch {
            await detach(mountPoint: mountPoint, dmgURL: dmgURL)
            throw error
        }
    }

    /// 三重校验：codesign 验签 + spctl 验公证（Gatekeeper）+ Team ID 必须匹配。
    private func verifySignature(of app: URL) async throws {
        let verify = await run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
        guard verify.status == 0 else {
            throw UpdateError.verificationFailed(verify.status == -2 ? "codesign-timeout" : "codesign")
        }

        let assess = await run("/usr/sbin/spctl", ["--assess", "--type", "execute", "--verbose=2", app.path])
        guard assess.status == 0 else {
            throw UpdateError.verificationFailed(assess.status == -2 ? "notarization-timeout" : "notarization")
        }

        let display = await run("/usr/bin/codesign", ["--display", "--verbose=4", app.path])
        let info = display.stderr + display.stdout
        guard display.status == 0,
              info.contains("TeamIdentifier=\(Self.expectedTeamID)") else {
            throw UpdateError.verificationFailed("team-id")
        }
        logger.info("Update verified: signature + notarization + team id OK")
    }

    private func detach(mountPoint: URL, dmgURL: URL) async {
        _ = await run("/usr/bin/hdiutil", ["detach", mountPoint.path, "-force", "-quiet"])
        try? FileManager.default.removeItem(at: dmgURL)
        try? FileManager.default.removeItem(at: mountPoint)
    }

    private func locateApp(in directory: URL) -> URL? {
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil)) ?? []
        return contents.first { $0.pathExtension == "app" }
    }

    // MARK: - 替换并重启

    /// Reject read-only DMGs, App Translocation and unwritable installations before downloading.
    func validateDestination(_ destination: URL) throws {
        let parent = destination.deletingLastPathComponent()
        let values = try parent.resourceValues(forKeys: [.volumeIsReadOnlyKey])
        guard values.volumeIsReadOnly != true,
              !destination.pathComponents.contains("AppTranslocation"),
              !destination.lastPathComponent.hasPrefix(".LightStatsUpdate."),
              FileManager.default.isWritableFile(atPath: parent.path),
              FileManager.default.isWritableFile(atPath: destination.path) else {
            throw UpdateError.destinationNotWritable
        }
    }

    /// The installer writes a durable outcome before reopening either the new or restored app.
    func installAndRelaunch(stagedApp: URL, destination: URL, resultURL: URL, ownership: FileHandle) throws {
        try validateDestination(destination)
        try UpdateInstallerService.launch(stagedApp: stagedApp, destination: destination, resultURL: resultURL, ownership: ownership)
        DiagnosticLogService.record(category: "update", action: "installerLaunched")
        logger.info("Installer launched; terminating to let it swap the bundle")
    }

    // MARK: - 进程小工具

    /// 执行系统校验命令时不能无限等待 Gatekeeper 或网络服务。
    /// 输出写入临时文件，避免子进程输出填满 Pipe 后互相等待。
    private func run(
        _ launchPath: String,
        _ arguments: [String],
        timeout: Duration = .seconds(45)
    ) async -> (status: Int32, stdout: String, stderr: String) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: launchPath)
        task.arguments = arguments
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("LightStatsUpdate-\(UUID().uuidString).out")
        let errorURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("LightStatsUpdate-\(UUID().uuidString).err")
        FileManager.default.createFile(atPath: outputURL.path, contents: nil)
        FileManager.default.createFile(atPath: errorURL.path, contents: nil)

        do {
            let output = try FileHandle(forWritingTo: outputURL)
            let error = try FileHandle(forWritingTo: errorURL)
            task.standardOutput = output
            task.standardError = error
            try task.run()

            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: timeout)
            while task.isRunning && clock.now < deadline {
                try? await Task.sleep(for: .milliseconds(100))
            }
            var timedOut = false
            if task.isRunning {
                timedOut = true
                task.terminate()
                let killDeadline = clock.now.advanced(by: .seconds(1))
                while task.isRunning && clock.now < killDeadline {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                if task.isRunning { kill(task.processIdentifier, SIGKILL) }
            }
            task.waitUntilExit()
            try? output.close()
            try? error.close()

            let stdout = (try? String(contentsOf: outputURL, encoding: .utf8)) ?? ""
            let stderr = (try? String(contentsOf: errorURL, encoding: .utf8)) ?? ""
            let status: Int32 = timedOut ? -2 : task.terminationStatus
            try? FileManager.default.removeItem(at: outputURL)
            try? FileManager.default.removeItem(at: errorURL)
            return (status, stdout, timedOut ? "process timed out" : stderr)
        } catch {
            try? FileManager.default.removeItem(at: outputURL)
            try? FileManager.default.removeItem(at: errorURL)
            return (-1, "", "\(error)")
        }
    }
}
