import UIKit
import ObjectiveC

/// WKWebView에 실제 터치로 보이는 탭을 보내 웹 페이지의 클릭이 신뢰 클릭(isTrusted)이 되게 시도.
/// 공개 API가 아니라 iOS 내부 UITouch/UIEvent 경로를 사용하므로 실패하면 조용히 false를 돌려주고,
/// 설정에서 켠 경우에만 사용한다.
@MainActor
enum NativeAutoTouch {
    private typealias SetObject = @convention(c) (AnyObject, Selector, AnyObject?) -> Void
    private typealias SetDouble = @convention(c) (AnyObject, Selector, Double) -> Void
    private typealias SetInt = @convention(c) (AnyObject, Selector, Int) -> Void
    private typealias SetBool = @convention(c) (AnyObject, Selector, Bool) -> Void
    private typealias SetPointBool = @convention(c) (AnyObject, Selector, CGPoint, Bool) -> Void
    private typealias VoidCall = @convention(c) (AnyObject, Selector) -> Void
    private typealias ObjectCall = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?
    private typealias AddTouchCall = @convention(c) (AnyObject, Selector, AnyObject, Bool) -> Void

    private static func imp<T>(_ obj: AnyObject, _ name: String, as type: T.Type) -> T? {
        let sel = NSSelectorFromString(name)
        guard obj.responds(to: sel) else { return nil }
        return unsafeBitCast(obj.method(for: sel), to: T.self)
    }

    private static func createTouch(at point: CGPoint, in window: UIWindow) -> AnyObject? {
        guard let raw = class_createInstance(UITouch.self, 0) else { return nil }
        let touch = raw as AnyObject
        guard let setWindow = imp(touch, "setWindow:", as: SetObject.self),
              let setLocation = imp(touch, "_setLocationInWindow:resetPrevious:", as: SetPointBool.self),
              let setTimestamp = imp(touch, "setTimestamp:", as: SetDouble.self),
              let setPhase = imp(touch, "setPhase:", as: SetInt.self),
              let setTapCount = imp(touch, "setTapCount:", as: SetInt.self) else { return nil }
        setWindow(touch, NSSelectorFromString("setWindow:"), window)
        setTimestamp(touch, NSSelectorFromString("setTimestamp:"), ProcessInfo.processInfo.systemUptime)
        setPhase(touch, NSSelectorFromString("setPhase:"), Int(UITouch.Phase.began.rawValue))
        setTapCount(touch, NSSelectorFromString("setTapCount:"), 1)
        setLocation(touch, NSSelectorFromString("_setLocationInWindow:resetPrevious:"), point, true)
        if let hit = window.hitTest(point, with: nil), let setView = imp(touch, "setView:", as: SetObject.self) {
            setView(touch, NSSelectorFromString("setView:"), hit)
        }
        if let setIsTap = imp(touch, "setIsTap:", as: SetBool.self) {
            setIsTap(touch, NSSelectorFromString("setIsTap:"), true)
        }
        if let setFirst = imp(touch, "_setIsFirstTouchForView:", as: SetBool.self) {
            setFirst(touch, NSSelectorFromString("_setIsFirstTouchForView:"), true)
        }
        return touch
    }

    private static func makeEvent(for touch: AnyObject) -> UIEvent? {
        let app = UIApplication.shared
        let eventSel = NSSelectorFromString("_touchesEvent")
        guard let getEvent = imp(app, "_touchesEvent", as: ObjectCall.self),
              let event = getEvent(app, eventSel)?.takeUnretainedValue() as? UIEvent else { return nil }
        if let clear = imp(event, "_clearTouches", as: VoidCall.self) {
            clear(event, NSSelectorFromString("_clearTouches"))
        }
        guard let add = imp(event, "_addTouch:forDelayedDelivery:", as: AddTouchCall.self) else { return nil }
        add(event, NSSelectorFromString("_addTouch:forDelayedDelivery:"), touch, false)
        return event
    }

    @discardableResult
    static func tap(at point: CGPoint, in window: UIWindow) -> Bool {
        guard let touch = createTouch(at: point, in: window),
              let beginEvent = makeEvent(for: touch) else { return false }
        UIApplication.shared.sendEvent(beginEvent)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            if let setTimestamp = imp(touch, "setTimestamp:", as: SetDouble.self) {
                setTimestamp(touch, NSSelectorFromString("setTimestamp:"), ProcessInfo.processInfo.systemUptime)
            }
            if let setPhase = imp(touch, "setPhase:", as: SetInt.self) {
                setPhase(touch, NSSelectorFromString("setPhase:"), Int(UITouch.Phase.ended.rawValue))
            }
            if let endEvent = makeEvent(for: touch) {
                UIApplication.shared.sendEvent(endEvent)
            }
        }
        return true
    }
}
