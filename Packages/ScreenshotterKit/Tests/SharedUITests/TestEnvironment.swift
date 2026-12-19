import Foundation

/// GitHub Actions sets `CI`. Its macOS machines are virtual (no usable GPU) and slow, so video encoding and GPU
/// rendering tests run locally instead: `make ci` and the pre-push hook run every test.
enum TestEnvironment {
    static let isHostedCI = ProcessInfo.processInfo.environment["CI"] != nil
}
