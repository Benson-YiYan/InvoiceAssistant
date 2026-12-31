import AppKit

@MainActor final class InvoiceLifecycleDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !invoiceLaunchCheck else { return .terminateNow }
        return InvoiceUpdater.shared.prepareForTermination() ? .terminateLater : .terminateNow
    }
}
