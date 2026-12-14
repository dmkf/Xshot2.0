import AppKit

enum SelectionHandle: CaseIterable {
    case topLeft, topRight, bottomRight, bottomLeft, top, right, bottom, left

    private var movesLeft: Bool { self == .topLeft || self == .left || self == .bottomLeft }
    private var movesRight: Bool { self == .topRight || self == .right || self == .bottomRight }
    private var movesTop: Bool { self == .topLeft || self == .top || self == .topRight }
    private var movesBottom: Bool { self == .bottomLeft || self == .bottom || self == .bottomRight }

    func center(in rect: CGRect) -> CGPoint {
        CGPoint(x: movesLeft ? rect.minX : (movesRight ? rect.maxX : rect.midX),
                y: movesTop ? rect.minY : (movesBottom ? rect.maxY : rect.midY))
    }

    func resized(_ rect: CGRect, by delta: CGSize, within bounds: CGRect) -> CGRect {
        let minimum = SelectionDrag.minimumSide
        let left = movesLeft ? max(bounds.minX, min(rect.maxX - minimum, rect.minX + delta.width)) : rect.minX
        let right = movesRight ? min(bounds.maxX, max(rect.minX + minimum, rect.maxX + delta.width)) : rect.maxX
        let top = movesTop ? max(bounds.minY, min(rect.maxY - minimum, rect.minY + delta.height)) : rect.minY
        let bottom = movesBottom ? min(bounds.maxY, max(rect.minY + minimum, rect.maxY + delta.height)) : rect.maxY
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    var cursor: NSCursor {
        if #available(macOS 15.0, *) {
            let position: NSCursor.FrameResizePosition
            switch self {
            case .topLeft: position = .topLeft
            case .topRight: position = .topRight
            case .bottomLeft: position = .bottomLeft
            case .bottomRight: position = .bottomRight
            case .top: position = .top
            case .bottom: position = .bottom
            case .left: position = .left
            case .right: position = .right
            }
            return .frameResize(position: position, directions: .all)
        }
        if movesLeft || movesRight { return movesTop || movesBottom ? .crosshair : .resizeLeftRight }
        return .resizeUpDown
    }
}

struct SelectionDrag {
    static let minimumSide: CGFloat = 16

    enum Action {
        case create
        case move
        case resize(SelectionHandle)
    }

    let action: Action
    let start: CGPoint
    let original: CGRect

    static func hitTest(_ point: CGPoint, in rect: CGRect, moveInside: Bool) -> Action? {
        guard rect.insetBy(dx: -8, dy: -8).contains(point) else { return nil }
        let radius = min(8, min(rect.width, rect.height) / 4)
        for handle in SelectionHandle.allCases {
            let center = handle.center(in: rect)
            if abs(point.x - center.x) <= radius, abs(point.y - center.y) <= radius {
                return .resize(handle)
            }
        }
        if !rect.insetBy(dx: 5, dy: 5).contains(point) || moveInside { return .move }
        return nil
    }

    func rect(at point: CGPoint, within bounds: CGRect) -> CGRect {
        let delta = CGSize(width: point.x - start.x, height: point.y - start.y)
        switch action {
        case .create:
            return CGRect(origin: start, size: delta).standardized
        case .move:
            return Self.moved(original, by: delta, within: bounds)
        case .resize(let handle):
            return handle.resized(original, by: delta, within: bounds)
        }
    }

    static func moved(_ rect: CGRect, by delta: CGSize, within bounds: CGRect) -> CGRect {
        let origin = CGPoint(
            x: max(bounds.minX, min(bounds.maxX - rect.width, rect.minX + delta.width)),
            y: max(bounds.minY, min(bounds.maxY - rect.height, rect.minY + delta.height))
        )
        return CGRect(origin: origin, size: rect.size)
    }
}
