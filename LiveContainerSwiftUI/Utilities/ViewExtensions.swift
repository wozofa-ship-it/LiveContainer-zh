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
// 第一百二十六版：placement 由 .toolbar 改为导航栏抽屉
// （.navigationBarDrawer(displayMode: .automatic)）——用户
// 2026-12-02 18:23 亲定「要不隐藏了下拉才显示」：搜索框平
// 时隐藏、下拉才出现，不再常驻顶栏，也不再追与标签栏同色
// （第一百一十三/一百二十一版的玻璃探针整套随之撤除，见
// 下方删除说明）。抽屉 placement 是 iOS 16+ API，本修饰符
// 的可用性标注随之由 iOS 17 降到 iOS 16（部署目标 15.0，
// iOS 15 仍走 czfIntegratedSearchable 的默认 placement 回
// 落）。结构体随之改名 CZFDrawerSearchableModifier。搜索绑
// 定、过滤与结果一字不动。
// 第一百三十一版：抽屉退役——.automatic 在用户真机
// （iOS 26.0）上停在页顶时字段照样常驻（2026-12-03 08:35
// 真机截图实证：大白胶囊挂在页顶），显隐解析权在系统手
// 里、源页走默认 placement 又是另一套表现。改自研下拉显
// 形（CZFPullRevealSearchModifier，见下）：平时不渲染＝
// 零像素，下拉越过阈值浮出，查询非空强制保持可见。
// CZFDrawerSearchableModifier 与 czfIntegratedSearchable
// 一并删除；绑定仍走各页原有 searchContext.query，过滤链
// 不动。
// 搜索下拉显形（第一百三十一版）：自研显隐，不再经系统
// 搜索控制器呈现。信号走 iOS 18 的 onScrollGeometryChange
// （CZFPullRevealSearchModifier）：把 contentOffset 换算成
// 「相对顶部位移」——静止在顶恒 0、下拉（回弹）为正、上
// 滑为负；越过 +26 判下拉浮出、跌破 −52 且查询为空且未
// 编辑时收起。GeometryReader＋PreferenceKey 量偏移的老路
// 已被 harness131 三轮实证堵死（iOS 26/27 的
// HostingScrollView 滚动时只搬平台视图帧、不重跑布局，
// 偏好读数恒为初值：命名空间量法恒 0、全局帧差恒 0、直
// 接元素探针根本不投递；同场 UIKit 帧证明内容确实在
// 动）——故信号必须取滚动几何本体。
// ② CZFPullRevealSearchModifier——挂在滚动容器本体：位移
// 越过 +26 判「下拉」→ 搜索胶囊以 overlay 浮在滚动区顶
// 部；收起条件＝位移跌破 −52 且查询为空且未在编辑；查询
// 非空时 onChange 强制置 shown、overlay 呈现条件也带非空
// 判断，双保险不被收起逻辑吞掉（验收口径③）。
// ③ CZFPullSearchField——胶囊本体：放大镜＋输入框＋清除钮
// （仓库自研搜索先例 LCContainerView 同款）＋「取消」钮
// （清查询、收键盘、收胶囊，与 .searchable 的取消语义一
// 致）。平时不渲染＝页面上零搜索像素（口径①）；绑定仍走
// 各页原有 searchContext.query，防抖、过滤与结果链一字
// 未动（口径②④）。主路 iOS 18+；15–17 在挂点助手内回落
// 抽屉呈现（登记项）。两页同一套代码路径、无系统解析
// 差异。
struct CZFPullSearchField: View {
    @Binding var text: String
    @Binding var editing: Bool
    var onCancel: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("搜索", text: $text)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                    .focused($focused)
                if !text.isEmpty {
                    Button { text = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            // czf898ClearHit: 清除 X 点击区放大到 32，
                            // 原图标大小手指点不中（13:20 真机否）。
                            .frame(width: 32, height: 32)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除")
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 36)
            // 白块改玻璃（UI 合并版起）：背景走与分段轨道共用
            // 的同一份定义 czfGlassTrackBackground（见
            // CZFGlassStyle 处注释）——单一来源，两处构造一字
            // 不差。第一百五十五版按用户「搜索框又白、要画圈
            // 那种效果」把染色由白改蓝灰（对系统分段轨道实测
            // 对齐，见 CZFGlassStyle 注释）。
            .czfGlassTrackBackground(interactive: false) // czf898ClearHit
            if editing || !text.isEmpty {
                Button("取消") {
                    focused = false
                    onCancel()
                }
                .transition(.opacity)
            }
        }
        .onChange(of: focused) { newValue in
            editing = newValue
        }
    }
}

// 本版（UI 合并版，用户 2026-12-05 12:56/12:57 两次点单）：
// ① 呈现改占位——原 overlay 浮层露出时直接压住内容（源页首
// 个源标题「安卓系统」整行被盖、右侧状态字同被盖；App 页首
// 行图标被盖上半截，真机截图实证），改走 safeAreaInset：胶
// 囊进布局流、内容整体下推，零遮挡；显隐信号仍走同一
// onScrollGeometryChange 口径（harness153 实测：占位前后静
// 止态 topDelta 恒 0，判定阈值不受 insets 变化干扰）。
// ② 胶囊底边到首行内容的间距：占位区底 padding 6→12pt，
// 加上内容自身原有顶距（源页栈距 16 / App 页栈距 12），露
// 出态总间距源页 28pt / App 页 24pt（改前为负值：源 −26 /
// App −30，即压住的深度；harness153 帧探针实测）。
// ③ 胶囊底色改玻璃（见 CZFPullSearchField 内注释）。
// 第一百五十五版（用户 2026-12-05 14:01 真机 840 实报「切
// 换隐藏搜索，不是搜索显示了切换还是显示」）：露出态跨切换
// 存活——露隐的两个状态源都在切换后原样留着：修饰符的
// @State shown（宿主 TabView 不销毁页内容、源页分段切换也不
// 销毁本修饰符所在的列表分支之外的页面状态）＋各页
// searchContext.query（页面级对象，分段/切页都不换）。呈现
// 条件又是 shown || !text.isEmpty：哪怕 shown 能复位，非空查
// 询照样把胶囊顶出来、过滤也留在页上。修法：一切切换动作
// 都复位——宿主 Tab 选中值变化（resetKey，两页都传
// sharedModel.selectedTab）与页面消失（onDisappear）触发
// czfResetSearch（收 shown＋落 editing＋清查询词，清词与页
// 面既有「清除搜索」同口径、debouncedQuery 随防抖跟清）；
// 源页分段切换时本修饰符随列表分支销毁、onChange 够不着，
// 由源页在 czfSourcesTab 变化处清词兜底（见
// LCAltStoreSourcesView 的 czfSourcesContent）。显隐阈值
// （+26/−52）与占位几何一字不动，只新增「切换→复位」这一
// 条转移。
@available(iOS 18.0, *)
struct CZFPullRevealSearchModifier: ViewModifier {
    @Binding var text: String
    // 切换复位信号：宿主 Tab 选中值；nil 时不挂此路（回落与
    // 旧行为一致）。两页现都传 sharedModel.selectedTab。
    var resetKey: LCTabIdentifier? = nil
    // 胶囊顶 padding（第一百五十五版第四件）：默认 6（源页
    // 口径——分段控件底 padding 8 + 本值 6 = 分段底→胶囊顶
    // 14pt）；App 页上方是导航栏、无那 8pt，传 14 对齐同一
    // 实测值（harness155：App 页改前 6.0 → 改后 14.0，源页
    // 14.0）。底 padding 12 不动（露出态底距维持合并版
    // 口径：源 28 / App 24）。
    var topPadding: CGFloat = 6
    @State private var shown = false
    @State private var editing = false

    func body(content: Content) -> some View {
        content
            // czf898SearchInset: 896 overlay 浮层真机盖图标/盖
            // 源标题/盖「在网上搜索」行（13:19 视频+截图）。
            // 回 safeAreaInset 占位：内容下推等高空间零遮挡；
            // 显隐不带动画（896 拖动不跳保留），插入即占位。
            .safeAreaInset(edge: .top, spacing: 0) {
                if shown || !text.isEmpty {
                    CZFPullSearchField(text: $text, editing: $editing) {
                        text = ""
                        shown = false
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, topPadding)
                    .padding(.bottom, 12)
                }
            }
            // 相对顶部位移：contentOffset.y 在顶时恒为
            // −contentInsets.top，换算后静止为 0、下拉为正、
            // 上滑为负（harness131 量测口径）。
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                -(geometry.contentOffset.y + geometry.contentInsets.top)
            } action: { _, topDelta in
                handleOffset(topDelta)
            }
            .onChange(of: text) { newValue in
                if !newValue.isEmpty, !shown {
                    withAnimation(.easeInOut(duration: 0.22)) { shown = true }
                }
            }
            // 切换复位（第一百五十五版，见结构体上方注释）：
            // 宿主 Tab 选中值一变、或本页消失，即复位。
            .onChange(of: resetKey) { _ in
                czfResetSearch()
            }
            .onDisappear {
                czfResetSearch()
            }
    }

    // 切换复位本体：露出、编辑、查询三件一并清。只收 shown
    // 不清词是假复位（呈现条件带 !text.isEmpty，见上方注
    // 释）；清词后胶囊出布局流，焦点随字段消失自然释放，
    // editing 顺手落回。动画与既有收起路径同款 0.22。
    private func czfResetSearch() {
        if !text.isEmpty { text = "" }
        editing = false
        if shown {
            withAnimation(.easeInOut(duration: 0.22)) { shown = false }
        }
    }

    private func handleOffset(_ topDelta: CGFloat) {
        // czf896Smooth: 拖动中显隐不带动画，手指本身就是动画；
        // 带动画与回弹/大标题折叠叠加即跳位不跟手。
        if topDelta > 26 {
            if !shown { shown = true }
        } else if topDelta < -52, shown, text.isEmpty, !editing {
            shown = false
        }
    }
}

// 玻璃配方：超薄材质打底 + 动态染色。搜索胶囊与源页分段
// 轨道共用同一份背景定义 czfGlassTrackBackground（单一来
// 源，见下方扩展）；分段选中块用 thumbColor（半透白高亮，
// 非实心白）。UIColor 动态提供者随外观自动切换。
// 第一百五十五版（用户 2026-12-05 14:10 真机截图红圈亲指
// 系统分段轨道「要画圈那种效果」）：UI 合并版的白染色
// （浅 0.35 / 深 0.18）在壁纸上渲染近白（harness155 同壁纸
// 实测：胶囊 rgb(213,226,239) 对系统 Picker 轨道
// rgb(157,190,219)，Δ=(56,36,20)），废弃；染色改蓝灰并对
// 系统轨道采样对齐——浅 (0.30, 0.56, 0.75) @ 0.30、深
// (0.67, 0.80, 0.94) @ 0.60，仍盖在超薄材质上。harness155
// 终测（同壁纸、同构造）：浅色胶囊 (157,190,219) 对系统轨
// 道 (157,190,219) Δ=(0,0,0)、自绘轨道 (158,192,220)；深
// 色胶囊 (150,178,207) 对系统轨道 (152,180,208) Δ=(2,2,
// 1)、自绘轨道 (151,179,208)，两模式均达 Δ≤3。多任务标题
// 栏（ObjC 侧）仍用原白染色，不在本件范围。
enum CZFGlassStyle {
    static var tintColor: Color {
        Color(uiColor: UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor(red: 0.67, green: 0.80, blue: 0.94, alpha: 0.60)
                : UIColor(red: 0.30, green: 0.56, blue: 0.75, alpha: 0.30)
        })
    }
    static var thumbColor: Color {
        Color(uiColor: UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor(white: 1.0, alpha: 0.35)
                : UIColor(white: 1.0, alpha: 0.60)
        })
    }
}

// 轨道与胶囊共用的同一份背景定义（单一来源）：超薄材质打
// 底 + CZFGlassStyle 染色盖上（.background 链先挂的在上
// 层），圆角 10。搜索胶囊（CZFPullSearchField）与分段轨道
// （CZFGlassSegmentedControl）都只调这一处，改配方只改这
// 里与 CZFGlassStyle.tintColor。
extension View {
    // czf890LiquidTop: 用户 2026-12-27 18:55 截图红圈源页顶部
    // 「这些按钮地方也换成原生液态」——旧配方蓝灰染色盖超薄
    // 材质渲染成灰蓝实底块（源/文件夹分段、搜索框），与顶部
    // 工具钮的系统液态玻璃不一致。改原生液态：iOS 26 走
    // glassEffect(.regular.interactive) 胶囊（自带折射/高光/
    // 按压反馈，深浅自动可读）；低版本回落超薄材质胶囊＋
    // 发丝描边，不再叠蓝灰染色。单一来源不变，分段与搜索
    // 胶囊同改。
    @ViewBuilder
    func czfGlassTrackBackground(interactive: Bool = true) -> some View {
        if #available(iOS 26.0, *), SharedModel.isLiquidGlassEnabled {
            if interactive {
                self.glassEffect(.regular.interactive(), in: .capsule)
            } else {
                self.glassEffect(.regular, in: .capsule)
            }
        } else {
            self
                .background(.ultraThinMaterial, in: Capsule(style: .continuous))
                .overlay(Capsule(style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
        }
    }
}

// 源页分段控件（第一百五十三版立自绘玻璃分段、第一百六
// 十二版改拆独立胶囊）：代系统 Picker(.segmented)——系统
// 选中段是实心白块、与整页玻璃风不一致（153 版缘由）。162
// 版用户 2026-12-05 17:56 圈图亲点：整条轨道仍嫌「连在一
// 起」，令把胶囊样式分开——改两颗独立胶囊并排：每段自带
// 一份轨道同款玻璃底（czfGlassTrackBackground 单一来源、
// 圆角 10、高 36 与搜索胶囊对齐成一套），中间留 12pt 空
// 隙（与第一百五十九版左组两圆的边距同级：真机实测圆径
// 43.3、圆心距约 56、边距约 12.7）；选中胶囊在玻璃底上
// 再叠现白丸同款高亮（thumbColor＋同值阴影、圆角随胶囊
// 改 10），未选中只剩玻璃底。切换动画改两颗各自高亮淡
// 入淡出（原 matchedGeometry 白丸滑动随整条轨道一并退
// 役）——胶囊帧不随选中态变，切换零位移。绑定与切换语
// 义与原 Picker 一字不变（仍是 czfSourcesTab 的 0/1），
// 切换副作用（源页 onChange 清词等）在调用点、不在本件。
// 与第一百五十八版工具栏 .glassEffect 自创路的区别：本
// 件是页面内容区自绘控件，背景全是 153–161 版已在真机
// 兑现的材质＋染色层叠，不碰工具栏玻璃修饰。
struct CZFGlassSegmentedControl: View {
    @Binding var selection: Int
    let titles: [String]

    var body: some View {
        HStack(spacing: 12) {
            ForEach(Array(titles.enumerated()), id: \.offset) { index, title in
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) { selection = index }
                } label: {
                    Text(title)
                        .font(.subheadline.weight(selection == index ? .semibold : .regular))
                        .foregroundStyle(selection == index ? Color.primary : Color.secondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background {
                            if selection == index {
                                Capsule(style: .continuous)
                                    .fill(CZFGlassStyle.thumbColor)
                                    .shadow(color: Color.black.opacity(0.12), radius: 2, x: 0, y: 1)
                            }
                        }
                        .czfGlassTrackBackground()
                        .contentShape(Capsule(style: .continuous)) // czf890LiquidTop
                }
                .buttonStyle(.plain)
            }
        }
        .frame(height: 36)
        .accessibilityLabel("显示")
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
    // czf881StatusWhite: 壁纸在场时钉 .dark——状态栏时间/信号/
    // 电量白字、顶栏钮白字，透明融入壁纸（用户视频规格）；
    // 无壁纸才随系统深浅，不在浅底上白字看不见。
    var forceDark: Bool = false
    @Environment(\.colorScheme) private var colorScheme
    func body(content: Content) -> some View {
        content
            .toolbarColorScheme(forceDark || colorScheme == .dark ? .dark : .light, for: .navigationBar)
    }
}

// czf882StatusDrawer: 状态栏抽屉——往下拉隐藏、往上滑动显示、
// 停下显示。881 病根：拿相邻两帧位移比 6pt 阈值，平滑滚动
// 单帧位移只有约 2pt 且每帧清零基准，永远够不到阈值，真机
// 拉多少都不触发（用户 2026-12-27 02:15 截图仍不行）。
// 本版改锚点累计：从锚点累计位移满 24pt 才触发并重置锚点；
// 滚动停下（phase idle）发显示。只发通知，显隐与抽屉动画
// 由根 LCTabView 一处持有。
@available(iOS 18.0, *)
struct CZFStatusBarDrawerModifier: ViewModifier {
    @State private var anchorOffset: CGFloat? = nil
    @State private var czfPhase: ScrollPhase = .idle
    @State private var czfFiredThisPhase = false
    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentOffset.y
            } action: { _, offset in
                // czf891Smooth: 只认手指拖动期（interacting），
                // 回弹/惯性期偏移变化不触发；一次拖动只触发一
                // 次、阈值 40。890 每 24pt 发一次通知改状态栏
                // 安全区，内容跳位又反喂偏移，弹跳/底栏闪跳。
                guard czfPhase == .interacting, !czfFiredThisPhase else { return }
                guard let anchor = anchorOffset else {
                    anchorOffset = offset
                    return
                }
                let delta = offset - anchor
                // czf896Smooth: 顶部过滚下拉（offset 还在顶区）
                // 只露搜索，不藏状态栏——藏显改安全区整页重排，
                // 与搜索/大标题/回弹打架闪现闪隐（02:26 视频）。
                // 真往下滚进内容区才藏，往上滑回显。
                if delta <= -40 && offset > 60 {
                    czfFiredThisPhase = true
                    NotificationCenter.default.post(name: Notification.Name("CZFStatusBarDrawer"), object: NSNumber(value: true))
                } else if delta >= 40 {
                    czfFiredThisPhase = true
                    NotificationCenter.default.post(name: Notification.Name("CZFStatusBarDrawer"), object: NSNumber(value: false))
                }
            }
            .onScrollPhaseChange { _, phase in
                czfPhase = phase
                if phase == .interacting {
                    anchorOffset = nil
                    czfFiredThisPhase = false
                }
                if phase == .idle {
                    anchorOffset = nil
                }
            }
    }
}

// 搜索框玻璃底探针（第一百一十三版立、第一百二十一版重做）
// 已于第一百二十六版整套删除：CZFSearchFieldGlassView（爬查
// 找＋0.4 秒自愈拍＋UIGlassEffect 玻璃层/α 染色）、其桥接
// CZFSearchFieldGlassBridgeView 与挂点助手 czfGlassSearchField
// 连同 App 页唯一调用点一并清除，不留死代码。缘由：用户
// 2026-12-02 18:23 定调 App 页搜索框改「隐藏、下拉才显
// 示」（下拉显形，第一百三十一版改自研实现，见文件上方
// CZFPullRevealSearchModifier 的注释）——搜索框不再常驻顶栏，「底色
// 与壁纸/标签栏同色」的前提不复存在，探针无存在意义。它与
// 壁纸开关的唯一耦合是 enabled 入参（跟 CZFAppBackgroundEnabled
// 走、关壁纸时还原系统原值）；删除后壁纸开关本体与其余职责
// （壁纸背景、压暗）一字未动，搜索框回到系统默认底——只在
// 下拉时短暂出现。导航栏明暗钉版（第一百版，
// czfPinNavBarColorScheme）是另一回事、保留不动。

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
    // 第一百二十六版：呈现再改——用户 2026-12-02 18:23 亲
    // 定搜索框「隐藏、下拉才显示」：iOS 16+ 走导航栏抽屉
    // placement，平时不占顶栏、下拉出现；原 .toolbar 常驻
    // 呈现（第九十版）就此退役。
    // 第一百三十一版：抽屉与本助手（czfIntegratedSearchable）
    // 在现行系统上一并退役——真机证明 .automatic 停顶常驻，
    // 改自研下拉显形（见文件上方 CZFPullRevealSearchModifier
    // 的注释）；挂点助手随之改名 czfPullRevealSearch、改挂
    // 滚动容器本体。iOS 15–17 无 onScrollGeometryChange，
    // 在助手内回落抽屉呈现（登记项）。绑定、过滤与结果
    // 不变。
    // 第一百五十五版：加 resetKey（宿主 Tab 选中值）——切换
    // 即复位露出态并清词，见 CZFPullRevealSearchModifier 上
    // 方注释。iOS 15–17 回落路是系统 .searchable，显隐归系
    // 统管，不接此信号（登记项，与原回落口径一致）。
    @ViewBuilder
    func czfPullRevealSearch(text: Binding<String>, resetKey: LCTabIdentifier? = nil, topPadding: CGFloat = 6) -> some View {
        if #available(iOS 18.0, *) {
            self.modifier(CZFPullRevealSearchModifier(text: text, resetKey: resetKey, topPadding: topPadding))
        } else {
            // iOS 15–17 回落：没有 onScrollGeometryChange，
            // 走系统默认呈现（登记项；现行机型都在 18+，
            // 自研显隐是主路）。回落用无 placement 的老签
            // 名，与第九十版起出货过的 czfIntegratedSearchable
            // 同一形状。
            self.searchable(text: text)
        }
    }

    // 导航栏明暗钉版（第一百版）：见 CZFNavBarColorSchemePin
    // 的注释——必须挂在导航容器内部的内容上。toolbarColorScheme
    // 是 iOS 16+ API；iOS 15 的搜索走默认 placement、不在
    // 工具栏里，无需钉版，原样返回。
    @ViewBuilder
    func czfStatusBarDrawer() -> some View {
        if #available(iOS 18.0, *) {
            self.modifier(CZFStatusBarDrawerModifier())
        } else {
            self
        }
    }

    @ViewBuilder
    func czfPinNavBarColorScheme(forceDark: Bool = false) -> some View {
        if #available(iOS 16.0, *) {
            self.modifier(CZFNavBarColorSchemePinModifier(forceDark: forceDark))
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
