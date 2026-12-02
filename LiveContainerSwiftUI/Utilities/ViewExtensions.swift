//
//  ViewExtensions.swift
//  LiveContainer
//
//  Created by s s on 2026/3/20.
//

import SwiftUI
import UniformTypeIdentifiers
import LocalAuthentication
import SafariServices
import Security
import Combine

struct SafariView: UIViewControllerRepresentable {
    let url: Binding<URL>
    func makeUIViewController(context: UIViewControllerRepresentableContext<Self>) -> SFSafariViewController {
        return SFSafariViewController(url: url.wrappedValue)
    }
    func updateUIViewController(_ uiViewController: SFSafariViewController, context: UIViewControllerRepresentableContext<SafariView>) {
        
    }
}

// 搜索一体（第九十版）：只负责 .searchable 本体。
// 第一百版拆分：第九十五版曾在这里顺手钉
// .toolbarColorScheme，想把搜索胶囊的外观拉回页面明暗——
// 真机证明零效果。机制查清（见下面 czfIntegratedSearchable
// 的注释）：toolbarColorScheme 是工具栏偏好，导航容器只从
// 自己内容子树里解析；本 modifier 经 body 挂在
// NavigationView 的祖先上，偏好根本进不了容器的内容树，
// 被静默丢弃。钉版已移进导航栏内部（CZFNavBarColorSchemePin
// + czfPinNavBarColorScheme，挂在 App 页导航内容上，与同页
// 已证实生效的 .navigationTitle / .toolbarBackground 同层）。
// 这里只留 searchable：它走的是层级扫描安装搜索控制器的
// 通道，从祖先层挂也能装上——这正是第九十五版「搜索能用、
// 钉版无效」的原因。
@available(iOS 17.0, *)
struct CZFToolbarSearchableModifier: ViewModifier {
    let text: Binding<String>
    func body(content: Content) -> some View {
        content
            .searchable(text: text, placement: .toolbar)
    }
}

// 导航栏外观钉版（第一百版）：把导航栏的明暗显式钉到页面
// 当前 colorScheme，工具栏 placement 的搜索胶囊随之取同款
// 玻璃（浅色时浅底深字、深色时深底浅字），不再被系统按栏区
// 自动解析成深色。必须挂在导航容器内部的内容上才会被容器
// 解析（第九十五版挂在 NavigationView 外面，被静默丢弃）。
// 需要读 @Environment 明暗，故走 ViewModifier。
// toolbarColorScheme 是 iOS 16+ API、部署目标 15.0——struct
// 必须带 @available 标注（调用点 czfPinNavBarColorScheme 已
// 做 #available 分流），不带标注直接编译红字（第一百版首编
// 实栽，同 3.8.317 presentationDetents 的教训）。
@available(iOS 16.0, *)
struct CZFNavBarColorSchemePinModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    func body(content: Content) -> some View {
        content
            .toolbarColorScheme(colorScheme == .dark ? .dark : .light, for: .navigationBar)
    }
}

// 搜索框玻璃底（第一百一十三版）：App 页 .searchable(.toolbar)
// 的系统搜索框自带不透明底——浅色下是 (233,246,255) 的整块
// 死白压在壁纸上（用户 2026-12-01 22:42 实报「搜索壁纸能不
// 能覆盖、留一块白」，附图量测：框内 (233,246,255)、框外
// 天空 (98,174,227)）。顶栏背景第一百零九版已改全透明，独
// 这枚搜索框的底是搜索字段（UISearchTextField）自己画的、
// SwiftUI 没有口子，只能走 UIKit 内省：探针从内容树向上爬
// 到本页导航控制器的根视图（直辖子视图里有导航栏的第一个
// 祖先——其他 Tab 的导航栏不在这棵子树内，不会误伤），在
// 那棵子树里找到搜索字段，把它的底换成与顶栏两端圆钮同款
// 的玻璃半透明（浅色白 α0.35、深色白 α0.18），壁纸纹理透
// 过来、不再留实色块；字段内部名为 *Background* 且带填充
// 色的背景子视图同色处理（有的系统版本由它而不是字段本
// 体画底）。只改底色：文字、占位、图标、清除钮、搜索绑定
// 与结果一字不动，第一百版的明暗钉版与第九十版的
// .toolbar placement 都不碰。壁纸关掉时（enabled=false）
// 把底色还原成第一次探到时记下的系统原值。字段是系统在
// 呈现搜索时才装进导航栏的，探针在入窗/更新/外观变化时
// 多轮重试着色，探到后同值重设、无副作用。
// 第一百二十一版：真机仍是近实白（用户 2026-12-02 11:24
// 截图量测：框内 (226–232,239–245,249–254)，与系统默认
// (233,246,255) 基本重合）——v113 的着色是一次性的：重试
// 只到入窗后 1.2 秒、之后只在更新/外观变化时重刷；真机上
// 字段被系统装入/重构（切 Tab、编辑态工具栏重排等）晚于
// 这个窗口时底色被系统复位、再无人重刷，白板留到下次冷
// 启。同构复刻里着色恰好能粘住，所以 v113 验收没暴露。
// 本版三改：①查找放宽三路（原爬法→逐层祖先子树→全窗兜
// 底，每次施刷都重找、认最新实例）；②在窗期间挂 0.4 秒
// 自愈拍，底色/玻璃层被复位即补回（同构 harness 破坏模
// 拟：t=2.5/4.0 把底色复位成实白并摘掉玻璃层，t=7 截
// 图已自愈）；③iOS 26+ 不再用平色染色——字段底改真玻璃
// （UIGlassEffect.regular 的效果视图作字段最底层子视图、
// 字段本体底色清透明），与底部标签栏同种玻璃：同构量测
// 搜索框内 (148,216,255)、参照玻璃胶囊与标签栏同为
// (149,216,255)，各通道差 ≤1（平色染色对天空底只能到
// (147,194,225)，与标签栏玻璃差 (2,22,30)、到不了 ≤10
// 的口径）。iOS 26 以下回落 v113 的 α 染色（同带自愈
// 拍）。壁纸关（enabled=false）仍还原系统原值、并摘玻
// 璃层。只改底：文字、占位、图标、搜索绑定一字不动。
private final class CZFSearchFieldGlassView: UIView {
    var glassEnabled = true
    private var czfCaptured: [(field: UISearchTextField, color: UIColor?)] = []
    private var czfCapturedBackgrounds: [(view: UIView, color: UIColor?)] = []
    private weak var czfField: UISearchTextField?
    private weak var czfGlassView: UIVisualEffectView?
    private var czfTimer: Timer?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if #available(iOS 17.0, *) {
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: CZFSearchFieldGlassView, _: UITraitCollection) in
                self.czfApply()
            }
        }
        if window != nil {
            czfStartTimer()
        } else {
            czfStopTimer()
        }
        czfApplySoon()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        czfApply()
    }

    private func czfStartTimer() {
        czfStopTimer()
        let t = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in
            self?.czfApply()
        }
        RunLoop.main.add(t, forMode: .common)
        czfTimer = t
    }

    private func czfStopTimer() {
        czfTimer?.invalidate()
        czfTimer = nil
    }

    func czfApplySoon() {
        czfApply()
        for delay in [0.15, 0.5, 1.2] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.czfApply()
            }
        }
    }

    private func czfSearchField(in view: UIView) -> UISearchTextField? {
        if let field = view as? UISearchTextField {
            return field
        }
        for subview in view.subviews {
            if let found = czfSearchField(in: subview) {
                return found
            }
        }
        return nil
    }

    private func czfFindSearchField() -> UISearchTextField? {
        // 第一路（v113 原法）：向上爬到第一个直辖子视图里有
        // 导航栏的祖先，在其子树里找。
        var node: UIView? = self
        while let current = node {
            if current.subviews.contains(where: { $0 is UINavigationBar }) {
                if let f = czfSearchField(in: current) {
                    return f
                }
            }
            node = current.superview
        }
        // 第二路：逐层祖先的子树直搜（字段可能被系统装在导航
        // 容器之外的兄弟子树里，如独立的搜索呈现容器）。
        node = superview
        while let current = node {
            if let f = czfSearchField(in: current) {
                return f
            }
            node = current.superview
        }
        // 第三路：整个窗口兜底。
        if let win = window {
            return czfSearchField(in: win)
        }
        return nil
    }

    private func czfPaintedBackgroundViews(in field: UISearchTextField) -> [UIView] {
        var result: [UIView] = []
        func walk(_ v: UIView) {
            for sub in v.subviews {
                if NSStringFromClass(type(of: sub)).contains("Background"),
                   let bg = sub.backgroundColor, bg != .clear {
                    result.append(sub)
                }
                walk(sub)
            }
        }
        walk(field)
        return result
    }

    private func czfCaptureIfNeeded(field: UISearchTextField, backgrounds: [UIView]) {
        if !czfCaptured.contains(where: { $0.field === field }) {
            czfCaptured.append((field, field.backgroundColor))
            for bgView in backgrounds
            where !czfCapturedBackgrounds.contains(where: { $0.view === bgView }) {
                czfCapturedBackgrounds.append((bgView, bgView.backgroundColor))
            }
        }
    }

    private func czfRestore(field: UISearchTextField, backgrounds: [UIView]) {
        czfGlassView?.removeFromSuperview()
        czfGlassView = nil
        if let saved = czfCaptured.first(where: { $0.field === field }) {
            field.backgroundColor = saved.color
        }
        for bgView in backgrounds {
            if let saved = czfCapturedBackgrounds.first(where: { $0.view === bgView }) {
                bgView.backgroundColor = saved.color
            }
        }
    }

    func czfApply() {
        guard window != nil, let field = czfFindSearchField() else { return }
        czfField = field
        let backgrounds = czfPaintedBackgroundViews(in: field)
        if #available(iOS 26.0, *) {
            czfApplyGlass(field: field, backgrounds: backgrounds)
        } else {
            czfApplyTint(field: field, backgrounds: backgrounds)
        }
    }

    @available(iOS 26.0, *)
    private func czfApplyGlass(field: UISearchTextField, backgrounds: [UIView]) {
        if !glassEnabled {
            czfRestore(field: field, backgrounds: backgrounds)
            return
        }
        czfCaptureIfNeeded(field: field, backgrounds: backgrounds)
        var glass = czfGlassView
        if glass == nil || glass?.superview !== field {
            glass?.removeFromSuperview()
            let effect = UIGlassEffect(style: .regular)
            let gv = UIVisualEffectView(effect: effect)
            gv.isUserInteractionEnabled = false
            field.insertSubview(gv, at: 0)
            czfGlassView = gv
            glass = gv
        }
        if let gv = glass {
            let b = field.bounds
            if gv.frame != b {
                gv.frame = b
            }
            let radius = b.height / 2
            if gv.layer.cornerRadius != radius {
                gv.layer.cornerRadius = radius
                gv.layer.masksToBounds = true
            }
        }
        if field.backgroundColor != .clear {
            field.backgroundColor = .clear
        }
    }

    private func czfApplyTint(field: UISearchTextField, backgrounds: [UIView]) {
        if glassEnabled {
            czfCaptureIfNeeded(field: field, backgrounds: backgrounds)
            let dark = field.traitCollection.userInterfaceStyle == .dark
            let glass = dark
                ? UIColor.white.withAlphaComponent(0.18)
                : UIColor.white.withAlphaComponent(0.35)
            field.backgroundColor = glass
            for bgView in backgrounds {
                bgView.backgroundColor = glass
            }
        } else {
            czfRestore(field: field, backgrounds: backgrounds)
        }
    }
}

private struct CZFSearchFieldGlassBridgeView: UIViewRepresentable {
    var enabled: Bool
    func makeUIView(context: Context) -> CZFSearchFieldGlassView {
        let view = CZFSearchFieldGlassView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.glassEnabled = enabled
        return view
    }
    func updateUIView(_ uiView: CZFSearchFieldGlassView, context: Context) {
        uiView.glassEnabled = enabled
        uiView.czfApplySoon()
    }
}

// https://stackoverflow.com/questions/56726663/how-to-add-a-textfield-to-alert-in-swiftui
extension View {

    public func textFieldAlert(
        isPresented: Binding<Bool>,
        title: String,
        text: Binding<String>,
        placeholder: String = "",
        action: @escaping (String?) -> Void,
        actionCancel: @escaping (String?) -> Void
    ) -> some View {
        self.modifier(TextFieldAlertModifier(isPresented: isPresented, title: title, text: text, placeholder: placeholder, action: action, actionCancel: actionCancel))
    }
    
    public func betterFileImporter(
        isPresented: Binding<Bool>,
        types : [UTType],
        multiple : Bool = false,
        callback: @escaping ([URL]) -> (),
        onDismiss: @escaping () -> Void
    ) -> some View {
        self.modifier(DocModifier(isPresented: isPresented, types: types, multiple: multiple, callback: callback, onDismiss: onDismiss))
    }

    // 顶栏处理已收敛为唯一一份 czfWallpaperToolbarBackground
    // （UI 换新第一版）：原 czfSolidToolbarBackground（实底版，
    // 3.8.424 立）全仓已无调用点——App/源两页早改走下面的
    // 材质版，其余页走 App 启动时设的 UIKit 外观代理——本版
    // 删掉这份死函数，顶栏口径只剩材质版一处定义。App 启动
    // 里的 UIKit 不透明导航栏外观是真机验证过的兜底，不动。

    // 壁纸页顶栏（3.8.453 立、第一百零九版改定）：App/源两页
    // 顶栏要透出壁纸、且两页一致。3.8.453 改走超薄材质：背景
    // 图带 .ignoresSafeArea() 铺到顶栏区，顶栏透出壁纸的模糊
    // 影子，两页同款。第一百零九版实测推翻材质路线（同构小
    // App + 结构化测试图像素量测）：材质把头部一带的照片纹
    // 理彻底糊平——头部区边缘纹理方差 2、内容区 4417，照片
    // 在顶栏带里等于不存在；真机上就是一道纯色带加搜索框下
    // 沿的齐整分界（用户 2026-12-01 18:24 截图：App 页 19%
    // 高度全幅突跳、源页两缘 0–40% 恒为纯色）。图的几何其实
    // 早已铺满（相位锚点实测 1:1 全幅），坏在材质的冲洗渲染。
    // 改定：顶栏背景全透明（.toolbarBackground(.hidden)），
    // 头部区与内容区同为「照片+压暗罩」原样渲染——量测：顶
    // 带像素与照片首行逐值对齐、头部纹理存活率≈1.0（源页
    // 1.13、App 页 0.96）、无与头部下沿对齐的突跳、无恒定纯
    // 色段；工具栏按钮自带玻璃胶囊、标题直接落在照片上。
    // 挂在 NavigationView 容器或其祖先上的背景会被容器不透
    // 明背板盖死（106 版实证），本助手只改顶栏背景、不动壁
    // 纸挂点（107 版定案的内容根）。iOS 15 没有
    // .toolbarBackground，走默认半透明。
    // @ViewBuilder 不能少（同款 czfSolidToolbarBackground 也带）：
    // if/else 两分支是两种 View 类型，没它报 mismatching types。
    @ViewBuilder
    func czfWallpaperToolbarBackground() -> some View {
        if #available(iOS 16.0, *) {
            self.toolbarBackground(.hidden, for: .navigationBar)
        } else {
            self
        }
    }

    // 搜索一体（第九十版，用户 18:53 令「改为一体」）：App 页
    // .searchable 默认 placement 把搜索框吊在顶栏下方，是独立
    // 一坨深色块（用户 18:38 截图：「搜索难看死了」）。iOS 17+
    // 改走 .toolbar placement——搜索框进顶栏本体，与透明顶栏
    // （czfWallpaperToolbarBackground，第一百零九版改定）连成
    // 一片，不再单独挂一块。只换呈现：绑定的查询串、过滤与
    // 结果不变。
    // iOS 15/16 无 .toolbar placement，走默认呈现（登记项）。
    // 源页/模块页各有自己的 .searchable 调用点，不共用本助手，
    // 本版不动。
    // 第九十五版曾在 CZFToolbarSearchableModifier 里钉
    // .toolbarColorScheme 想纠正胶囊外观，真机（2026-12-01
    // 08:11 截图）证明没盖住：角标修复同图已生效，搜索框
    // 仍是纯黑杠。第一百版查清机制（代码证据）：本助手经
    // LCAppListView.body 挂在 czfAppBodyB 上，而 NavigationView
    // 在 czfAppBodyA 内部——searchable 与 toolbarColorScheme
    // 都挂在导航容器的祖先上。searchable 走层级扫描安装搜索
    // 控制器的通道，从祖先挂照样装得上（所以搜索一直能用）；
    // toolbarColorScheme 是工具栏偏好，偏好只自下而上流、
    // 由导航容器从内容子树解析，挂在容器祖先上永远进不了
    // 内容树，被静默丢弃——同页 .navigationTitle、
    // .toolbarBackground（超薄材质）、.toolbar 全部挂在导航
    // 内容 czfAppScrollContent 上且真机全生效，独第九十五版
    // 这枚钉挂错了层。修法：钉版拆出、移进导航栏内部
    //（czfPinNavBarColorScheme，App 页挂在 czfAppScrollContent
    // 上，与材质顶栏同层）；本助手只留 searchable 本体，
    // 绑定/过滤/结果与 iOS 15/16 回落分支一字不动。
    @ViewBuilder
    func czfIntegratedSearchable(text: Binding<String>) -> some View {
        if #available(iOS 17.0, *) {
            self.modifier(CZFToolbarSearchableModifier(text: text))
        } else {
            self.searchable(text: text)
        }
    }

    // 导航栏明暗钉版（第一百版）：见 CZFNavBarColorSchemePin
    // 的注释——必须挂在导航容器内部的内容上。toolbarColorScheme
    // 是 iOS 16+ API；iOS 15 的搜索走默认 placement、不在
    // 工具栏里，无需钉版，原样返回。
    @ViewBuilder
    func czfPinNavBarColorScheme() -> some View {
        if #available(iOS 16.0, *) {
            self.modifier(CZFNavBarColorSchemePinModifier())
        } else {
            self
        }
    }

    // 滚动内容顶部边距（第一百二十三版）：contentMargins 是
    // iOS 17+ API，低版本原样返回（本版间距修复只针对现行
    // 系统，低版本维持现状）。用途见 LCTweaksView 同版注释：
    // 把「分段条与首卡之间的空档」放进滚动内容里（页底色
    // 区域），而不是塞进白色条带的内边距里——后者与卡片
    // 同为白色、真机上看不见（第一百二十一版教训）。
    @ViewBuilder
    func czfTopContentMargin(_ length: CGFloat) -> some View {
        if #available(iOS 17.0, *) {
            self.contentMargins(.top, length, for: .scrollContent)
        } else {
            self
        }
    }

    // 搜索框玻璃底（第一百一十三版）：见 CZFSearchFieldGlassView
    // 的注释——探针必须挂在导航容器内部的内容上（要沿视图链
    // 爬到本页导航栏），与 czfPinNavBarColorScheme 同层。
    // enabled 跟壁纸开关走：关壁纸时探针把搜索框底色还原成
    // 系统原值，页面回到全系统外观。
    func czfGlassSearchField(enabled: Bool) -> some View {
        self.background(CZFSearchFieldGlassBridgeView(enabled: enabled))
    }

    // 文件夹选择器（3.8.423 本地 IPA 文件夹）：与 betterFileImporter
    // 同款 DocModifier 思路，但 asCopy 必须 false——文件夹不能
    // 拷一份（会把整个文件夹拷进临时目录、又大又不同步），要
    // 原位访问，靠 bookmark 持久化。选完回调给文件夹 URL，
    // 调用方自己 startAccessing + 存 bookmark。
    public func betterFolderImporter(
        isPresented: Binding<Bool>,
        callback: @escaping (URL) -> (),
        onDismiss: @escaping () -> Void
    ) -> some View {
        self.modifier(CZFFolderPickerModifier(isPresented: isPresented, callback: callback, onDismiss: onDismiss))
    }
    
    func onForeground(_ f: @escaping () -> Void) -> some View {
        self.onReceive(
            NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification),
            perform: { _ in f() }
        )
    }
    
    func rainbow() -> some View {
        self.modifier(RainbowAnimation())
    }
    
    func navigationBarProgressBar(show: Binding<Bool>, progress: Binding<Float>) -> some View {
        self.modifier(NavigationBarProgressModifier(show: show, progress: progress))
    }

    // 3.8.431 恢复：这不是死代码！MultitaskDockView.swift 有 3 处
    // .modifier { content in } 在用它（2757/3519/5058 行）。431 第三批
    // 误删了它，构建 12 条红字全挂在这。删前必须全仓 grep
    // ".modifier {"（含 MultitaskSupport/ 目录），只查
    // LiveContainerSwiftUI/ 会漏掉。
    func modifier<ModifiedContent: View>(@ViewBuilder body: (_ content: Self) -> ModifiedContent
    ) -> ModifiedContent {
        body(self)
    }

    // 3.8.317 修复：.presentationDetents 是 iOS 16+ API，部署目标
    // 15.0 下直接调用编不过（构建 #364 唯一红字）。包一层
    // #available，iOS 15 走默认 sheet 高度，iOS 16+ 强制满高。
    @ViewBuilder
    func czfPresentationDetentsLarge() -> some View {
        if #available(iOS 16.0, *) {
            self.presentationDetents([.large])
        } else {
            self
        }
    }
}

// 三个 Modifier（DocModifier / CZFFolderPickerModifier /
// TextFieldAlertModifier）的 handlePresentationChange 共用骨架：
// root 未 presenting 时才能 present，否则 UIKit 静默丢弃。
// 返 rootViewController = 空闲可 present；nil = 正 presenting，
// 本次跳过并留日志。跳过时调用方一律把 isPresented 置回 false——
// 不置的话值已是 true，下次点按钮 onChange 不触发，再也弹不出来
//（文件夹选择器 3.8.439 同款卡死，DocModifier/TextFieldAlertModifier
// 之前留 true 等"下次 onChange 重试"，但没有任何机制会再触发 onChange）。
private func czfIdleRootViewController(from sceneDelegate: SceneDelegate, logTag: String) -> UIViewController? {
    guard let rootViewController = sceneDelegate.window?.rootViewController, rootViewController.presentedViewController == nil else {
        print("[\(logTag)] present skipped: rootViewController already presenting")
        return nil
    }
    return rootViewController
}

public struct DocModifier: ViewModifier {
    @EnvironmentObject var sceneDelegate: SceneDelegate
    @State private var docController: UIDocumentPickerViewController?
    @State private var delegate : UIDocumentPickerDelegate
    
    @Binding var isPresented: Bool

    var callback: ([URL]) -> ()
    private let onDismiss: () -> Void
    private let types : [UTType]
    private let multiple : Bool
    
    init(isPresented : Binding<Bool>, types : [UTType], multiple : Bool, callback: @escaping ([URL]) -> (), onDismiss: @escaping () -> Void) {
        self.callback = callback
        self.onDismiss = onDismiss
        self.types = types
        self.multiple = multiple
        self._isPresented = isPresented
        // 3.8.428 #35：Coordinator 回调要复位 isPresented/docController。
        // struct 的 init 里 escaping 闭包不能抓 mutating self
        //（{ self.shutdown() } 编不过），改抓 isPresented 这个
        // Binding 本身（值类型，写 wrappedValue 直通父级状态）；
        // 置 false 后 onChange 走 handlePresentationChange(false)，
        // 在那里 dismiss 并把 docController 置 nil，效果与
        // shutdown() 相同。占位的那行已删，只留这一行。
        self.delegate = Coordinator(callback: callback, onDismiss: onDismiss, shutdown: { isPresented.wrappedValue = false })
    }

    public func body(content: Content) -> some View {
        content
            .onChange(of: isPresented) { newValue in
                handlePresentationChange(newValue)
            }
            .onAppear {
                // #34：isPresented 在挂载时已是 true 时 onChange 不触发，
                // 在这里补发一次，否则选文件框永远不弹。
                if isPresented {
                    handlePresentationChange(true)
                }
            }
    }

    private func handlePresentationChange(_ presented: Bool) {
        if presented, docController == nil {
            let controller = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
            controller.allowsMultipleSelection = multiple
            controller.delegate = delegate
            // 已有 sheet/alert 在上面：UIKit 会静默丢弃本次 present。
            // 3.8.439 文件夹选择器同款：不把 isPresented 置 false，
            // 下次点按钮时值已是 true、onChange 不触发，选择器再也
            // 弹不出来——"下次 onChange 重试"没有触发机制，留 true
            // 等于卡死。置回 false，下次点按钮能再触发。
            guard let rootViewController = czfIdleRootViewController(from: sceneDelegate, logTag: "DocModifier") else {
                isPresented = false
                return
            }
            self.docController = controller
            rootViewController.present(controller, animated: true)
        } else if !presented, let docController = docController {
            docController.dismiss(animated: true)
            self.docController = nil
        }
    }

    class Coordinator: NSObject, UIDocumentPickerDelegate {
        var callback: ([URL]) -> ()
        private let onDismiss: () -> Void
        private let shutdown: () -> Void
        
        init(callback: @escaping ([URL]) -> Void, onDismiss: @escaping () -> Void, shutdown: @escaping () -> Void = {}) {
            self.callback = callback
            self.onDismiss = onDismiss
            self.shutdown = shutdown
        }
        
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            callback(urls)
            shutdown()
            onDismiss()
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            shutdown()
            onDismiss()
        }
    }

}

public struct CZFFolderPickerModifier: ViewModifier {
    @EnvironmentObject var sceneDelegate: SceneDelegate
    @State private var docController: UIDocumentPickerViewController?
    // 3.8.442 文件夹真因：Coordinator 必须被强引用——原来
    // handlePresentationChange 里 `controller.delegate =
    // Coordinator(...)` 是内联创建，delegate 是 weak，没人
    // 强引用，Coordinator 当场释放，选完文件夹回调永不触发，
    // czfIpaFolderURL 永远 nil、按钮永远在（436/437/439 三版
    // 都栽在这，书签修法全是白修）。文件选择器 DocModifier
    // 是 @State 持有 delegate 才没事，照抄它。
    @State private var delegate: UIDocumentPickerDelegate

    @Binding var isPresented: Bool
    var callback: (URL) -> ()
    private let onDismiss: () -> Void

    init(isPresented: Binding<Bool>, callback: @escaping (URL) -> (), onDismiss: @escaping () -> Void) {
        self.callback = callback
        self.onDismiss = onDismiss
        self._isPresented = isPresented
        self.delegate = Coordinator(callback: callback, onDismiss: onDismiss)
    }

    public func body(content: Content) -> some View {
        content
            .onChange(of: isPresented) { newValue in
                handlePresentationChange(newValue)
            }
            .onAppear {
                // #34：isPresented 在挂载时已是 true 时 onChange 不触发，
                // 在这里补发一次，否则文件夹选择器永远不弹。
                if isPresented {
                    handlePresentationChange(true)
                }
            }
    }

    private func handlePresentationChange(_ presented: Bool) {
        if presented, docController == nil {
            let controller = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
            controller.allowsMultipleSelection = false
            // 3.8.442：用 @State 持有的 delegate，不再内联创建
            //（内联的当场释放，回调永不触发）。
            controller.delegate = delegate
            // 已有 sheet/alert 在上面：UIKit 会静默丢弃本次 present。
            // 3.8.439：原来只打日志、不把 isPresented 置 false，
            // 下次点按钮时值已是 true、onChange 不触发，选择器
            // 再也弹不出来（用户点“选择文件夹”没反应）。这里
            // 置回 false，下次点按钮 onChange 能再触发。
            guard let rootViewController = czfIdleRootViewController(from: sceneDelegate, logTag: "CZFFolderPickerModifier") else {
                isPresented = false
                return
            }
            self.docController = controller
            rootViewController.present(controller, animated: true)
        } else if !presented, let docController = docController {
            docController.dismiss(animated: true)
            self.docController = nil
        }
    }

    class Coordinator: NSObject, UIDocumentPickerDelegate {
        var callback: (URL) -> ()
        private let onDismiss: () -> Void

        init(callback: @escaping (URL) -> Void, onDismiss: @escaping () -> Void) {
            self.callback = callback
            self.onDismiss = onDismiss
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let url = urls.first { callback(url) }
            onDismiss()
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onDismiss()
        }
    }
}

public struct TextFieldAlertModifier: ViewModifier {
    @EnvironmentObject var sceneDelegate: SceneDelegate
    @State private var alertController: UIAlertController?

    @Binding var isPresented: Bool

    let title: String
    let text: Binding<String>
    let placeholder: String
    let action: (String?) -> Void
    let actionCancel: (String?) -> Void

    public func body(content: Content) -> some View {
        content
            .onChange(of: isPresented) { newValue in
                handlePresentationChange(newValue)
            }
            .onAppear {
                // #34：isPresented 在挂载时已是 true 时 onChange 不触发，
                // 在这里补发一次，否则输入框永远不弹。
                if isPresented {
                    handlePresentationChange(true)
                }
            }
    }

    private func handlePresentationChange(_ presented: Bool) {
        if presented, alertController == nil {
            let alertController = makeAlertController()
            // 已有 sheet/alert 在上面：UIKit 会静默丢弃本次 present。
            // DocModifier 同款（3.8.439 文件夹选择器修法）：不置
            // false 就卡死——值已是 true，下次点按钮 onChange 不触发。
            guard let rootViewController = czfIdleRootViewController(from: sceneDelegate, logTag: "TextFieldAlertModifier") else {
                isPresented = false
                return
            }
            self.alertController = alertController
            rootViewController.present(alertController, animated: true)
        } else if !presented, let alertController = alertController {
            alertController.dismiss(animated: true)
            self.alertController = nil
        }
    }

    private func makeAlertController() -> UIAlertController {
        let controller = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        // 3.8.428 #35 同款：UIAlertAction 的 handler 是 escaping 闭包，
        // 不能在里面调 mutating 的 shutdown()（抓 mutating self 编不过）。
        // 先把 isPresented 这个 Binding 拷到局部量，闭包只抓它；
        // 注意必须用 $isPresented（投影值才是 Binding 本身），
        // 直接写 isPresented 拿到的是 Bool，.wrappedValue 编不过。
        // 置 false 后 onChange 走 handlePresentationChange(false)，
        // 在那里 dismiss 并把 alertController 置 nil。
        let czfIsPresented = $isPresented
        controller.addTextField {
            $0.placeholder = self.placeholder
            $0.text = self.text.wrappedValue
            $0.clearButtonMode = .always
        }
        controller.addAction(UIAlertAction(title: "lc.common.cancel".loc, style: .cancel) { _ in
            self.actionCancel(nil)
            czfIsPresented.wrappedValue = false
        })
        controller.addAction(UIAlertAction(title: "lc.common.ok".loc, style: .default) { _ in
            self.action(controller.textFields?.first?.text)
            czfIsPresented.wrappedValue = false
        })
        return controller
    }

}

struct NavigationBarProgressModifier: ViewModifier {
    @Binding var show: Bool
    @Binding var progress: Float

    func body(content: Content) -> some View {
        content
            .background(NavigationBarProgressView(show: $show, progress: $progress))
    }
}

private struct NavigationBarProgressView: UIViewControllerRepresentable {
    @Binding var show: Bool
    @Binding var progress: Float

    func makeUIViewController(context: Context) -> ProgressInjectorViewController {
        ProgressInjectorViewController(progress: progress)
    }

    func updateUIViewController(_ uiViewController: ProgressInjectorViewController, context: Context) {
        uiViewController.updateProgress(!show, progress)
    }

    class ProgressInjectorViewController: UIViewController {
        private var progressView: UIProgressView?
        // #36：init 收到的初始进度、以及注入前 updateProgress 送来的
        // 最新进度/隐藏态都要先存下来，注入后补设，否则早期进度
        // 会被 progressView == nil 的可选链静默丢掉。
        private var currentProgress: Float
        private var currentHidden: Bool = false

        init(progress: Float) {
            self.currentProgress = progress
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            injectProgressView()
        }

        func updateProgress(_ hidden: Bool, _ progress: Float) {
            currentHidden = hidden
            currentProgress = progress
            progressView?.setProgress(progress, animated: false)
            progressView?.isHidden = hidden
        }

        private func injectProgressView() {
            guard let navigationBar = self.navigationController?.navigationBar, progressView == nil else { return }

            let barProgress = UIProgressView(progressViewStyle: .bar)
            barProgress.translatesAutoresizingMaskIntoConstraints = false
            // #36：先把存下来的进度/隐藏态补设到新注入的进度条上。
            barProgress.setProgress(currentProgress, animated: false)
            barProgress.isHidden = currentHidden
            // #36：不再靠字符串匹配私有类名 "_UINavigationBarContentView"
            // 找内容视图（iOS 一改名进度条就悄悄消失），直接把进度条
            // 加到 navigationBar 上、用相对底部的约束定位。
            navigationBar.addSubview(barProgress)
            NSLayoutConstraint.activate([
                barProgress.leadingAnchor.constraint(equalTo: navigationBar.leadingAnchor),
                barProgress.trailingAnchor.constraint(equalTo: navigationBar.trailingAnchor),
                barProgress.bottomAnchor.constraint(equalTo: navigationBar.bottomAnchor)
            ])
            self.progressView = barProgress
        }

    }
}

// https://kieranb662.github.io/blog/2020/04/15/Rainbow
struct RainbowAnimation: ViewModifier {
    // 1
    @State var isOn: Bool = false
    // 第三批低 #59：响应减弱动态偏好——开启时不启动无限
    // 彩虹动画，直接显示静态内容。
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let hueColors = stride(from: 0, to: 1, by: 0.01).map {
        Color(hue: $0, saturation: 1, brightness: 1)
    }
    // 2
    var duration: Double = 4
    var animation: Animation {
        Animation
            .linear(duration: duration)
            .repeatForever(autoreverses: false)
    }

    func body(content: Content) -> some View {
    // 3
        let gradient = LinearGradient(gradient: Gradient(colors: hueColors+hueColors), startPoint: .leading, endPoint: .trailing)
        return content.overlay(GeometryReader { proxy in
            ZStack {
                gradient
    // 4
                    .frame(width: 2*proxy.size.width)
    // 5
                    .offset(x: self.isOn ? -proxy.size.width : 0)
            }
        })
    // 6
        .onAppear {
            // 第三批低 #59：减弱动态开启时不启动动画，isOn 保持
            // false，渐变停在初始位置、静态显示。
            guard !reduceMotion else { return }
            withAnimation(self.animation) {
                self.isOn = true
            }
        }
        .mask(content)
    }
}

struct BasicButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        // #39：按压时给 0.6 透明度，否则所有用它的行点按零视觉反馈。
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : 1.0)
    }
}

struct ActivityViewController: UIViewControllerRepresentable {
    var activityItems: [Any]
    var applicationActivities: [UIActivity]? = nil
    // 3.8.505（L27）：活动真正结束（完成或取消）后才调。
    // .sheet 的 onDismiss 在活动自带界面弹出来之前就触发——
    // “存储到‘文件’”的 picker 在用户选好目的地后才拷源文件、
    // 第三方分享扩展在扩展进程启动后才读文件，都是 sheet 关
    // 掉之后；那时删源文件就分享失败。completion 是官方的清
    // 理点，活动读完文件、界面关掉后才调。（邮件/信息撰写
    // 界面在创建时已读附件，本来就安全，completion 照样适用。）

    var onComplete: ((UIActivity.ActivityType?, Bool, [Any]?, Error?) -> Void)? = nil

    func makeUIViewController(context: UIViewControllerRepresentableContext<ActivityViewController>) -> UIActivityViewController {
        let vc = UIActivityViewController(activityItems: activityItems, applicationActivities: applicationActivities)
        vc.completionWithItemsHandler = onComplete
        return vc
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: UIViewControllerRepresentableContext<ActivityViewController>) {}
}

struct IconImageView: View {
    var icon: UIImage
    
    var body: some View {
        GeometryReader { g in
            Image(uiImage: icon)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: g.size.width * LCTheme.appIconCornerRatio))
        }
    }
}


extension UIViewController {
    func presentConfirmation(
        title: String,
        message: String,
        confirmTitle: String,
        cancelTitle: String
    ) async -> Bool? {
        // 3.8.511（L33）：uninstall() 从横幅卡（普通 UIViewController，
        // 非 @MainActor）的裸 Task 里 await 这里，present 离主线程
        // 会被 UIKit 静默丢掉、continuation 永不恢复，点“卸载”没
        // 反应（L32 showError 同款根因）。回主线程再判窗、再弹；
        // 判窗不过也 resume(nil)，不挂起。已在主线程时只多一跳。
        await withUnsafeContinuation { continuation in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.viewIfLoaded?.window != nil, self.presentedViewController == nil else {
                    continuation.resume(returning: nil)
                    return
                }

                let finishConfirmation =  { (result: Bool?, alert: UIAlertController?) in
                    alert?.dismiss(animated: true) {
                        continuation.resume(returning: result)
                    }
                }
                
                let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: confirmTitle, style: .destructive) { [weak alert] _ in
                    finishConfirmation(true, alert)
                })
                alert.addAction(UIAlertAction(title: cancelTitle, style: .cancel) { [weak alert] _ in
                    finishConfirmation(false, alert)
                })
                self.present(alert, animated: true)
            }
        }
    }

    func showError(_ message: String) {
        // 3.8.510（L32）：12 个调用点全在 LCAppBannerViewController 里，
        // 它是普通 UIViewController（非 @MainActor），裸 Task 里调这里
        // 时不在主线程——UIAlertController 必须主线程 present，否则静默
        // 弹不出来（启动失败连错都不报）。回主线程再判 window、再弹；
        // 已在主线程时只多一跳，无行为变化。
        DispatchQueue.main.async { [weak self] in
            guard let self, self.viewIfLoaded?.window != nil else {
                return
            }

            let presentError = { [weak self] in
                guard let self else {
                    return
                }
                let alert = UIAlertController(title: "lc.common.error".loc, message: message, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "lc.common.ok".loc, style: .default))
                alert.addAction(UIAlertAction(title: "lc.common.copy".loc, style: .default) { _ in
                    UIPasteboard.general.string = message
                })
                self.present(alert, animated: true)
            }

            if let presentedViewController {
                presentedViewController.dismiss(animated: true, completion: presentError)
            } else {
                presentError()
            }
        }
    }
}
