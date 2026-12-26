//
//  LCStatusBarManager.m
//  LiveContainer
//
//  Created by Duy Tran on 20/2/26.
//
#import "LCStatusBarManager.h"
#import "LiveContainerSwiftUI-Swift.h"
#import "VirtualWindowsHostView.h"

@implementation LCStatusBarManager
- (void)handleTapAction:(UIAction *)action {
    // czfStatusBarTapFallback: 原生窗已关/场景未就绪时不吞点按，
    // 落回系统回顶；虚拟窗同理（handled 为 NO 已落 super）。
    // czf879StatusTapStale: 客窗已关时 presenter.scene 可能仍非空，
    // 只查 scene 会把点按吞进死场景、回顶永远失效；须同时在窗上。
    if(self.nativeWindowViewController && self.nativeWindowViewController.presenter.scene
       && self.nativeWindowViewController.view.window) {
        [self.nativeWindowViewController handleStatusBarTapAction:action];
        return;
    }
    self.nativeWindowViewController = nil;
    BOOL handledByVirtualWindow = [MultitaskDockManager.shared.windowHostingView handleStatusBarTapAction:action];
    if(!handledByVirtualWindow) {
        [super handleTapAction:action];
    }
}
@end

@implementation UIApplication(LiveContainer)
+ (Class)_statusBarManagerClass {
    if (@available(iOS 16.0, *)) {
        return LCStatusBarManager.class;
    } else {
        return UIStatusBarManager.class;
    }
}
@end
