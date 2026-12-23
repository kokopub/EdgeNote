import AppKit
import SwiftUI

struct SwipeToDeleteCard<Content: View>: View {
    @Binding var revealed: Bool
    let delete: () -> Void
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let actionWidth: CGFloat = 76
    private var offset: CGFloat { revealed ? -actionWidth : 0 }

    var body: some View {
        content()
            .offset(x: offset)
            .background(alignment: .trailing) {
                if revealed {
                    Button(role: .destructive, action: delete) {
                        Label("删除", systemImage: "trash")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: actionWidth)
                            .frame(maxHeight: .infinity)
                            .background(Color(nsColor: .systemRed))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("删除笔记")
                }
            }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .background(HorizontalCardGesture { delta in setRevealed(delta < 0) })
    }

    private func setRevealed(_ value: Bool) {
        guard revealed != value else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { revealed = value }
    }
}

private struct HorizontalCardGesture: NSViewRepresentable {
    let onSwipe: (CGFloat) -> Void

    func makeNSView(context: Context) -> Receiver { Receiver() }

    func updateNSView(_ view: Receiver, context: Context) { view.onSwipe = onSwipe }

    static func dismantleNSView(_ view: Receiver, coordinator: ()) { view.removeMonitor() }

    final class Receiver: NSView {
        var onSwipe: ((CGFloat) -> Void)?
        private var monitor: Any?
        private var distance: CGFloat = 0
        private var didSwipe = false
        private var mouseDown: NSPoint?
        private var mouseDragged = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            removeMonitor()
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
                guard let self else { return event }
                return handle(event)
            }
        }

        func removeMonitor() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func handle(_ event: NSEvent) -> NSEvent? {
            switch event.type {
            case .leftMouseDown:
                mouseDown = contains(event.locationInWindow, in: event.window) ? event.locationInWindow : nil
                mouseDragged = false
                return event
            case .leftMouseDragged, .leftMouseUp:
                if let start = mouseDown, event.window === window, !mouseDragged {
                    let dx = event.locationInWindow.x - start.x
                    let dy = event.locationInWindow.y - start.y
                    if abs(dx) >= 34, abs(dx) > abs(dy) {
                        mouseDragged = true
                        onSwipe?(dx)
                    }
                }
                let handled = mouseDragged
                if event.type == .leftMouseUp {
                    mouseDown = nil
                    mouseDragged = false
                }
                return handled ? nil : event
            default:
                return handleScroll(event)
            }
        }

        private func contains(_ windowPoint: NSPoint, in eventWindow: NSWindow?) -> Bool {
            guard let window, eventWindow === window else { return false }
            let point = convert(windowPoint, from: nil)
            return bounds.contains(point) && visibleRect.contains(point)
        }

        private func handleScroll(_ event: NSEvent) -> NSEvent? {
            guard let window, event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty,
                  contains(window.convertPoint(fromScreen: NSEvent.mouseLocation), in: event.window) else { return event }
            if event.phase.contains(.began) || event.phase.contains(.mayBegin) || event.phase.isEmpty {
                distance = 0
                didSwipe = false
            }
            let dx = event.scrollingDeltaX
            guard abs(dx) > abs(event.scrollingDeltaY) else { return event }
            distance += dx
            if abs(distance) >= 27, !didSwipe {
                didSwipe = true
                onSwipe?(distance)
            }
            return nil
        }
    }
}
