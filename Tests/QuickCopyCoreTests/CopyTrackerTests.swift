import CoreGraphics
import QuickCopyCore
import Testing

@Suite struct CopyTrackerTests {
    private func armed() -> CopyTracker {
        var tracker = CopyTracker()
        drag(&tracker)
        return tracker
    }

    private func drag(_ tracker: inout CopyTracker) {
        tracker.leftMouseDown(at: .zero)
        tracker.leftMouseDragged(to: CGPoint(x: 50, y: 0))
        tracker.leftMouseUp()
    }

    private func trigger(_ tracker: inout CopyTracker, clicks: Int = 2, option: Bool = false, mode: CopyMode = .normal) -> Bool {
        tracker.rightMouseDown(clickCount: clicks, optionPressed: option, mode: mode)
    }

    @Test("ドラッグ後の右ダブルクリックで1回だけコピーする")
    func copiesOnceAfterDrag() {
        var tracker = armed()
        #expect(!trigger(&tracker, clicks: 1))
        #expect(trigger(&tracker))
        #expect(!trigger(&tracker))
    }

    @Test("しきい値未満の移動は選択とみなさない", arguments: [(7.9, false), (8.0, true)])
    func dragThreshold(distance: Double, copies: Bool) {
        var tracker = CopyTracker()
        tracker.leftMouseDown(at: CGPoint(x: 100, y: 100))
        tracker.leftMouseDragged(to: CGPoint(x: 100, y: 100 + distance))
        tracker.leftMouseUp()
        #expect(trigger(&tracker) == copies)
    }

    @Test("安全モードは Option を押したときだけコピーし、押し忘れても待機を続ける")
    func safeModeRequiresOption() {
        var tracker = armed()
        #expect(!trigger(&tracker, mode: .safe))
        #expect(trigger(&tracker, option: true, mode: .safe))
    }

    @Test("時間切れの後はコピーしない")
    func expires() {
        var tracker = armed()
        tracker.armExpired()
        #expect(!trigger(&tracker))
    }

    @Test("待機中のクリックで選択を外したらコピーしない")
    func clickCancelsArmedCopy() {
        var tracker = armed()
        tracker.leftMouseDown(at: .zero)
        tracker.leftMouseUp()
        #expect(!trigger(&tracker))
    }

    @Test("待機中に選択し直したら、前の時間切れに影響されずコピーできる")
    func reselectWhileArmed() {
        var tracker = armed()
        tracker.leftMouseDown(at: .zero)
        tracker.leftMouseDragged(to: CGPoint(x: 0, y: 30))
        tracker.armExpired()
        tracker.leftMouseUp()
        #expect(trigger(&tracker))
    }

    @Test("コピー完了の表示中に始めた次の選択を取りこぼさない")
    func dragDuringFeedback() {
        var tracker = armed()
        #expect(trigger(&tracker))
        tracker.copyConfirmed()
        tracker.leftMouseDown(at: .zero)
        tracker.leftMouseDragged(to: CGPoint(x: 0, y: 30))
        tracker.feedbackEnded()
        tracker.leftMouseUp()
        #expect(trigger(&tracker))
    }

    @Test("コピーを確認できなければ完了にしない")
    func unconfirmedCopy() {
        var tracker = armed()
        #expect(trigger(&tracker))
        tracker.copyTimedOut()
        #expect(tracker.state == .idle)
        tracker.copyConfirmed()
        #expect(tracker.state == .idle)
    }
}
