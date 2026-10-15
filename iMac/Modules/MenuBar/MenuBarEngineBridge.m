//
//  MenuBarEngineBridge.m
//  iMac
//
//  macOS 27 MenuBarClientCore 私有框架桥：评估模式断言（assessment mode
//  assertion）——隐藏全部第三方菜单栏图标、白名单保留指定 app 的图标。
//
//  独立实现（不经 Thaw/PRK）：直接调用系统框架。接口经真机端到端验证
//  （mbassert 实验，2026-10）：activate 立即生效、invalidate 0 像素差完全
//  复原、进程退出系统自动释放（自然安全兜底）。
//
//  限制（系统行为）：系统项（时钟/控制中心/Siri 等 module:*）由
//  allowedSystemItems 控制，本桥恒传 nil = 全部保留；不支持重排序。
//

#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <objc/message.h>

static bool loadEngineClasses(Class *cfgCls, Class *assertCls) {
    const char *path =
        "/System/Library/PrivateFrameworks/MenuBarClientCore.framework/MenuBarClientCore";
    if (!dlopen(path, RTLD_NOW | RTLD_LOCAL)) return false;
    *cfgCls = NSClassFromString(@"MBAssessmentModeConfiguration");
    *assertCls = NSClassFromString(@"MBAssessmentModeAssertion");
    return *cfgCls != nil && *assertCls != nil;
}

bool mbengine_available(void) {
    Class cfg, assertion;
    return loadEngineClasses(&cfg, &assertion);
}

/// 激活断言并返回 retained 指针（调用方经 mbengine_deactivate 释放）。
/// allowedBundles：白名单 bundle id（CFArray of CFString）；隐藏态=数组外
/// 全藏。必须传非 NULL 数组（实验证据：nil 语义是"不限制三方项"）。
/// allowedSystemItems：恒传 NULL（系统项全保留，macOS 27 下不可管理）。
void *mbengine_activate(CFArrayRef allowedBundles, CFArrayRef allowedSystemItems) {
    Class cfgCls, assertCls;
    if (!loadEngineClasses(&cfgCls, &assertCls)) return NULL;

    id config = ((id (*)(id, SEL, id, id))objc_msgSend)(
        [cfgCls alloc],
        sel_registerName("initWithAllowedSystemItems:allowedBundleIdentifiers:"),
        (__bridge id)allowedSystemItems,
        (__bridge id)allowedBundles
    );
    if (!config) return NULL;

    id assertion = ((id (*)(id, SEL))objc_msgSend)(
        [assertCls alloc], sel_registerName("init")
    );
    if (!assertion) return NULL;

    void (^completion)(NSError *) = ^(NSError *error) {
        if (error) NSLog(@"[MenuBarEngine] 断言回调错误: %@", error);
    };
    ((void (*)(id, SEL, id, void (^)(NSError *)))objc_msgSend)(
        assertion,
        sel_registerName("activateWithConfiguration:completionHandler:"),
        config,
        completion
    );
    // __bridge_retained：把 ARC 所有权移交给原始指针（返回后 ARC 不释放）
    return (__bridge_retained void *)assertion;
}

/// 释放断言：先 invalidate，对象延迟 2s 析构。
/// 立即析构会掐断 invalidate 的 XPC 送达（真机复现：快速隐藏→显示后
/// 大部分图标卡在隐藏态——断言死了但限制没解除，直到进程退出）。
/// 延迟窗口让 agent 先处理解除，之后 ARC 释放对象兜底
void mbengine_deactivate(void *engineAssertion) {
    if (!engineAssertion) return;
    id assertion = (__bridge_transfer id)engineAssertion;
    ((void (*)(id, SEL))objc_msgSend)(
        assertion, sel_registerName("invalidate")
    );
    // 持有 2s 再释放（静态数组 + 延迟移除 = ARC 延迟析构）
    static NSMutableArray *graveyard;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ graveyard = [NSMutableArray new]; });
    @synchronized (graveyard) {
        [graveyard addObject:assertion];
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC),
                   dispatch_get_main_queue(), ^{
        @synchronized (graveyard) {
            [graveyard removeObject:assertion]; // 无持有者 → ARC 释放
        }
    });
}
