import AgyBarCore
import AppKit
import Foundation
import Observation

/// Main-actor observable state store driving AgyBar's status item and SwiftUI popover.
@Observable
@MainActor
final class UsageStore {
    private static let customBinaryPathKey = "AgyBar.customBinaryPath"

    private let client: AgyClient
    private var countdownTimer: Timer?
    private var copyResetTask: Task<Void, Never>?

    private(set) var snapshot: UsageSnapshot?
    private(set) var isRefreshing: Bool = false
    private(set) var errorMessage: String?
    private(set) var errorRawOutput: String?
    private(set) var now: Date = Date()
    private(set) var copiedFeedback: Bool = false

    var showSettings: Bool = false
    var customBinaryPath: String

    init(client: AgyClient = AgyClient()) {
        self.client = client
        self.customBinaryPath = UserDefaults.standard.string(forKey: Self.customBinaryPathKey) ?? ""
    }

    var isStale: Bool {
        errorMessage != nil && snapshot != nil
    }

    var rawDiagnosticsText: String? {
        if let errorRawOutput, !errorRawOutput.isEmpty {
            return errorRawOutput
        }
        return snapshot?.rawJSON
    }

    var statusIconState: StatusIconState {
        if let tightest = snapshot?.tightestRemainingFraction {
            return .quota(
                remainingFraction: tightest,
                isStale: isStale,
                hasError: errorMessage != nil
            )
        }
        if errorMessage != nil {
            return .error
        }
        return .loading
    }

    var statusTooltip: String {
        if let snapshot {
            var summary = snapshot.tooltipSummary(at: now)
            if let errorMessage {
                summary += "\nWarning: \(errorMessage)"
            }
            return summary
        }
        if let errorMessage {
            return "AgyBar — Error: \(errorMessage)"
        }
        return "AgyBar — Loading quota usage…"
    }

    func start() {
        countdownTimer?.invalidate()
        countdownTimer = Timer.scheduledTimer(withTimeInterval: 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.now = Date()
            }
        }

        let initialPath = customBinaryPath
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let cached = await self.client.loadCachedSnapshot() {
                self.snapshot = cached
            }
            await self.client.setCustomBinaryPath(initialPath)
            await self.performRefresh()
        }
    }

    func stop() {
        countdownTimer?.invalidate()
        countdownTimer = nil
        copyResetTask?.cancel()
        copyResetTask = nil
    }

    func popoverDidOpen() {
        now = Date()
        if snapshot == nil && !isRefreshing {
            refreshManual()
        }
    }

    func refreshManual() {
        Task { @MainActor [weak self] in
            await self?.performRefresh()
        }
    }

    func performRefresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        do {
            let fresh = try await client.refresh()
            snapshot = fresh
            now = Date()
            errorMessage = nil
            errorRawOutput = nil
        } catch {
            errorMessage = error.localizedDescription
            if let clientError = error as? AgyClientError, let raw = clientError.rawOutput, !raw.isEmpty {
                errorRawOutput = raw
            } else {
                errorRawOutput = await client.lastRawOutput
            }
        }
    }

    func saveCustomBinaryPath(_ path: String) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        customBinaryPath = trimmed
        if trimmed.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.customBinaryPathKey)
        } else {
            UserDefaults.standard.set(trimmed, forKey: Self.customBinaryPathKey)
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.client.setCustomBinaryPath(trimmed.isEmpty ? nil : trimmed)
            await self.performRefresh()
        }
    }

    func copyRawOutputToPasteboard() {
        guard let text = rawDiagnosticsText, !text.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)

        copiedFeedback = true
        copyResetTask?.cancel()
        copyResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            self?.copiedFeedback = false
        }
    }

    func openBinaryPathSettings() {
        showSettings = true
    }

    func quitApp() {
        NSApp.terminate(nil)
    }
}
