import SwiftUI

/// The parts of a tab that can be dragged into a different order. Declare the cases
/// in the default order.
protocol TabElement: RawRepresentable<String>, CaseIterable, Identifiable, Hashable {
    /// Where the user's order is saved.
    static var orderKey: String { get }

    /// Whether a line separates this from the element above it (nil when it's first).
    func isDivided(from previous: Self?) -> Bool
}

extension TabElement {
    var id: String { rawValue }

    /// The saved order, with any element it predates put after the one it follows by default.
    static func order(from saved: String) -> [Self] {
        var order: [Self] = []
        for element in saved.split(separator: ",").compactMap({ Self(rawValue: String($0)) })
        where !order.contains(element) {
            order.append(element)
        }
        var previous: Self?
        for element in allCases {
            if !order.contains(element) {
                let index = previous.flatMap { order.firstIndex(of: $0) }
                order.insert(element, at: index.map { $0 + 1 } ?? 0)
            }
            previous = element
        }
        return order
    }
}

/// A tab's elements, stacked in an order the user sets by dragging them.
struct RearrangeableStack<Element: TabElement, Content: View>: View {
    let isShown: (Element) -> Bool
    let content: (Element) -> Content

    @EnvironmentObject var settings: SettingsManager
    @State private var drag: ElementDrag?
    @GestureState private var gestureActive = false
    @State private var heights: [Element: CGFloat] = [:]
    @State private var scrollAnchor = ScrollViewAnchor.Box()

    init(_ type: Element.Type, isShown: @escaping (Element) -> Bool = { _ in true },
         @ViewBuilder content: @escaping (Element) -> Content) {
        self.isShown = isShown
        self.content = content
    }

    var body: some View {
        let elements = visibleElements
        let slots = slots(for: elements)
        let newSlots = drag.map { self.slots(for: rearranged(elements, by: $0)) } ?? slots
        VStack(spacing: 0) {
            ForEach(elements) { element in
                let slot = slots[element] ?? Slot()
                let newSlot = newSlots[element] ?? slot
                let isDragged = drag?.element == element
                content(element)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights[element] = $0 }
                    .background {
                        if isDragged {
                            RoundedRectangle(cornerRadius: 8)
                                .fill(Color(nsColor: .windowBackgroundColor))
                                .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
                                .padding(-6)
                        }
                    }
                    .offset(y: isDragged ? drag?.offset ?? 0 : newSlot.top - slot.top)
                    .gesture(dragGesture(element))
                    .padding(.top, slot.gap)
                    // Dividers stay with the slots, so they never move with the pointer
                    .background(alignment: .top) {
                        if newSlot.isDivided {
                            Divider()
                                .offset(y: slot.gap - Slot.dividerInset + newSlot.top - slot.top)
                        }
                    }
                    .zIndex(isDragged ? 1 : 0)
            }
        }
        .coordinateSpace(.named(Self.space))
        .background(ScrollViewAnchor(box: scrollAnchor))
        // Also covers a drag that's cancelled, which never reports an end
        .onChange(of: gestureActive) { _, active in
            if !active { finishDrag() }
        }
        .task(id: drag?.element) {
            while !Task.isCancelled, let drag, drag.settledOffset == nil {
                scrollWhileDragging()
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    private var visibleElements: [Element] {
        settings.elementOrder(Element.self).filter(isShown)
    }

    // MARK: - Layout

    /// Where an element sits in the stack.
    private struct Slot {
        static var spacing: CGFloat { 12 }
        /// From the top of a divider to the element below it.
        static var dividerInset: CGFloat { spacing + 1 }

        var gap: CGFloat = 0
        var top: CGFloat = 0
        var isDivided = false
    }

    private func slots(for elements: [Element]) -> [Element: Slot] {
        var slots: [Element: Slot] = [:]
        var y: CGFloat = 0
        var previous: Element?
        for element in elements {
            let isDivided = element.isDivided(from: previous)
            let gap = (previous == nil ? 0 : Slot.spacing) + (isDivided ? Slot.dividerInset : 0)
            y += gap
            slots[element] = Slot(gap: gap, top: y, isDivided: isDivided)
            y += heights[element] ?? 0
            previous = element
        }
        return slots
    }

    private func rearranged(_ elements: [Element], by drag: ElementDrag) -> [Element] {
        guard elements.contains(drag.element) else { return elements }
        var result = elements.filter { $0 != drag.element }
        result.insert(drag.element, at: min(drag.target, result.count))
        return result
    }

    // MARK: - Dragging

    private static var space: String { "rearrangeable" }
    private static var landingTime: TimeInterval { 0.15 }

    /// An element being dragged. The others keep their places until it lands, and are
    /// only offset to make room, so nothing lays out again under the pointer.
    private struct ElementDrag {
        let element: Element
        let startY: CGFloat
        var pointerY: CGFloat
        /// Position among the visible elements where it would land.
        var target: Int
        /// Set once released, while it slides into place.
        var settledOffset: CGFloat?

        var offset: CGFloat { settledOffset ?? pointerY - startY }
    }

    private func dragGesture(_ element: Element) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.space))
            .updating($gestureActive) { _, active, _ in active = true }
            .onChanged { value in
                if drag == nil, let index = visibleElements.firstIndex(of: element) {
                    drag = ElementDrag(element: element, startY: value.startLocation.y,
                                       pointerY: value.location.y, target: index)
                }
                guard drag?.element == element else { return }
                movePointer(to: value.location.y)
            }
    }

    private func movePointer(to y: CGFloat) {
        guard let current = drag, current.settledOffset == nil else { return }
        drag?.pointerY = y

        // It trades places with a neighbor once its edge is well into it: halfway, or
        // 40 points into a tall one (a full process list is thousands of points tall)
        let elements = visibleElements
        let slots = slots(for: elements)
        guard let start = elements.firstIndex(of: current.element), let slot = slots[current.element] else { return }
        let top = slot.top + y - current.startY
        let bottom = top + (heights[current.element] ?? 0)
        var target = start
        for (index, element) in elements.enumerated() {
            let height = heights[element] ?? 0
            let otherTop = slots[element]?.top ?? 0
            let depth = min(height / 2, 40)
            if index < start, top < otherTop + height - depth { target -= 1 }
            if index > start, bottom > otherTop + depth { target += 1 }
        }
        if target != current.target {
            withAnimation(.easeInOut(duration: 0.15)) { drag?.target = target }
        }
    }

    private func finishDrag() {
        guard let current = drag, current.settledOffset == nil else { return }
        let elements = visibleElements
        let newElements = rearranged(elements, by: current)
        guard let start = slots(for: elements)[current.element]?.top,
              let end = slots(for: newElements)[current.element]?.top else { drag = nil; return }
        withAnimation(.easeOut(duration: Self.landingTime)) { drag?.settledOffset = end - start }
        // Timed, rather than using withAnimation's completion: that's never called when
        // some views are in the stack (the Weather tab's), which left the drag stuck
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.landingTime + 0.02) {
            // Everything is already where the new order puts it, so swap without animating
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                if newElements != elements {
                    // Hidden elements keep their places
                    var next = newElements.makeIterator()
                    let order = settings.elementOrder(Element.self)
                    settings.setElementOrder(order.map { elements.contains($0) ? next.next() ?? $0 : $0 })
                }
                drag = nil
            }
        }
    }

    /// Scroll when an element is dragged to the top or bottom edge.
    private func scrollWhileDragging() {
        guard let current = drag, current.settledOffset == nil, let view = scrollAnchor.view,
              let scroll = view.enclosingScrollView, let document = scroll.documentView else { return }
        let visible = scroll.contentView.bounds
        let y = view.convert(NSPoint(x: 0, y: current.pointerY), to: document).y
        let margin: CGFloat = 30
        let past = y < visible.minY + margin ? y - (visible.minY + margin)
            : y > visible.maxY - margin ? y - (visible.maxY - margin) : 0
        guard past != 0 else { return }
        let limit = max(document.frame.height - visible.height, 0)
        let newY = min(max(visible.minY + min(max(past / 4, -10), 10), 0), limit)
        let delta = newY - visible.minY
        guard abs(delta) > 0.1 else { return }
        scroll.contentView.scroll(to: NSPoint(x: visible.minX, y: newY))
        scroll.reflectScrolledClipView(scroll.contentView)
        movePointer(to: current.pointerY + delta)  // the elements moved under the pointer
    }
}

// MARK: - Scroll View Anchor

/// An invisible view behind the stack, for reaching the NSScrollView it's in.
private struct ScrollViewAnchor: NSViewRepresentable {
    final class Box {
        weak var view: NSView?
    }

    private final class AnchorView: NSView {
        override var isFlipped: Bool { true }  // y down, like SwiftUI
    }

    let box: Box

    func makeNSView(context: Context) -> NSView {
        let view = AnchorView()
        box.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}
