//
//  CZFPrewarm.swift
//  LiveContainerSwiftUI
//
//  第一百零五版：经典（全屏）启动装载段的宿主侧预热。
//
//  背景（深挖定案）：经典路新进程顶着 SpringBoard 启动看门狗，
//  装载段里符号偏移缓存冷计算（DSC 搜索 + vtable 比对）与
//  SecItem 探针等 securityd 冷回话都是「冷才贵」的活，单处或
//  叠加可达数秒，超时即被系统杀——黑屏数秒、无错误、标记残
//  留；多任务路没有看门狗，同样的慢被无害吸收。修法是把冷
//  成本提前到没有看门狗压力的宿主 UI 进程里付掉：符号偏移
//  缓存存 App Group 共享 defaults，宿主算好落盘、客进程直接
//  命中；securityd 是系统守护进程，宿主先问一次就暖起来。
//
//  纪律：后台队列跑、不阻塞宿主启动；在飞守卫防并发重复跑
//  （可重入，多次调用安全）；ObjC 侧两件活本身幂等（缓存命
//  中即近乎空转），且失败静默降级——预热不成最多退回客侧
//  原来的冷算，绝不让预热拖慢或卡住宿主。
//
//  第一百一十二版追加第三件：证书套件读预热。v110 刷盘后的
//  可信打点确证客进程死在 invokeAppMain 的第一个读——共享
//  套件 LCCertificatePassword 的本进程首次按键读（详见
//  LCSharedUtils.m 的 CZFPrewarmCertSuiteRead 注释）。宿主启
//  动时先在后台把同一条路走一遍，让守护进程的套件域提前
//  激活；同样幂等、失败静默。
//

import Foundation

enum CZFPrewarm {

    private static let queue = DispatchQueue(label: "com.czf.prewarm", qos: .utility)
    private static let lock = NSLock()
    private static var inFlight = false

    /// 宿主启动时调一次。在飞时重复调用直接返回；跑完自动复
    /// 位，下次调用可再跑（缓存命中时近乎空转，代价可忽略）。
    static func runInBackground() {
        lock.lock()
        if inFlight {
            lock.unlock()
            return
        }
        inFlight = true
        lock.unlock()
        queue.async {
            CZFPrewarmSymbolOffsetCache()
            CZFPrewarmKeychainAccess()
            CZFPrewarmCertSuiteRead()
            lock.lock()
            inFlight = false
            lock.unlock()
        }
    }
}
