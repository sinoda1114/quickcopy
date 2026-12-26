import CoreGraphics

public enum CopyMode: String, Sendable {
    case safe
    case normal
}

/// ドラッグ選択からコピー完了表示までの状態遷移。
public struct CopyTracker: Sendable {
    public enum State: Equatable, Sendable {
        case idle
        case pressed(at: CGPoint)
        case dragging
        case armed
        case awaitingCopy
        case copied
    }

    public static let dragThreshold: CGFloat = 8

    public private(set) var state: State = .idle

    public init() {}

    public mutating func leftMouseDown(at point: CGPoint) {
        state = .pressed(at: point)
    }

    public mutating func leftMouseDragged(to point: CGPoint) {
        guard case .pressed(let start) = state else {
            return
        }
        if hypot(point.x - start.x, point.y - start.y) >= Self.dragThreshold {
            state = .dragging
        }
    }

    public mutating func leftMouseUp() {
        switch state {
        case .dragging:
            state = .armed
        case .pressed:
            state = .idle
        default:
            break
        }
    }

    /// コピーを送るべき操作なら true を返す。
    public mutating func rightMouseDown(clickCount: Int, optionPressed: Bool, mode: CopyMode) -> Bool {
        guard state == .armed, clickCount == 2, mode == .normal || optionPressed else {
            return false
        }
        state = .awaitingCopy
        return true
    }

    public mutating func armExpired() {
        leave(.armed, for: .idle)
    }

    public mutating func copyConfirmed() {
        leave(.awaitingCopy, for: .copied)
    }

    public mutating func copyTimedOut() {
        leave(.awaitingCopy, for: .idle)
    }

    public mutating func feedbackEnded() {
        leave(.copied, for: .idle)
    }

    public mutating func reset() {
        state = .idle
    }

    /// 次のドラッグが始まっていたら、前のコピーのタイマーで状態を戻さない。
    private mutating func leave(_ expected: State, for next: State) {
        if state == expected {
            state = next
        }
    }
}
