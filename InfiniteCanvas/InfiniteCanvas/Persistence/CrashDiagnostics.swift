import Foundation
import MetricKit
import Observation
import UIKit

struct DiagnosticReport: Codable, Identifiable, Equatable {
    let id: UUID
    let timestamp: Date
    let kind: String
    let summary: String
    let details: String
    var isRead: Bool
}

/// Captures iPadOS crash, hang, CPU and disk-write diagnostics via Apple's `MetricKit` alongside
/// uncaught Objective-C exceptions and recent user action breadcrumbs, storing them locally so the
/// user can inspect, share or open a pre-filled GitHub Issue in one tap.
@Observable
final class CrashDiagnostics: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
    static let shared = CrashDiagnostics()
    static let githubIssuesURL = "https://github.com/fah0-dev/InfiniteCanvas/issues/new"

    private(set) var reports: [DiagnosticReport] = []
    @ObservationIgnored private let lock = NSLock()
    @ObservationIgnored private var breadcrumbs: [String] = []
    @ObservationIgnored private let directory: URL

    var unreadCount: Int {
        reports.filter { !$0.isRead }.count
    }

    private override init() {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        directory = base
            .appendingPathComponent("InfiniteCanvas", isDirectory: true)
            .appendingPathComponent("Diagnostics", isDirectory: true)
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        super.init()
        loadSavedReports()
    }

    func startMonitoring() {
        MXMetricManager.shared.add(self)
        installUncaughtExceptionHandler()
        recordBreadcrumb("App launched (\(UIDevice.current.systemName) \(UIDevice.current.systemVersion))")
    }

    func recordBreadcrumb(_ event: String) {
        let stamp = ISO8601DateFormatter().string(from: .now)
        let entry = "[\(stamp)] \(event)"
        lock.lock()
        breadcrumbs.append(entry)
        if breadcrumbs.count > 40 {
            breadcrumbs.removeFirst(breadcrumbs.count - 40)
        }
        let snapshot = breadcrumbs.joined(separator: "\n")
        lock.unlock()
        let crumbURL = directory.appendingPathComponent("last_session_breadcrumbs.txt")
        try? Data(snapshot.utf8).write(to: crumbURL, options: .atomic)
    }

    func markAllRead() {
        for index in reports.indices where !reports[index].isRead {
            reports[index].isRead = true
            persist(reports[index])
        }
    }

    func clearAll() {
        let fm = FileManager.default
        for report in reports {
            try? fm.removeItem(at: reportURL(for: report.id))
        }
        reports.removeAll()
    }

    func githubIssueURL(for report: DiagnosticReport) -> URL? {
        var components = URLComponents(string: Self.githubIssuesURL)
        let title = "[Diagnostic] \(report.kind): \(report.summary)"
        let truncatedDetails = String(report.details.prefix(3500))
        let body = """
        ### Diagnostic Summary
        - **Type:** \(report.kind)
        - **Date:** \(ISO8601DateFormatter().string(from: report.timestamp))
        - **System:** \(UIDevice.current.systemName) \(UIDevice.current.systemVersion) (\(UIDevice.current.model))

        ### Trace & Breadcrumbs
        ```
        \(truncatedDetails)
        ```
        """
        components?.queryItems = [
            URLQueryItem(name: "title", value: title),
            URLQueryItem(name: "body", value: body),
        ]
        return components?.url
    }

    // MARK: MetricKit callbacks

    nonisolated func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            let json = String(data: payload.jsonRepresentation(), encoding: .utf8) ?? "{}"
            var kinds: [String] = []
            if let crashes = payload.crashDiagnostics, !crashes.isEmpty {
                kinds.append("Crash (\(crashes.count))")
            }
            if let hangs = payload.hangDiagnostics, !hangs.isEmpty {
                kinds.append("Hang (\(hangs.count))")
            }
            if let cpu = payload.cpuExceptionDiagnostics, !cpu.isEmpty {
                kinds.append("CPU Exception (\(cpu.count))")
            }
            let kind = kinds.isEmpty ? "System Diagnostic" : kinds.joined(separator: ", ")
            let previousCrumbs = (try? String(contentsOf: directory.appendingPathComponent("last_session_breadcrumbs.txt"), encoding: .utf8)) ?? ""
            let combined = previousCrumbs.isEmpty ? json : "Recent Breadcrumbs:\n\(previousCrumbs)\n\nMetricKit Payload:\n\(json)"
            let report = DiagnosticReport(
                id: UUID(),
                timestamp: payload.timeStampEnd,
                kind: kind,
                summary: "Captured \(kind) on iPadOS",
                details: combined,
                isRead: false
            )
            persist(report)
            Task { @MainActor in
                self.reports.insert(report, at: 0)
            }
        }
    }

    // MARK: Persistence & NSException

    private func reportURL(for id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).json")
    }

    private nonisolated func persist(_ report: DiagnosticReport) {
        guard let data = try? JSONEncoder().encode(report) else { return }
        try? data.write(to: directory.appendingPathComponent("\(report.id.uuidString).json"), options: .atomic)
    }

    private func loadSavedReports() {
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return
        }
        let decoder = JSONDecoder()
        var loaded: [DiagnosticReport] = []
        for url in files where url.pathExtension == "json" {
            if let data = try? Data(contentsOf: url),
               let item = try? decoder.decode(DiagnosticReport.self, from: data) {
                loaded.append(item)
            }
        }
        reports = loaded.sorted { $0.timestamp > $1.timestamp }
    }

    private func installUncaughtExceptionHandler() {
        NSSetUncaughtExceptionHandler { exception in
            // A C callback cannot capture local variables or self.
            let dir = CrashDiagnostics.shared.directory
            let crumbsURL = dir.appendingPathComponent("last_session_breadcrumbs.txt")
            let crumbs = (try? String(contentsOf: crumbsURL, encoding: .utf8)) ?? ""
            let stack = exception.callStackSymbols.joined(separator: "\n")
            let details = """
            Exception: \(exception.name.rawValue)
            Reason: \(exception.reason ?? "Unknown")

            Breadcrumbs:
            \(crumbs)

            Call Stack:
            \(stack)
            """
            let report = DiagnosticReport(
                id: UUID(),
                timestamp: .now,
                kind: "Uncaught Exception",
                summary: "\(exception.name.rawValue): \(exception.reason ?? "")",
                details: details,
                isRead: false
            )
            if let data = try? JSONEncoder().encode(report) {
                try? data.write(to: dir.appendingPathComponent("\(report.id.uuidString).json"), options: .atomic)
            }
        }
    }
}
