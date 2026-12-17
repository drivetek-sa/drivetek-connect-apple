import AppKit
import Combine
import CryptoKit
import Darwin
import Foundation
import os.log

#if os(macOS)
/// Installs the latest Drivetek Connect CLI (`drivetek-connect`) into /usr/local/bin, where
/// its install script (get-cli.sh) puts it. Like that script, it takes the latest GitHub
/// release of drivetek-sa/drivetek-connect-cli, downloads this Mac's asset and checks it
/// against the release's SHA256SUMS. macOS asks for an administrator's password when that
/// directory isn't writable, as Windows asks through UAC and Linux through polkit.
final class CLIInstaller: ObservableObject {
    static let shared = CLIInstaller()

    enum Phase: Equatable {
        case confirm
        case installing
        case done
        case error(String)
    }

    @Published private(set) var phase: Phase = .confirm
    @Published private(set) var isInstalled = false

    static let installDirectory = "/usr/local/bin"
    static let binaryName = "drivetek-connect"
    private static let releaseAPIURL = URL(
        string: "https://api.github.com/repos/drivetek-sa/drivetek-connect-cli/releases/latest")!
    private static let releaseDownloadURL = "https://github.com/drivetek-sa/drivetek-connect-cli/releases/download"
    private static let checksumsAsset = "SHA256SUMS"
    private static let userAgent = "drivetek-connect-macos-cli-installer"

    private static let logger: DrivetekConnectLog = {
        let subsystem = Bundle.main.bundleIdentifier ?? "sa.drivetek.connect"
        return DrivetekConnectLog(subsystem: subsystem, category: "CLIInstaller")
    }()

    private init() {
        refreshInstalled()
    }

    var isInstalling: Bool { phase == .installing }

    /// Starts the window over at the confirmation, unless an install is running.
    func resetForPresentation() {
        if phase != .installing {
            phase = .confirm
        }
    }

    func refreshInstalled() {
        isInstalled = Self.findInstalledCLI() != nil
    }

    func install() {
        guard phase != .installing else { return }
        phase = .installing
        os_log("Starting CLI install", log: Self.logger, type: .info)

        Task {
            do {
                try await Self.performInstall()
                phase = .done
            } catch CLIInstallError.cancelled {
                os_log("CLI install cancelled", log: Self.logger, type: .info)
                phase = .confirm
            } catch {
                os_log(
                    "Failed to install the CLI: %{public}@",
                    log: Self.logger, type: .error, error.localizedDescription)
                phase = .error(error.localizedDescription)
            }
            refreshInstalled()
        }
    }

    // MARK: - Detection

    /// The drivetek-connect binary a new terminal would find, if any. Apps launch with
    /// a minimal PATH, so this looks where a login shell's PATH would: the
    /// directories in /etc/paths and /etc/paths.d, plus common user and
    /// Homebrew directories.
    nonisolated static func findInstalledCLI() -> String? {
        let fm = FileManager.default
        var dirs: [String] = [installDirectory, "/opt/homebrew/bin"]
        var pathFiles = ["/etc/paths"]
        if let entries = try? fm.contentsOfDirectory(atPath: "/etc/paths.d") {
            pathFiles += entries.sorted().map { "/etc/paths.d/\($0)" }
        }
        for file in pathFiles {
            guard let contents = try? String(contentsOfFile: file, encoding: .utf8) else { continue }
            dirs += contents.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        }
        let home = fm.homeDirectoryForCurrentUser.path
        dirs += ["\(home)/.local/bin", "\(home)/bin", "\(home)/go/bin"]
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            dirs += path.split(separator: ":").map(String.init)
        }

        for dir in dirs {
            let candidate = (dir as NSString).appendingPathComponent(binaryName)
            if fm.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    // MARK: - Install

    private static func performInstall() async throws {
        let asset = "drivetek-connect_darwin_\(isAppleSilicon() ? "arm64" : "amd64")"
        let release = try await latestRelease()
        let base = "\(releaseDownloadURL)/\(release.tag)"
        guard let url = URL(string: "\(base)/\(asset)"),
            let sumsURL = URL(string: "\(base)/\(checksumsAsset)")
        else {
            throw CLIInstallError.message("Couldn't build the download URL for CLI \(release.version).")
        }
        let sums = try await fetchChecksums(sumsURL)
        guard let digest = sums[asset], isSHA256Hex(digest) else {
            throw CLIInstallError.message(
                "CLI \(release.version) has no published checksum for \(asset).")
        }
        os_log(
            "Installing CLI %{public}@ from %{public}@",
            log: logger, type: .info, release.version, url.absoluteString)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("drivetek-connect-cli-install-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let downloaded = tempDir.appendingPathComponent(binaryName)
        try await download(url, to: downloaded)
        try verifyChecksum(downloaded, expected: digest)
        try checkMachO(downloaded)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: downloaded.path)
        removexattr(downloaded.path, "com.apple.quarantine", 0)

        try installBinary(from: downloaded)
        os_log(
            "Installed CLI %{public}@ at %{public}@/%{public}@",
            log: logger, type: .info, release.version, installDirectory, binaryName)
    }

    /// Copies the binary into place: directly when this user can write to
    /// /usr/local/bin, otherwise as root after an administrator authenticates.
    private static func installBinary(from source: URL) throws {
        let fm = FileManager.default
        let target = URL(fileURLWithPath: installDirectory).appendingPathComponent(binaryName)

        if fm.isWritableFile(atPath: installDirectory) {
            // Copy beside the target, then swap it in, so the target is never half written.
            let staged = URL(fileURLWithPath: installDirectory)
                .appendingPathComponent(".\(binaryName)-\(UUID().uuidString)")
            do {
                try fm.copyItem(at: source, to: staged)
                if fm.fileExists(atPath: target.path) {
                    _ = try fm.replaceItemAt(target, withItemAt: staged)
                } else {
                    try fm.moveItem(at: staged, to: target)
                }
                return
            } catch {
                try? fm.removeItem(at: staged)
                throw CLIInstallError.message("Failed to install \(target.path): \(error.localizedDescription)")
            }
        }

        let command =
            "/bin/mkdir -p \(shellQuote(installDirectory)) && "
            + "/usr/bin/install -m 0755 \(shellQuote(source.path)) \(shellQuote(target.path))"
        try runAsAdministrator(command)
    }

    /// Runs a shell command as root. macOS shows its standard password prompt
    /// on behalf of this app.
    private static func runAsAdministrator(_ command: String) throws {
        do {
            try AdministratorShell.run(command, prompt: "Drivetek Connect wants to install the Drivetek Connect CLI.")
        } catch AdministratorShell.Failure.canceled {
            throw CLIInstallError.cancelled
        } catch AdministratorShell.Failure.failed(let message) {
            throw CLIInstallError.message(message)
        }
    }

    private static func shellQuote(_ value: String) -> String {
        AdministratorShell.quote(value)
    }

    // MARK: - Release

    private struct Release {
        /// The release's tag, as it appears in download URLs.
        let tag: String
        /// The tag without a leading "v", for messages.
        let version: String
    }

    private struct ReleaseResponse: Decodable {
        let tag_name: String
    }

    private static func latestRelease() async throws -> Release {
        var request = URLRequest(url: releaseAPIURL)
        request.timeoutInterval = 15
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw CLIInstallError.message("Failed to get the latest CLI release: \(error.localizedDescription)")
        }
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw CLIInstallError.message(
                http.statusCode == 404
                    ? "The Drivetek Connect CLI has no release yet."
                    : "GitHub returned \(http.statusCode) for the latest CLI release.")
        }
        let body: ReleaseResponse
        do {
            body = try JSONDecoder().decode(ReleaseResponse.self, from: data)
        } catch {
            throw CLIInstallError.message("Failed to read the latest CLI release.")
        }

        // Only characters that can't change the shape of the download URL.
        let tag = body.tag_name
        let allowed = CharacterSet(charactersIn: "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz._+-")
        guard !tag.isEmpty, tag.unicodeScalars.allSatisfy(allowed.contains) else {
            throw CLIInstallError.message("GitHub returned an invalid CLI release tag.")
        }
        return Release(tag: tag, version: tag.hasPrefix("v") ? String(tag.dropFirst()) : tag)
    }

    /// The release's SHA256SUMS (`<sha256>  <file>` lines, as sha256sum writes them), by file.
    private static func fetchChecksums(_ url: URL) async throws -> [String: String] {
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw CLIInstallError.message("Failed to download the CLI checksums: \(error.localizedDescription)")
        }
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw CLIInstallError.message("CLI checksums download failed with \(http.statusCode).")
        }
        var sums: [String: String] = [:]
        for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            guard fields.count == 2 else { continue }
            var name = fields[1].trimmingCharacters(in: .whitespaces)
            if name.hasPrefix("*") { name.removeFirst() }  // sha256sum's binary mode marker
            sums[name] = fields[0].lowercased()
        }
        return sums
    }

    private static func isSHA256Hex(_ value: String) -> Bool {
        value.count == 64 && value.allSatisfy { $0.isHexDigit }
    }

    private static func verifyChecksum(_ url: URL, expected: String) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard actual == expected else {
            throw CLIInstallError.message(
                "The downloaded CLI doesn't match its published checksum; it may be corrupted or tampered with.")
        }
    }

    private static func download(_ url: URL, to destination: URL) async throws {
        var request = URLRequest(url: url)
        request.timeoutInterval = 300
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let tempURL: URL
        let response: URLResponse
        do {
            (tempURL, response) = try await URLSession.shared.download(for: request)
        } catch {
            throw CLIInstallError.message("Failed to download the CLI: \(error.localizedDescription)")
        }
        defer { try? FileManager.default.removeItem(at: tempURL) }
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw CLIInstallError.message("CLI download failed with \(http.statusCode).")
        }
        try FileManager.default.moveItem(at: tempURL, to: destination)
    }

    /// Rejects a download that isn't a macOS executable, such as an error page.
    private static func checkMachO(_ url: URL) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let magic = try handle.read(upToCount: 4) ?? Data()
        let known: Set<Data> = [
            Data([0xCF, 0xFA, 0xED, 0xFE]),  // 64-bit Mach-O
            Data([0xCA, 0xFE, 0xBA, 0xBE]),  // universal binary
        ]
        guard known.contains(magic) else {
            throw CLIInstallError.message("The downloaded CLI isn't a macOS executable.")
        }
    }

    /// True on Apple silicon, including when this app runs under Rosetta.
    private static func isAppleSilicon() -> Bool {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("hw.optional.arm64", &value, &size, nil, 0) == 0 && value == 1
    }
}

enum CLIInstallError: LocalizedError {
    case cancelled
    case message(String)

    var errorDescription: String? {
        switch self {
        case .cancelled: return "The install was cancelled."
        case .message(let message): return message
        }
    }
}
#endif
