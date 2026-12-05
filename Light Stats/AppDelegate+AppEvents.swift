import AppKit
import Combine
import SwiftUI

extension AppDelegate {

    @objc func handleApplicationActivated(_ notification: Notification) {
        guard let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              application.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        featureRegistry.handleApplicationActivated(application.processIdentifier)
    }

    @objc func handleScreenParametersChanged() {
        featureRegistry.handleScreenParametersChanged()
    }

    @objc func handleFinderMenuActionFailed(_ notification: Notification) {
        let message = notification.userInfo?["message"] as? String ?? "findermenu.toast.actionFailed".localized
        ToastCenter.shared.show(message: message, systemImage: "exclamationmark.triangle.fill", tint: .orange, duration: 3)
    }

    func observeCleaningMode() {
        CleaningModeViewModel.shared.$isActive
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isActive in
                guard let self else { return }
                if isActive {
                    self.closePanel()
                }
                self.featureRegistry.setSuspended(isActive, reason: "cleaningMode")
            }
            .store(in: &cancellables)
    }

    @objc func handleFinderMenuFilePanelWillPresent() {
        featureRegistry.setSuspended(true, reason: "finderFilePanel")
    }

    @objc func handleFinderMenuFilePanelDidDismiss() {
        featureRegistry.setSuspended(false, reason: "finderFilePanel")
    }
}
