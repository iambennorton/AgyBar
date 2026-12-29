import AppKit
import Observation
import SwiftUI

/// Thin AppKit bridge owning the `NSStatusItem` and `NSPopover` hosting SwiftUI's `PopoverView`.
@MainActor
final class StatusBarController: NSObject, NSPopoverDelegate {
    private let store: UsageStore
    private let statusItem: NSStatusItem
    private let popover: NSPopover
    private var isShutDown = false

    init(store: UsageStore) {
        self.store = store
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        self.popover = NSPopover()
        super.init()

        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self

        let hostingController = NSHostingController(rootView: PopoverView(store: store))
        hostingController.sizingOptions = .preferredContentSize
        popover.contentViewController = hostingController

        if let button = statusItem.button {
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageOnly
        }

        observeStore()
    }

    func shutdown() {
        isShutDown = true
        popover.performClose(nil)
        NSStatusBar.system.removeStatusItem(statusItem)
    }

    @objc
    private func togglePopover(_ sender: AnyObject?) {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            NSApp.activate()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            store.popoverDidOpen()
        }
    }

    private func observeStore() {
        guard !isShutDown else { return }

        withObservationTracking {
            let iconState = store.statusIconState
            let tooltip = store.statusTooltip
            if let button = statusItem.button {
                button.image = StatusIconRenderer.render(state: iconState)
                button.toolTip = tooltip
            }
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observeStore()
            }
        }
    }
}
