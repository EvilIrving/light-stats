//
//  DiagnosticReportExporter.swift
//  Light Stats
//

import AppKit
import Foundation
import UniformTypeIdentifiers

/// Presents the macOS save dialog and error alert for support-report export at the UI boundary.
@MainActor
enum DiagnosticReportExporter {
    static func export(settings: [String: String]) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = DiagnosticReportService.suggestedFilename()
        panel.allowedContentTypes = [.zip]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                do {
                    let reportURL = try await DiagnosticReportService.shared.createReport(
                        at: url,
                        settings: settings
                    )
                    NSWorkspace.shared.activateFileViewerSelecting([reportURL])
                } catch {
                    let nsError = error as NSError
                    DiagnosticLogService.record(
                        level: .error,
                        category: "diagnostics",
                        action: "exportFailed",
                        fields: [
                            "errorDomain": nsError.domain,
                            "errorCode": String(nsError.code)
                        ]
                    )
                    let alert = NSAlert()
                    alert.messageText = "settings.diagnosticReport.failed".localized
                    alert.informativeText = error.localizedDescription
                    alert.alertStyle = .warning
                    alert.addButton(withTitle: "settings.ok".localized)
                    alert.runModal()
                }
            }
        }
    }
}
