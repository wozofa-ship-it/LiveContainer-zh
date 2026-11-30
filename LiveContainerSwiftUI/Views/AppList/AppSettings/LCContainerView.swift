//
//  LCContainerView.swift
//  LiveContainerSwiftUI
//
//  Created by s s on 2024/12/6.
//

import SwiftUI
import MapKit

protocol LCContainerViewDelegate {
    func unbindContainer(container: LCContainer)
    func setDefaultContainer(container: LCContainer)
    func saveContainer(container: LCContainer)
    
    func getSettingsBundle() -> Bundle?
    func getContainerURL(container: LCContainer) -> URL
    func getBundleId() -> String
}

struct LCContainerView : View {
    @ObservedObject var container : LCContainer
    let delegate : LCContainerViewDelegate
    // 3.8.645（F3）：复制容器要往所属 App 的 uiContainers 里 append——
    // 所属 App 不能靠 folderName 反查 sharedModel（三表里可能有
    // 两个 App 条目共用同一文件夹，反查会挂错 App）；设置页建本页
    // 时就把 model 传进来，唯一调用点 LCAppSettingsView:508。
    let owningApp: LCAppModel
    @Binding var uiDefaultDataFolder : String?
    @State var settingsBundle : Bundle? = nil
    
    @StateObject private var removeContainerAlert = YesNoHelper()
    @StateObject private var deleteDataAlert = YesNoHelper()
    @StateObject private var removeKeychainAlert = YesNoHelper()
    // 3.8.752：复制容器身份二选一——true = 副本换一套新身份，
    // false = 沿用源容器身份，nil = 取消复制（YesNoHelper 同款）。
    @StateObject private var czfDuplicateIdentityAlert = YesNoHelper()
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var sharedModel : SharedModel
    @State private var typingContainerName : String = ""
    @State private var typingIDFV: String = ""
    @State private var typingProxyHost: String = ""
    @State private var typingProxyPort: String = ""
    @State private var typingLatitude: String = ""
    @State private var typingLongitude: String = ""
    @State private var typingHeading: String = ""
    @State private var inUse = false
    @State private var runningLC : String? = nil
    
    @State private var errorShow = false
    @State private var errorInfo = ""
    @State private var successShow = false
    @State private var successInfo = ""
    // 3.8.645（F3）：复制进行中（后台整拷文件夹，耗时不定）——
    // 按钮置灰 + 文案变“正在复制…”防重入。
    @State private var czfDuplicating = false

    init(container: LCContainer, uiDefaultDataFolder : Binding<String?>, delegate: LCContainerViewDelegate, owningApp: LCAppModel) {
        self._container = ObservedObject(initialValue: container)
        self.delegate = delegate
        self.owningApp = owningApp
        self._typingContainerName = State(initialValue: container.name)
        self._uiDefaultDataFolder = Binding(projectedValue: uiDefaultDataFolder)
    }
    
    var body: some View {
        Form {
            if !(container.storageBookMark != nil && container.resolvedContainerURL == nil) {
                
                Section {
                    // 3.8.718（B-2）：容器 plist 读失败提示——文件在但
                    // 读/解析失败时隔离/IDFV/指纹开关全按默认显示，
                    // 与实际配置不符，挂一行提示（不是静默按默认关）。
                    if container.czfPlistReadFailed {
                        Text("容器配置文件读取失败，下面开关显示的可能不是实际配置。")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                    HStack {
                        Text("lc.container.containerName".loc)
                        Spacer()
                        TextField("lc.container.containerName".loc, text: $typingContainerName)
                            .multilineTextAlignment(.trailing)
                            .onSubmit {
                                // 3.8.566（L97）：在用时 saveContainer 拒存，
                                // 但名字已在上面改了内存——提示报错的同时
                                // 列表却显示新名，重启又变回旧名；存失败
                                // 时把内存名字与输入框都还原，拒存就是没改。
                                let oldName = container.name
                                container.name = typingContainerName
                                if !saveContainer() {
                                    container.name = oldName
                                    typingContainerName = oldName
                                }
                            }
                    }
                    HStack {
                        Text("lc.container.containerFolderName".loc)
                        Spacer()
                        Text(container.folderName)
                            .foregroundStyle(.gray)
                    }
                    Toggle(isOn: Binding(
                        get: { container.isolateAppGroup },
                        set: { newValue in
                            // 3.8.900（L569-6）：在用时拒存，内存里的开关也必须还原——
                            // Toggle 先写内存、onChange 再调 saveContainer()，在用时
                            // saveContainer() 拒存报错，但开关已留在开的位置（L97
                            // 只修了名字栏，三个开关漏了同款）；reloadInfoPlist()
                            // 只重读 infoDict、不回写 @Published 属性，重进页面开关
                            // 仍显示开、重启才变回关，用户以为已隔离、其实下次启动
                            // 仍按旧配置跑。存失败就地把开关拨回旧值（同步做，
                            // 不走 onChange，无往复触发；didSet 已生成的伪装值
                            // 留着无害——下次成功打开时复用同一套固定值）。
                            let oldValue = container.isolateAppGroup
                            container.isolateAppGroup = newValue
                            if !saveContainer() {
                                container.isolateAppGroup = oldValue
                            }
                        }
                    )) {
                        Text("lc.container.isolateAppGroup".loc)
                    }
                    
                    if let settingsBundle {
                        NavigationLink {
                            AppPreferenceView(bundleId: delegate.getBundleId(), settingsBundle: settingsBundle, containerURL: delegate.getContainerURL(container: container))
                        } label: {
                            Text("lc.container.preferences".loc)
                        }
                    }
                    if container.folderName == uiDefaultDataFolder {
                        Text("lc.container.alreadyDefaultContainer".loc)
                            .foregroundStyle(.gray)
                    } else {
                        Button {
                            setAsDefault()
                        } label: {
                            Text("lc.container.setDefaultContainer".loc)
                        }
                    }
                } footer: {
                    Text("lc.container.defaultContainerDesc".loc)
                }
                
                Section {
                    Toggle(isOn: Binding(
                        get: { container.spoofIdentifierForVendor },
                        set: { newValue in
                            // 3.8.900（L569-6）：同 isolateAppGroup——在用时拒存，开关拨回旧值。
                            let oldValue = container.spoofIdentifierForVendor
                            container.spoofIdentifierForVendor = newValue
                            if !saveContainer() {
                                container.spoofIdentifierForVendor = oldValue
                            }
                        }
                    )) {
                        Text("lc.container.spoofIdentifierForVendor".loc)
                    }
                    
                    if container.spoofIdentifierForVendor {
                        HStack {
                            Text("UUID")
                            TextField("lc.common.auto".loc, text: $typingIDFV)
                                .multilineTextAlignment(.trailing)
                                .onSubmit {
                                    saveIDFV()
                                }
                        }
                    }
                }

                Section {
                    Toggle(isOn: Binding(
                        get: { container.spoofDeviceFingerprint },
                        set: { newValue in
                            // 3.8.900（L569-6）：同 isolateAppGroup——在用时拒存，开关拨回旧值。
                            let oldValue = container.spoofDeviceFingerprint
                            container.spoofDeviceFingerprint = newValue
                            if !saveContainer() {
                                container.spoofDeviceFingerprint = oldValue
                            }
                        }
                    )) {
                        Text("lc.container.spoofDeviceFingerprint".loc)
                    }

                    // 指纹值只读展示：打开时自动生成、固定不变，
                    // 让用户一眼看出每个分身是哪套环境。
                    if container.spoofDeviceFingerprint {
                        HStack {
                            Text("IDFA")
                            Spacer()
                            Text(container.spoofedAdvertisingIdentifier ?? "")
                                .foregroundStyle(.gray)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        HStack {
                            Text("lc.container.spoofedDeviceName".loc)
                            Spacer()
                            Text(container.spoofedDeviceName ?? "")
                                .foregroundStyle(.gray)
                        }
                        HStack {
                            Text("lc.container.spoofedSystemVersion".loc)
                            Spacer()
                            Text(container.spoofedSystemVersion ?? "")
                                .foregroundStyle(.gray)
                        }
                        HStack {
                            Text("lc.container.spoofedMachine".loc)
                            Spacer()
                            Text(container.spoofedMachine ?? "")
                                .foregroundStyle(.gray)
                        }
                        HStack {
                            Text("lc.container.spoofedRegion".loc)
                            Spacer()
                            Text(container.spoofedRegion ?? "")
                                .foregroundStyle(.gray)
                        }
                        // 每分身单独代理：用户自己填 host + 端口，
                        // 留空 = 不走代理。填错代理会让客端联网断，
                        // 只在 host 非空且端口是 1...65535 时存。
                        HStack {
                            Text("lc.container.spoofedProxyHost".loc)
                            Spacer()
                            TextField("lc.container.spoofedProxyHostPlaceholder".loc, text: $typingProxyHost)
                                .multilineTextAlignment(.trailing)
                                .autocapitalization(.none)
                                .disableAutocorrection(true)
                                .onSubmit {
                                    saveProxy()
                                }
                        }
                        HStack {
                            Text("lc.container.spoofedProxyPort".loc)
                            Spacer()
                            TextField("lc.container.spoofedProxyPortPlaceholder".loc, text: $typingProxyPort)
                                .multilineTextAlignment(.trailing)
                                .keyboardType(.numberPad)
                                .onSubmit {
                                    saveProxy()
                                }
                        }
                    }
                }

                // 3.8.754（功能⑤第一阶段）：每容器虚拟定位——独立
                // 开关，与指纹伪装互不依赖；经纬度手填或点城市
                // 预设，存进容器 plist，客端钩子启动时读、运行
                // 中按 plist 文件变化重读（第七十八版热切换）。
                // 第八十版：本区保存在容器在用时走定位专用合并
                // 写（saveContainerForLocation），改完即时生效；
                // 本页其余设置项在用时仍拒存，见 saveContainer。
                // 第七十八版同区加朝向伪造（子开关+角度）。
                // 标题硬编码中文（复制容器/浏览文件同款先例，
                // 0 新 key）。
                Section {
                    Toggle(isOn: Binding(
                        get: { container.spoofLocation },
                        set: { newValue in
                            // 第八十版：定位组走 saveContainerForLocation
                            // ——在用时合并写即时生效；写失败才拨回旧值。
                            let oldValue = container.spoofLocation
                            container.spoofLocation = newValue
                            if !saveContainerForLocation() {
                                container.spoofLocation = oldValue
                            }
                        }
                    )) {
                        Text("虚拟定位")
                    }

                    if container.spoofLocation {
                        HStack {
                            Text("纬度")
                            Spacer()
                            TextField("如 39.9042", text: $typingLatitude)
                                .multilineTextAlignment(.trailing)
                                .keyboardType(.numbersAndPunctuation)
                                .autocapitalization(.none)
                                .disableAutocorrection(true)
                                .onSubmit {
                                    saveLocation()
                                }
                        }
                        HStack {
                            Text("经度")
                            Spacer()
                            TextField("如 116.4074", text: $typingLongitude)
                                .multilineTextAlignment(.trailing)
                                .keyboardType(.numbersAndPunctuation)
                                .autocapitalization(.none)
                                .disableAutocorrection(true)
                                .onSubmit {
                                    saveLocation()
                                }
                        }
                        // 常用城市预设：一键填入标准坐标并保存。
                        HStack {
                            Text("常用城市")
                            Spacer()
                            Button("北京") { applyLocationPreset(lat: 39.9042, lon: 116.4074) }
                                .buttonStyle(.borderless)
                            Button("上海") { applyLocationPreset(lat: 31.2304, lon: 121.4737) }
                                .buttonStyle(.borderless)
                            Button("纽约") { applyLocationPreset(lat: 40.7128, lon: -74.0060) }
                                .buttonStyle(.borderless)
                            Button("东京") { applyLocationPreset(lat: 35.6762, lon: 139.6503) }
                                .buttonStyle(.borderless)
                        }
                        // 3.8.755（功能⑤第二阶段）：地图选点——拖
                        // 地图让中心十字对准目标，确认后把坐标换算
                        // 成 WGS-84 回填，走 applyLocationPreset 同
                        // 一保存入口（同一校验、同一拒存还原）。
                        NavigationLink {
                            CZFLocationMapPickerView(
                                initialLat: container.spoofedLatitude,
                                initialLon: container.spoofedLongitude
                            ) { lat, lon in
                                applyLocationPreset(lat: lat, lon: lon)
                            }
                        } label: {
                            Text("在地图上选点")
                        }
                        // 第七十八版：朝向伪造——虚拟定位的子开关，
                        // 角度按指南针读数（0=北、90=东）；开开关
                        // 时没填过角度默认给 0（北）。存法与定位
                        // 开关同款（第八十版起走定位保存路，在用
                        // 时合并写即时生效）；写失败把开关拨回旧值。
                        Toggle(isOn: Binding(
                            get: { container.spoofHeading },
                            set: { newValue in
                                let oldValue = container.spoofHeading
                                container.spoofHeading = newValue
                                if newValue && container.spoofedHeading == nil {
                                    container.spoofedHeading = 0
                                    typingHeading = "0"
                                }
                                if !saveContainerForLocation() {
                                    container.spoofHeading = oldValue
                                }
                            }
                        )) {
                            Text("伪造朝向")
                        }
                        if container.spoofHeading {
                            HStack {
                                Text("朝向（度）")
                                Spacer()
                                TextField("0 到 359，如 90", text: $typingHeading)
                                    .multilineTextAlignment(.trailing)
                                    .keyboardType(.numbersAndPunctuation)
                                    .autocapitalization(.none)
                                    .disableAutocorrection(true)
                                    .onSubmit {
                                        saveHeading()
                                    }
                            }
                            HStack {
                                Text("方向")
                                Spacer()
                                Button("北") { applyHeadingPreset(0) }
                                    .buttonStyle(.borderless)
                                Button("东") { applyHeadingPreset(90) }
                                    .buttonStyle(.borderless)
                                Button("南") { applyHeadingPreset(180) }
                                    .buttonStyle(.borderless)
                                Button("西") { applyHeadingPreset(270) }
                                    .buttonStyle(.borderless)
                            }
                            Text("朝向按指南针读数：0 是北、90 是东、180 是南、270 是西。这个容器里的 App 读到的指南针方向就是这个值；关掉开关就恢复真实朝向。")
                                .font(.footnote)
                                .foregroundStyle(.gray)
                        }
                        Text("开启后，这个容器里的 App 读到的定位就是上面这组坐标。容器没在运行时，改完下次打开那个 App 时生效；正在运行时改，定位马上换成新值、不用重开。经纬度没填对时不会生效，App 读到的还是真实定位。")
                            .font(.footnote)
                            .foregroundStyle(.gray)
                    }
                }

                Section {
                    if inUse {
                        Text("lc.container.inUse".loc)
                            .foregroundStyle(.gray)
                        // 3.8.753（新功能④）：浏览文件是纯只读的，
                        // 容器在用时也能看（与下面不在用分支同款入口）。
                        czfBrowseFilesLink
                    } else {
                        // 3.8.753（新功能④）：应用内浏览文件——与“打开
                        // 数据文件夹”并列、不替换它；放在共享判断之外：
                        // 共享容器没书签时原来连跳转按钮都没有，这里
                        // 照样能进（共享数据夹在本 App 分组里、路径
                        // 解析得到，浏览器内逐级看）。
                        czfBrowseFilesLink
                        if !container.isShared || container.storageBookMark != nil {
                            Button {
                                openDataFolder()
                            } label: {
                                Text("lc.appBanner.openDataFolder".loc)
                            }
                            Button {
                                unbindContainer()
                            } label: {
                                Text("lc.container.unbind".loc)
                            }
                        }
                        // 3.8.645（F3）：复制容器——与“打开数据文件夹”并列，
                        // 非 destructive；仅本地容器（storageBookMark == nil，
                        // 与下面“移除容器”同款条件）时显示，在用时整个
                        // else 分支都不进（上面 inUse 分支只显示一行提示）。
                        // 标题硬编码中文，沿用长按菜单“复制 Bundle ID”/
                        // “置顶”先例。0 新 key。
                        if container.storageBookMark == nil {
                            Button {
                                Task { await duplicateContainer() }
                            } label: {
                                Text(czfDuplicating ? "正在复制…" : "复制容器")
                            }
                            .disabled(czfDuplicating)
                        }
                        Button(role:.destructive) {
                            Task { await deleteData() }
                        } label: {
                            Text("lc.container.deleteData".loc)
                        }
                        
                        Button(role:.destructive) {
                            Task { await cleanUpKeychain() }
                        } label: {
                            Text("lc.settings.cleanKeychain".loc)
                        }
                        
                        if(container.storageBookMark == nil) {
                            Button(role:.destructive) {
                                Task { await removeContainer() }
                            } label: {
                                Text("lc.container.removeContainer".loc)
                            }
                        }

                    }
                } footer: {
                    // 3.8.645（F3）：复制只复制文件数据，登录需重新登录——
                    // 写在按钮旁（与成功提示同款文案），在用/外置时不显示
                    //（那时复制按钮本身也不显示）。
                    if !inUse, container.storageBookMark == nil {
                        Text("复制容器只复制文件数据，登录需重新登录。")
                    }
                }
            } else {
                Section {
                    // 3.8.900（L570-4）：解析是同步的（LCContainer
                    // convenience init 里当场解，无异步解析路、
                    // bookmarkResolveContinuation 全仓无写点），
                    // 走到这里就是书签在、URL 解不出 = 已死，
                    // 不是“正在解析”——原来按 bookmarkResolved
                    // 分两句，C1 把死书签的标志改回 false 后，
                    // 死书签会错显示“正在解析”、用户会一直等。
                    // 死书签只有“不可用”这一句。
                    Text("lc.container.externalStorageUnavailable".loc)

                }

                // 3.8.753（新功能④）：入口可见性——死书签容器也挂
                // “浏览文件”，点了说明为什么看不了，不静默缺席。
                Section {
                    Button {
                        errorInfo = "这个容器的数据放在外置文件夹里，但那个文件夹现在找不到了（可能被移动或删除），所以暂时看不了里面的文件。"
                        errorShow = true
                    } label: {
                        Text("浏览文件")
                    }
                }

                Section {
                    Button(role:.destructive) {
                        Task { await removeContainer() }
                    } label: {
                        Text("lc.container.removeContainer".loc)
                    }
                }
            }
        }
        .navigationTitle(container.name)
        .navigationBarTitleDisplayMode(.inline)
        // 3.8.589（L121）：同一视图挂多个 .alert/.confirmationDialog 只有最后一个生效——
        // SwiftUI 同一分支只认最外层一个弹窗（sarunw 实证，L120 同款）。
        // 各挪一个 background 叶子、各占一条分支，宿主链上不再留弹窗类修饰符；触发点与按钮一字不动。
        .background(
            EmptyView()
                .alert("lc.common.error".loc, isPresented: $errorShow){
                } message: {
                    Text(errorInfo)
                }
        )
        // 3.8.589（L121）：同款——也挪 background 叶子。
        .background(
            EmptyView()
                .alert("lc.common.success".loc, isPresented: $successShow){
                } message: {
                    Text(successInfo)
                }
        )
        
        // 3.8.589（L121）：同款——也挪 background 叶子。
        .background(
            EmptyView()
                .alert("lc.container.removeContainer".loc, isPresented: $removeContainerAlert.show) {
                    Button(role: .destructive) {
                        removeContainerAlert.close(result: true)
                    } label: {
                        Text("lc.common.delete".loc)
                    }
                    Button("lc.common.cancel".loc, role: .cancel) {
                        removeContainerAlert.close(result: false)
                    }
                } message: {
                    Text("lc.container.removeContainerDesc".loc)
                }
        )
        
        // 3.8.589（L121）：同款——也挪 background 叶子。
        .background(
            EmptyView()
                .alert("lc.container.deleteData".loc, isPresented: $deleteDataAlert.show) {
                    Button(role: .destructive) {
                        deleteDataAlert.close(result: true)
                    } label: {
                        Text("lc.common.delete".loc)
                    }
                    Button("lc.common.cancel".loc, role: .cancel) {
                        deleteDataAlert.close(result: false)
                    }
                } message: {
                    Text("lc.container.deleteDataDesc".loc)
                }
        )
        
        // 3.8.589（L121）：同款——也挪 background 叶子。
        .background(
            EmptyView()
                .alert("lc.settings.cleanKeychain".loc, isPresented: $removeKeychainAlert.show) {
                    Button(role: .destructive) {
                        removeKeychainAlert.close(result: true)
                    } label: {
                        Text("lc.common.delete".loc)
                    }
                    Button("lc.common.cancel".loc, role: .cancel) {
                        removeKeychainAlert.close(result: false)
                    }
                } message: {
                    Text("lc.container.removeKeychainDesc".loc)
                }
        )

        // 3.8.752：同款——也挪 background 叶子。复制容器身份二选一，
        // 标题与按钮硬编码中文（复制容器按钮同款先例，0 新 key）；
        // 默认推荐“换一套新身份”（列第一位并标推荐）。
        .background(
            EmptyView()
                .alert("复制容器", isPresented: $czfDuplicateIdentityAlert.show) {
                    Button {
                        czfDuplicateIdentityAlert.close(result: true)
                    } label: {
                        Text("换一套新身份（推荐）")
                    }
                    Button {
                        czfDuplicateIdentityAlert.close(result: false)
                    } label: {
                        Text("沿用源容器身份")
                    }
                    Button("lc.common.cancel".loc, role: .cancel) {
                        czfDuplicateIdentityAlert.close(result: nil)
                    }
                } message: {
                    Text("换一套新身份：副本的 IDFA、设备名、系统版本、机型、地区、IDFV 全部重新生成，两个分身在平台眼里是两台不同的设备。沿用源容器身份：身份与源容器完全一样（现在的行为）。")
                }
        )
        .onAppear() {
            container.reloadInfoPlist()
            if let spoofedIDFV = container.spoofedIdentifier {
                typingIDFV = spoofedIDFV
            }
            typingProxyHost = container.spoofedProxyHost ?? ""
            typingProxyPort = container.spoofedProxyPort > 0 ? "\(container.spoofedProxyPort)" : ""
            typingLatitude = container.spoofedLatitude.map { "\($0)" } ?? ""
            typingLongitude = container.spoofedLongitude.map { "\($0)" } ?? ""
            typingHeading = container.spoofedHeading.map { "\($0)" } ?? ""
            settingsBundle = delegate.getSettingsBundle()
            runningLC = LCSharedUtils.getContainerUsingLCScheme(withFolderName: container.folderName)
            inUse = runningLC != nil
        }
        .onDisappear {
            // 离开页面时把未按回车的改动存回去（两个输入框原来
            // 只在 onSubmit 写回，直接返回改动就丢了）。
            // 写回就是 onSubmit 调的同款轻量保存（只写容器元数据、
            // 不改目录名），进偏好设置子页面时也会触发，幂等、无害。
            // IDFV 只在改过且是合法 UUID 时存：非法输入在离开时
            // 静默丢弃（提交时的报错通道还在），免得在正在消失的
            // 视图上弹 alert；在用容器时 saveContainer 会拒存，
            // 报错 alert 同样可能弹不出，改动丢弃，与原来一致。
            if typingContainerName != container.name {
                // 3.8.566（L97）：同 onSubmit——在用时拒存，内存名字
                // 却已改了，离开页面后列表显示新名、重启变回旧名，
                // 注释说的“改动丢弃”并没有丢弃；存失败时还原内存名。
                let oldName = container.name
                container.name = typingContainerName
                if !saveContainer() {
                    container.name = oldName
                }
            }
            if !typingIDFV.isEmpty, typingIDFV != (container.spoofedIdentifier ?? ""), UUID(uuidString: typingIDFV) != nil {
                // 3.8.900（L573-3）：离页静默存——在用时拒存不弹错。
                saveIDFV(silent: true)
            }
            if typingProxyHost != (container.spoofedProxyHost ?? "") || typingProxyPort != (container.spoofedProxyPort > 0 ? "\(container.spoofedProxyPort)" : "") {
                saveProxy(silent: true)
            }
            if typingLatitude != (container.spoofedLatitude.map { "\($0)" } ?? "") || typingLongitude != (container.spoofedLongitude.map { "\($0)" } ?? "") {
                saveLocation(silent: true)
            }
            if container.spoofHeading, typingHeading != (container.spoofedHeading.map { "\($0)" } ?? "") {
                saveHeading(silent: true)
            }
        }
        
    }
    
    func saveIDFV(silent: Bool = false) {
        guard let newIDFV = UUID(uuidString: typingIDFV) else {
            if !silent {
                errorInfo = "lc.container.invalidIDFV".loc
                errorShow = true
            }
            return
        }
        // 3.8.900（L573-3）：IDFV 原来直调 delegate.saveContainer——
        // 那里没有在用拦截（LCAppSettingsView:1490 只写盘），容器
        // 正在运行时名字栏/三个开关都会被 saveContainer() 拒存，
        // 唯独 IDFV 改了就存进去了：下次启动客端按新 IDFV 跑，
        // 用户却以为“在用时改不了”。走带拦截的 saveContainer()，
        // 拒存时内存值与输入框都还原（L97/L569-6 同款）；离页
        // 静默路（onDisappear）不弹错，改动直接丢弃。
        let oldIDFV = container.spoofedIdentifier
        container.spoofedIdentifier = newIDFV.uuidString
        if !saveContainer(showError: !silent) {
            container.spoofedIdentifier = oldIDFV
            typingIDFV = oldIDFV ?? ""
        }
    }

    func saveProxy(silent: Bool = false) {
        // host 留空 = 不走代理（同时清端口）；端口只认 1...65535。
        // 3.8.900（L568-22）：端口非法时原来直接 return，host 也
        // 跟着静默丢了——用户填了 host、端口留空/填 99999，按回车
        // 或离页后重进 host 栏是空的，全程无任何提示（端口栏是
        // numberPad、无回车键，onSubmit 主要靠 host 栏回车或离页
        // 触发，留空端口 `Int("")` 得 0，正好撞上这条 return）。
        // 提交路（onSubmit）非法时报出来、保留输入框内容供修正；
        // 离开路（onDisappear）仍静默丢弃，与 IDFV 离开时丢弃非法
        // 输入同款。
        let host = typingProxyHost.trimmingCharacters(in: .whitespaces)
        let port = Int(typingProxyPort.trimmingCharacters(in: .whitespaces)) ?? 0
        // 3.8.900（L573-3）：同 saveIDFV——代理原来也直调
        // delegate.saveContainer，绕过在用拦截；在用时拒存，
        // 内存值与输入框都还原。
        let oldHost = container.spoofedProxyHost
        let oldPort = container.spoofedProxyPort
        if host.isEmpty {
            container.spoofedProxyHost = nil
            container.spoofedProxyPort = 0
        } else if (1...65535).contains(port) {
            container.spoofedProxyHost = host
            container.spoofedProxyPort = port
        } else {
            if !silent {
                errorInfo = "代理端口须为 1–65535".loc
                errorShow = true
            }
            return
        }
        if !saveContainer(showError: !silent) {
            container.spoofedProxyHost = oldHost
            container.spoofedProxyPort = oldPort
            typingProxyHost = oldHost ?? ""
            typingProxyPort = oldPort > 0 ? "\(oldPort)" : ""
        }
    }

    func saveLocation(silent: Bool = false) {
        // 3.8.754（功能⑤第一阶段）：纬度 -90...90、经度
        // -180...180，两个都合法才存（Double("nan") 解析得出
        // NaN，范围 contains 对 NaN 恒 false，会被这里拒掉；
        // 客端装钩前还有一遍同样的校验）。提交路（onSubmit/
        // 预设）非法时报错、保留输入框内容供修正；离页路静默
        // 丢弃，与 saveProxy 同款。拒存时内存值与输入框还原。
        // 第八十版：保存改走 saveContainerForLocation——不在用
        // 时整份保存（原行为），在用时只合并定位键、即时生效，
        // 写失败同样回滚。
        let latText = typingLatitude.trimmingCharacters(in: .whitespaces)
        let lonText = typingLongitude.trimmingCharacters(in: .whitespaces)
        guard let lat = Double(latText), let lon = Double(lonText),
              (-90.0...90.0).contains(lat), (-180.0...180.0).contains(lon) else {
            if !silent {
                errorInfo = "经纬度不对：纬度要在 -90 到 90 之间、经度要在 -180 到 180 之间"
                errorShow = true
            }
            return
        }
        let oldLat = container.spoofedLatitude
        let oldLon = container.spoofedLongitude
        container.spoofedLatitude = lat
        container.spoofedLongitude = lon
        if !saveContainerForLocation(showError: !silent) {
            container.spoofedLatitude = oldLat
            container.spoofedLongitude = oldLon
            typingLatitude = oldLat.map { "\($0)" } ?? ""
            typingLongitude = oldLon.map { "\($0)" } ?? ""
        }
    }

    func applyLocationPreset(lat: Double, lon: Double) {
        typingLatitude = "\(lat)"
        typingLongitude = "\(lon)"
        saveLocation()
    }

    func saveHeading(silent: Bool = false) {
        // 第七十八版：朝向 0<=deg<360 才存（Double("nan") 的
        // 范围 contains 恒 false 会被自然拒掉；客端与钩子内
        // 还有同口径校验）。拒存时内存值与输入框还原，与
        // saveLocation 同款。
        let text = typingHeading.trimmingCharacters(in: .whitespaces)
        guard let deg = Double(text), (0.0..<360.0).contains(deg) else {
            if !silent {
                errorInfo = "朝向不对：填 0 到 359 之间的数字（0 是北、90 是东、180 是南、270 是西）"
                errorShow = true
            }
            return
        }
        let oldHeading = container.spoofedHeading
        container.spoofedHeading = deg
        if !saveContainerForLocation(showError: !silent) {
            container.spoofedHeading = oldHeading
            typingHeading = oldHeading.map { "\($0)" } ?? ""
        }
    }

    func applyHeadingPreset(_ deg: Double) {
        typingHeading = "\(Int(deg))"
        saveHeading()
    }

    // 3.8.566（L97）：拒存时返回 false——名字先改内存再调保存，
    // 在用时保存被拒、内存里的名字却已改了，列表当场显示新名、
    // 重启又变回旧名，拒存等于没拒；调用方存失败时把名字还原。
    @discardableResult
    func saveContainer(showError: Bool = true) -> Bool {
        if let usingLC = LCSharedUtils.getContainerUsingLCScheme(withFolderName: container.folderName) {
            // 3.8.900（L573-3）：离页静默路（saveIDFV/saveProxy 的
            // silent:true）拒存时不弹错——正在消失的视图上弹 alert
            // 可能弹不出来，改动直接丢弃，与 IDFV 离开时丢弃非法
            // 输入同款；其余调用点默认弹错，行为不变。
            if showError {
                errorInfo = "lc.container.inUseBy %@".localizeWithFormat(usingLC)
                errorShow = true
            }
            return false
        }
        
        // 3.8.720（B-1）：plist 读失败时禁存——infoDict 已是 nil，
        // keychainGroupId 回 -1，存进去就把 -1 写进盘、原配置
        // 被内存默认值覆盖，登录态与配置一起丢；拒存并报错，
        // 让用户先处理损坏的 plist（写盘层的 -1 拦截是第二道闸）。
        if container.czfPlistReadFailed {
            if showError {
                errorInfo = "容器配置文件读取失败，本次修改没有保存，请先检查容器数据是否完好。"
                errorShow = true
            }
            return false
        }
        
        delegate.saveContainer(container: container)
        // 3.8.718（B-2）：写盘失败不再当成功——makeLCContainerInfoPlist
        // 里 .atomic 写失败会置 czfPlistWriteFailed；这里报出来并
        // 返回 false，调用方的 Toggle 拨回旧值（L569-6 同款），开关
        // 不再看着改了、重进变回去。
        if container.czfPlistWriteFailed {
            if showError {
                errorInfo = "容器配置保存失败，刚才的修改没有存住，请重试。"
                errorShow = true
            }
            return false
        }
        return true
    }

    // 第八十版：定位组的保存路——容器不在用时直接走原
    // saveContainer 整份保存，行为逐字不变；在用时只把定位五键
    // 合并写回 plist（LCContainer.czfMergeWriteLocationKeysToPlist），
    // 客端钩子按 mtime 热重读（第七十八版），写完即时生效。拒存
    // 的收窄只限定位组：名字/隔离/指纹/代理等其余设置项仍走
    // saveContainer 的在用拒存，一字未动。非静默路在用写成功时
    // 给「已即时生效」成功提示；写失败按既有保存失败文案报错
    // 并返回 false，调用方照旧回滚内存值与输入框。
    @discardableResult
    func saveContainerForLocation(showError: Bool = true) -> Bool {
        if LCSharedUtils.getContainerUsingLCScheme(withFolderName: container.folderName) == nil {
            return saveContainer(showError: showError)
        }
        // 与 saveContainer 同款第二道闸：plist 读坏了不许存
        //（合并写内部读不到盘面同样会拒，这里先拦、口径一致）。
        if container.czfPlistReadFailed {
            if showError {
                errorInfo = "容器配置文件读取失败，本次修改没有保存，请先检查容器数据是否完好。"
                errorShow = true
            }
            return false
        }
        if container.czfMergeWriteLocationKeysToPlist() {
            if showError {
                successInfo = "已保存。这个容器里的 App 正在运行，定位已即时生效，不用重开。"
                successShow = true
            }
            return true
        }
        if showError {
            errorInfo = "容器配置保存失败，刚才的修改没有存住，请重试。"
            errorShow = true
        }
        return false
    }

    // 3.8.753（新功能④）：浏览文件的根路径——与 openDataFolder 同一
    // 路径来源：本地/共享容器用 containerURL（本地 = dataPath/<夹名>、
    // 共享 = lcGroupDataPath/<夹名>）；外置容器只认书签解析出的
    // resolvedContainerURL。书签已死时 containerURL 会回落到本地同名
    // 路径——那不是真数据（convenience init 还会顺手建空壳目录），
    // 绝不能拿来当浏览根，所以死书签返回 nil、入口改走死书签分支
    // 的说明按钮。正常分支里外置容器恒有 resolvedContainerURL
    //（本页 body 的顶层条件已挡），nil 只出现在死书签分支。
    private var czfBrowseRootURL: URL? {
        if container.storageBookMark != nil {
            return container.bookmarkResolved ? container.resolvedContainerURL : nil
        }
        return container.containerURL
    }

    // 3.8.753（新功能④）：浏览入口（标题硬编码中文，与本页“复制
    // 容器”同款先例，0 新本地化键）。外置容器浏览期间要持有安全
    // 作用域访问权，needsScope 只对外置且已解析的容器为真（仓库
    // 惯例：bookmarkResolved && startAccessing…，见 deleteData）。
    @ViewBuilder
    private var czfBrowseFilesLink: some View {
        if let rootURL = czfBrowseRootURL {
            NavigationLink {
                CZFContainerFileBrowserView(
                    rootURL: rootURL,
                    needsScope: container.storageBookMark != nil && container.bookmarkResolved,
                    title: container.name
                )
            } label: {
                Text("浏览文件")
            }
        }
    }

    func openDataFolder() {
        // 3.8.900（L572-5）：外置容器（storageBookMark != nil）的数据根本不在
        // dataPath 下，住在用户自选的外置位置（containerURL = 解析出的书签 URL）；
        // 原来无条件拼 shareddocuments://dataPath/<夹名>，文件 App 打开的是不
        // 存在的本地路径，用户到不了自己的外置数据夹。外置容器直接开解析出的
        // URL（D:7322 外部备份文件夹同款：文件 App 对 File Provider 位置一般能接
        // 住）；书签已死（解析不出）时走错误通道，不开错路。本地容器走下面原路。
        if container.storageBookMark != nil {
            if container.bookmarkResolved, let resolvedURL = container.resolvedContainerURL {
                UIApplication.shared.open(resolvedURL)
            } else {
                errorInfo = "无法打开数据文件夹"
                errorShow = true
            }
            return
        }
        // 文件夹名含空格时 URL(string:) 直接返回 nil，原来
        // url! 强解包点一下就闪退；先 percent-encoding 再拼，
        // 拼不出走现有错误提示通道，不强解包。
        guard let encodedName = container.folderName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string:"shareddocuments://\(LCPath.dataPath.path)/\(encodedName)") else {
            errorInfo = "无法打开数据文件夹"
            errorShow = true
            return
        }
        UIApplication.shared.open(url)
    }
    
    func setAsDefault() {
        delegate.setDefaultContainer(container: container)
    }
    
    func removeContainer() async {
        // 3.8.579（L399-1）：本函数从按钮的裸 Task 调来（:229/:249）、不在主 actor 上；errorInfo/errorShow 是 @State（:38-39），dismiss 与 delegate.unbindContainer 写 @Published（LCAppSettingsView:1417），离主线程写报 Publishing changes、容器列表可能不刷新、详情页可能关不掉（L40/L44 同款——L40 只修了新建/导入两路，删容器这路漏了）。isOwningAppLaunching() 读 sharedModel.apps 数组（L383-1 同款）也一并回主线程取；删文件本身留外面。deleteData/cleanUpKeychain 同款。
        if let usingLC = LCSharedUtils.getContainerUsingLCScheme(withFolderName: container.folderName) {
            await MainActor.run {
                errorInfo = "lc.container.inUseBy %@".localizeWithFormat(usingLC)
                errorShow = true
            }
            return
        }
        // 锁是客在 bootstrap 时才写：启动/签名进行中（宿主侧，
        // 锁还没写）删容器，客会起进已删文件夹、报错或重建空
        // 容器。宿主侧现成状态：模型正在启动或签名中，且选中的
        // 正是本容器时拦住；删的是同 App 别的容器不拦（启动
        // 只用选中那个）。不新造锁基础设施。
        if await MainActor.run(body: { isOwningAppLaunching() }) {
            await MainActor.run {
                errorInfo = "App 正在启动或签名中，稍后再删。"
                errorShow = true
            }
            return
        }
        guard let ans = await removeContainerAlert.open(), ans else {
            return
        }
        // 3.8.900（L602-C#2）：只在本地容器删盘成功后才清名单里的夹名——
        // 外置只解绑、文件夹还在，不清名；走到尾部即删盘已成功（失败路
        // 前面已 return）。不清的话同会话再点“清理闲置文件夹”必报一
        // 条幽灵失败，直到重启冷扫描重建名单才消失。
        let czfDeletedLocalFolder = container.storageBookMark == nil
        do {
            // 3.8.900（L566-3）：外置容器（storageBookMark != nil）是用户
            // 自管的外置文件夹，本来就不该由本 App 删盘——只解绑、不删文件。
            // 书签已死时 containerURL 还会回落到本地 dataPath/<folderName>，
            // removeItem 必抛（外置夹根本不在那里），unbind 一行都走不到、
            // 条目永远删不掉；同名本地夹恰好存在时还会删错。本地容器才删盘。
            if container.storageBookMark == nil {
                let fm = FileManager.default
                // 3.8.900（L602-C#1）：先取组号再删盘——keychainGroupId 是
                // 惰性读盘值，plist 随文件夹一起删、删后读不到；删完调
                // removeAppKeychain 清本夹令牌（-1 → nil 走 128 组全扫，
                // D:2117 同款），否则组号回池后新容器抽中同组就继承
                // 已删分身的登录态。外置只解绑那路不动。
                let czfGid = container.keychainGroupId
                try fm.removeItem(at: container.containerURL)
                LCUtils.removeAppKeychain(dataUUID: container.folderName, keychainGroupId: czfGid >= 0 ? czfGid : nil)
            }
        } catch {
            await MainActor.run {
                errorInfo = error.localizedDescription
                errorShow = true
            }
            return
        }
        
        await MainActor.run {
            // 3.8.660（B3）：删容器后按大小排序仍用旧数——大小缓存
            // （CZFAppSizeCache）只在安装/恢复两路失效，删容器不调
            // removeSize；且 removeSize 不发 onChange、删容器也不
            // 经过 $apps sink，旧数既不失效也不重算。所属 App 按
            // isOwningAppLaunching 同款在 apps + hiddenApps 里按
            // folderName 找；必须在 unbindContainer 之前取（解绑后
            // uiContainers 里已无本容器、找不到了）；外置只解绑不
            // 删盘、总占用不变，不失效。
            let czfOwningApp = (sharedModel.apps + sharedModel.hiddenApps).first(where: { $0.uiContainers.contains { $0.folderName == container.folderName } })
            dismiss()
            delegate.unbindContainer(container: container)
            if czfDeletedLocalFolder {
                sharedModel.appDataFolderNames.removeAll { $0 == container.folderName }
                if let czfOwningApp, let czfBundlePath = czfOwningApp.appInfo.bundlePath() {
                    CZFAppSizeCache.shared.removeSize(forBundlePath: czfBundlePath)
                    if LCAppSortManager.shared.appSortType == .bySize {
                        CZFAppSizeCache.shared.czfEnsureSizes(for: [czfOwningApp])
                    }
                }
            }
        }
    }
    
    /// 本容器所属 App 是否正在用本容器启动/签名（S2 竞态口子）：
    /// 宿主侧现成状态，不新造锁。isAppRunning 覆盖整个宿主侧启动
    /// 窗口（含签名），isSigningInProgress 覆盖签名段；只认选中
    /// 容器就是本容器的那一个模型，别的容器不误拦。
    private func isOwningAppLaunching() -> Bool {
        // 3.8.900（L596-C #3）：三表口径——只查 apps 时隐藏 App（hiddenApps 表）启动窗口期内删数据/删容器/清钥匙串不受拦；32 位 App 是 apps/hiddenApps 的重叠子集，不用另加第三表。
        guard let app = (sharedModel.apps + sharedModel.hiddenApps).first(where: { $0.uiContainers.contains { $0.folderName == container.folderName } }) else {
            return false
        }
        guard app.uiSelectedContainer?.folderName == container.folderName else {
            return false
        }
        return app.isAppRunning || app.isSigningInProgress
    }

    func unbindContainer() {
        if let usingLC = LCSharedUtils.getContainerUsingLCScheme(withFolderName: container.folderName) {
            errorInfo = "lc.container.inUseBy %@".localizeWithFormat(usingLC)
            errorShow = true
            return
        }
        if isOwningAppLaunching() {
            errorInfo = "App 正在启动或签名中，稍后再操作。"
            errorShow = true
            return
        }

        dismiss()
        delegate.unbindContainer(container: container)
    }
    
    func cleanUpKeychain() async {
        // 3.8.579（L399-1）：同 removeContainer，裸 Task 调来（:222）、@State 写与 isOwningAppLaunching() 的数组读回主线程；钥匙串操作本身留外面（SecItem 线程安全，G3 另案）。
        if let usingLC = LCSharedUtils.getContainerUsingLCScheme(withFolderName: container.folderName) {
            await MainActor.run {
                errorInfo = "lc.container.inUseBy %@".localizeWithFormat(usingLC)
                errorShow = true
            }
            return
        }
        if await MainActor.run(body: { isOwningAppLaunching() }) {
            await MainActor.run {
                errorInfo = "App 正在启动或签名中，稍后再操作。"
                errorShow = true
            }
            return
        }
        guard let ans = await removeKeychainAlert.open(), ans else {
            return
        }
        
        // 3.8.900（L597-C #1）：组号 -1 = 读不到（死书签/缺 plist），不是 0 组；直传 -1 会被 removeAppKeychain 归一到 0 组清错、还报成功。-1 时传 nil 走其已有 128 组全扫分支。
        let czfGid = container.keychainGroupId
        LCUtils.removeAppKeychain(dataUUID: container.folderName, keychainGroupId: czfGid >= 0 ? czfGid : nil)
        // 3.8.900（L566-4）：成功弹窗是死代码——successShow 全文件只有
        // 声明与挂载两处，从没人置 true，清理完页面纹丝不动、用户分
        // 不清成功还是没点上；成功了就报一声，复用已挂好的弹窗。
        await MainActor.run {
            successInfo = "钥匙串已清理"
            successShow = true
        }
    }
    
    /// 3.8.645（F3）：复制源快照——主线程上一次取齐，取后只用本地量，
    /// 中间挂起点不影响（createFolder 同款）。
    private struct CZFDuplicateSource {
        let url: URL
        let name: String
        let isShared: Bool
        let isolateAppGroup: Bool
        let spoofIdentifierForVendor: Bool
        let spoofDeviceFingerprint: Bool
        let spoofedIdentifier: String?
        let spoofedAdvertisingIdentifier: String?
        let spoofedDeviceName: String?
        let spoofedSystemVersion: String?
        let spoofedMachine: String?
        let spoofedRegion: String?
        let spoofedScreenWidth: Double?
        let spoofedScreenHeight: Double?
        let spoofedScreenScale: Double?
        let spoofedLocaleIdentifier: String?
        let spoofedLanguage: String?
        let spoofedTimeZoneName: String?
        let spoofedProxyHost: String?
        let spoofedProxyPort: Int
        let spoofLocation: Bool
        let spoofedLatitude: Double?
        let spoofedLongitude: Double?
        let spoofHeading: Bool
        let spoofedHeading: Double?
    }

    func duplicateContainer() async {
        // 3.8.645（F3）：复制容器——把当前数据文件夹完整复制成一个
        // 新容器（新 UUID 夹名），文件数据跟过去，登录需重新登录。
        // 双守卫照抄 removeContainer/deleteData：客在用、宿主正在
        // 启动/签名时直接弹错，不拷。
        let czfAlreadyDuplicating = await MainActor.run { czfDuplicating }
        guard !czfAlreadyDuplicating else { return }
        await MainActor.run { czfDuplicating = true }
        defer { Task { @MainActor in czfDuplicating = false } }
        if let usingLC = LCSharedUtils.getContainerUsingLCScheme(withFolderName: container.folderName) {
            await MainActor.run {
                errorInfo = "lc.container.inUseBy %@".localizeWithFormat(usingLC)
                errorShow = true
            }
            return
        }
        if await MainActor.run(body: { isOwningAppLaunching() }) {
            await MainActor.run {
                errorInfo = "App 正在启动或签名中，稍后再操作。"
                errorShow = true
            }
            return
        }
        // 组数上限：addContainers 同款判（容器数 +1 超 128 拦）。
        let czfTooMany = await MainActor.run { owningApp.uiContainers.count + 1 > SharedModel.keychainAccessGroupCount }
        if czfTooMany {
            await MainActor.run {
                errorInfo = "lc.container.tooMuchContainers".loc
                errorShow = true
            }
            return
        }
        // 3.8.752：身份二选一——三道守卫都过了才问（问完取消就
        // 不复制，文件夹还没开始拷）；true = 副本换一套新身份，
        // false = 沿用源容器身份（与原来逐字一致）。
        guard let czfNewIdentity = await czfDuplicateIdentityAlert.open() else {
            return
        }
        // 主线程取一次源容器快照（createFolder 同款）：URL、名字、
        // 共享旗、隔离/伪装全套字段；取后只用本地量。
        let src = await MainActor.run {
            CZFDuplicateSource(
                url: container.containerURL,
                name: container.name,
                isShared: container.isShared,
                isolateAppGroup: container.isolateAppGroup,
                spoofIdentifierForVendor: container.spoofIdentifierForVendor,
                spoofDeviceFingerprint: container.spoofDeviceFingerprint,
                spoofedIdentifier: container.spoofedIdentifier,
                spoofedAdvertisingIdentifier: container.spoofedAdvertisingIdentifier,
                spoofedDeviceName: container.spoofedDeviceName,
                spoofedSystemVersion: container.spoofedSystemVersion,
                spoofedMachine: container.spoofedMachine,
                spoofedRegion: container.spoofedRegion,
                spoofedScreenWidth: container.spoofedScreenWidth,
                spoofedScreenHeight: container.spoofedScreenHeight,
                spoofedScreenScale: container.spoofedScreenScale,
                spoofedLocaleIdentifier: container.spoofedLocaleIdentifier,
                spoofedLanguage: container.spoofedLanguage,
                spoofedTimeZoneName: container.spoofedTimeZoneName,
                spoofedProxyHost: container.spoofedProxyHost,
                spoofedProxyPort: container.spoofedProxyPort,
                spoofLocation: container.spoofLocation,
                spoofedLatitude: container.spoofedLatitude,
                spoofedLongitude: container.spoofedLongitude,
                spoofHeading: container.spoofHeading,
                spoofedHeading: container.spoofedHeading
            )
        }
        // 后台整拷文件夹到同根新 UUID 夹（FileManager.copyItem）；
        // 拷失败删残留目标、弹错。
        let newFolderName = NSUUID().uuidString
        let dstURL = src.url.deletingLastPathComponent().appendingPathComponent(newFolderName)
        do {
            try FileManager.default.copyItem(at: src.url, to: dstURL)
        } catch {
            try? FileManager.default.removeItem(at: dstURL)
            await MainActor.run {
                errorInfo = error.localizedDescription
                errorShow = true
            }
            return
        }
        // 拷后删桥文件三件套（LCDataManagementView:6725 同款集合）：
        // 新组钥匙串是空的，旧排队文件留着会在下次启动时把旧登录态
        // 导进新组。
        let czfBridgeFiles = ["CZFKeychainImport.plist", "CZFKeychainDump.plist", "CZFKeychainBridgeStatus.txt"]
        for czfBridgeFile in czfBridgeFiles {
            try? FileManager.default.removeItem(at: dstURL.appendingPathComponent(czfBridgeFile))
        }
        // 建新容器：先抄伪装值、再开旗（applyPlistInfo 同款顺序：
        // didSet 只在 nil 时补生成，旗开着、值却是源容器的旧值，
        // 不会生成新值）；名字是“<原名> 副本”。
        // 3.8.752：选了换新身份时身份值一律不抄（留 nil），开旗后
        // didSet 用现成 czfRandom* 生成器整套生成（IDFV 是新
        // UUID；指纹是 IDFA/设备名/系统版本/机型/地区），屏幕与
        // locale/语言/时区在 didSet 里随新机型/地区派生——与新建
        // 容器开隔离（enableMultiOpenIsolation）同一条生成路径，
        // 不另写随机逻辑；源容器没开伪装时副本也照此开旗，副本
        // 身份才真与源容器不同。代理是用户自填配置、不是身份，
        // 两种选择都照抄；钥匙串组仍走下面全局分配器，不动。
        let newName = "\(src.name) 副本"
        let newContainer = await MainActor.run {
            let c = LCContainer(folderName: newFolderName, name: newName, isShared: src.isShared)
            if !czfNewIdentity {
                c.spoofedIdentifier = src.spoofedIdentifier
                c.spoofedAdvertisingIdentifier = src.spoofedAdvertisingIdentifier
                c.spoofedDeviceName = src.spoofedDeviceName
                c.spoofedSystemVersion = src.spoofedSystemVersion
                c.spoofedMachine = src.spoofedMachine
                c.spoofedRegion = src.spoofedRegion
                c.spoofedScreenWidth = src.spoofedScreenWidth
                c.spoofedScreenHeight = src.spoofedScreenHeight
                c.spoofedScreenScale = src.spoofedScreenScale
                c.spoofedLocaleIdentifier = src.spoofedLocaleIdentifier
                c.spoofedLanguage = src.spoofedLanguage
                c.spoofedTimeZoneName = src.spoofedTimeZoneName
            }
            c.spoofedProxyHost = src.spoofedProxyHost
            c.spoofedProxyPort = src.spoofedProxyPort
            // 3.8.754（功能⑤）：虚拟定位是用户自填配置、不是
            // 设备身份（与代理同款），两种身份选择都照抄；
            // 不抄的话 makeLCContainerInfoPlist 重写 plist 时
            // 会把拷过来的定位配置静默丢掉。
            c.spoofLocation = src.spoofLocation
            c.spoofedLatitude = src.spoofedLatitude
            c.spoofedLongitude = src.spoofedLongitude
            // 第七十八版：朝向与定位同款（用户自填配置、不
            // 是设备身份），两种身份选择都照抄。
            c.spoofHeading = src.spoofHeading
            c.spoofedHeading = src.spoofedHeading
            c.isolateAppGroup = src.isolateAppGroup
            c.spoofIdentifierForVendor = czfNewIdentity ? true : src.spoofIdentifierForVendor
            c.spoofDeviceFingerprint = czfNewIdentity ? true : src.spoofDeviceFingerprint
            return c
        }
        // 钥匙串组走全局分配器（createFolder 同款，三表全扫）：
        // 拷过来的 plist 里是源容器的旧组号，不重分+重写两容器
        // 共用一组会串登录态。
        let freeGroup = await MainActor.run { owningApp.czfFreeKeychainGroup(excluding: newContainer) }
        await MainActor.run {
            owningApp.uiContainers.append(newContainer)
            owningApp.appInfo.containers = owningApp.uiContainers
            sharedModel.appDataFolderNames.append(newFolderName)
        }
        // bundleIdentifier() 读 _info，主线程取（createFolder 同款）；
        // 写盘（makeLCContainerInfoPlist，原子写）仍在外面。
        let czfBid = await MainActor.run { owningApp.appInfo.bundleIdentifier()! }
        newContainer.makeLCContainerInfoPlist(appIdentifier: czfBid, keychainGroupId: freeGroup)
        // 不自动设选中/默认（createFolder 同款：只在 selected == nil
        // 时才设），避免正在用的 App 下次启动切走。
        await MainActor.run {
            // 3.8.752：换了新身份在成功提示里点明，用户能核对选择生效。
            successInfo = czfNewIdentity
                ? "已复制为「\(newName)」，身份已换新，只复制文件数据，登录需重新登录。"
                : "已复制为「\(newName)」，只复制文件数据，登录需重新登录。"
            successShow = true
        }
    }

    func deleteData() async {
        // 3.8.579（L399-1）：同 removeContainer，裸 Task 调来（:217）、@State 写与 isOwningAppLaunching() 的数组读回主线程；删文件本身留外面。
        if let usingLC = LCSharedUtils.getContainerUsingLCScheme(withFolderName: container.folderName) {
            await MainActor.run {
                errorInfo = "lc.container.inUseBy %@".localizeWithFormat(usingLC)
                errorShow = true
            }
            return
        }
        if await MainActor.run(body: { isOwningAppLaunching() }) {
            await MainActor.run {
                errorInfo = "App 正在启动或签名中，稍后再操作。"
                errorShow = true
            }
            return
        }
        guard let ans = await deleteDataAlert.open(), ans else {
            return
        }
        // 3.8.900（L568-16）：外置容器点“删除数据”永远弹错——
        // 列目录/删文件全程没调 startAccessing，外置夹在沙盒
        // 外，contentsOfDirectory 直接抛错进 catch、数据一行
        // 都没删。L39 同款包一层；本地容器 bookmarkResolved
        // 为 false，不碰。须与 L568-12（解析带 scope）合用。
        let czfDidAccess = container.bookmarkResolved && container.containerURL.startAccessingSecurityScopedResource()
        defer { if czfDidAccess { container.containerURL.stopAccessingSecurityScopedResource() } }
        do {
            let fm = FileManager.default
            for file in try fm.contentsOfDirectory(at: container.containerURL, includingPropertiesForKeys: nil) {
                if file.lastPathComponent == "LCContainerInfo.plist" {
                    continue
                }
                try fm.removeItem(at: file)
            }
        } catch {
            await MainActor.run {
                errorInfo = error.localizedDescription
                errorShow = true
            }
            return
        }
        // 3.8.900（L566-4）：同 cleanUpKeychain——成功弹窗死代码，删完
        // 不报一声；删完无错就是成功，报一声。
        await MainActor.run {
            successInfo = "数据已删除"
            successShow = true
            // 3.8.660（B3）：清数据后按大小排序仍用旧数——容器还在、
            // 只是文件清掉了，总占用变小；同 removeContainer，所属
            // App 按 folderName 找、失效 + bySize 下重算（容器未解绑，
            // 这里取用不受顺序影响）。
            if let czfOwningApp = (sharedModel.apps + sharedModel.hiddenApps).first(where: { $0.uiContainers.contains { $0.folderName == container.folderName } }),
               let czfBundlePath = czfOwningApp.appInfo.bundlePath() {
                CZFAppSizeCache.shared.removeSize(forBundlePath: czfBundlePath)
                if LCAppSortManager.shared.appSortType == .bySize {
                    CZFAppSizeCache.shared.czfEnsureSizes(for: [czfOwningApp])
                }
            }
        }
    }
}

// MARK: - 3.8.753（新功能④）：容器数据应用内文件浏览（只读）
//
// 从容器数据目录根逐级进文件夹看文件名/大小/修改时间，点文件走
// 系统分享导出单个文件。纯只读：本节没有任何删除/移动/改名/写入
// 入口；分享传原文件 URL 给系统 share sheet（仓里 ActivityView-
// Controller 惯例），不拷副本、不改原文件。应用内预览（图片/文本）
// v58 不做、已登记，3.8.756（第六十五版）补上，见下方预览一节。

/// 安全作用域持有者：外置容器的根 URL 是书签解出的 security-scoped
/// URL，浏览期间（含进子文件夹的整个过程）必须一直持有访问权——
/// 进浏览器时 start、浏览器根视图销毁时 stop（CZFLocalIpaFolderModel
/// 的 didStartAccessing + deinit 释放同款）。子目录 URL 在根的访问
/// 域内，不逐层另起。本地/共享容器 needsScope 为 false、不调。
final class CZFContainerBrowseAccessHolder: ObservableObject {
    private let rootURL: URL
    private let didAccess: Bool

    init(rootURL: URL, needsScope: Bool) {
        self.rootURL = rootURL
        self.didAccess = needsScope && rootURL.startAccessingSecurityScopedResource()
    }

    deinit {
        if didAccess {
            rootURL.stopAccessingSecurityScopedResource()
        }
    }
}

struct CZFContainerFileEntry: Identifiable {
    let url: URL
    let name: String
    let isDirectory: Bool
    // 大小/时间读不到时为 nil，行上显示“—”，不许崩。
    let size: Int64?
    let modificationDate: Date?
    // 第八十二版：文件夹的直接子项数，数不到为 nil（行上只显示时间）。
    let childCount: Int?
    var id: String { url.path }
}

struct CZFContainerShareItem: Identifiable {
    let url: URL
    var id: String { url.path }
}

/// 浏览器根：持有安全作用域（外置容器），里面就是第一层目录页。
struct CZFContainerFileBrowserView: View {
    @StateObject private var accessHolder: CZFContainerBrowseAccessHolder
    private let rootURL: URL
    private let title: String

    init(rootURL: URL, needsScope: Bool, title: String) {
        self.rootURL = rootURL
        self.title = title
        _accessHolder = StateObject(wrappedValue: CZFContainerBrowseAccessHolder(rootURL: rootURL, needsScope: needsScope))
    }

    var body: some View {
        CZFContainerDirView(url: rootURL, title: title)
    }
}

/// 单层目录页：文件夹一行点进下一层（同视图递归），文件一行按类
/// 型分流——图片/文本进站内预览页（3.8.756），其余仍点开系统分享。
/// 列表用 SwiftUI List（懒加载行），只读一层目录项的资源值、不
/// 预读任何文件内容；列目录在后台线程做完再回主线程刷。
struct CZFContainerDirView: View {
    let url: URL
    let title: String

    @State private var entries: [CZFContainerFileEntry] = []
    @State private var loading = true
    @State private var errorText: String?
    @State private var shareItem: CZFContainerShareItem?
    @State private var hasLoaded = false
    // 第八十二版：当前层搜索字（只滤本层显示，不动 entries 本身）与
    // 文件夹大小统计的目标行。
    @State private var czfSearchText = ""
    @State private var czfSizeTarget: CZFContainerFileEntry?

    // 搜索只派生显示数组：大小写不敏感、只比名字、只滤当前层；
    // 搜索态下每行的点按行为（进下层/预览/分享）与不搜时逐字一致。
    private var czfTrimmedSearch: String {
        czfSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var czfVisibleEntries: [CZFContainerFileEntry] {
        let query = czfTrimmedSearch
        guard !query.isEmpty else { return entries }
        return entries.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        List {
            if loading {
                HStack {
                    ProgressView()
                    Text("正在读取…")
                        .foregroundStyle(.gray)
                }
            } else if let errorText {
                Text(errorText)
                    .foregroundStyle(.orange)
            } else if entries.isEmpty {
                Text("这个文件夹是空的。")
                    .foregroundStyle(.gray)
            } else {
                // 第八十二版：当前层搜索框（CZFLocalIpaFolderView 本地
                // 搜索同款：放大镜 + 输入框 + 清除钮；不挂 .searchable，
                // 免与外层导航的搜索栏相抢）。
                Section {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        TextField("搜索当前文件夹", text: $czfSearchText)
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                        if !czfSearchText.isEmpty {
                            Button { czfSearchText = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("清除")
                        }
                    }
                }
                if czfVisibleEntries.isEmpty {
                    Text("没有名字带「\(czfTrimmedSearch)」的项目。")
                        .foregroundStyle(.gray)
                } else {
                    ForEach(czfVisibleEntries) { entry in
                        if entry.isDirectory {
                            NavigationLink {
                                CZFContainerDirView(url: entry.url, title: entry.name)
                            } label: {
                                czfRow(for: entry)
                            }
                            // 第八十二版：长按文件夹行看总大小（统计页见
                            // 下方 CZFContainerFolderSizeView，后台算、可取消）。
                            .contextMenu {
                                Button {
                                    czfSizeTarget = entry
                                } label: {
                                    Label("查看文件夹大小", systemImage: "ruler")
                                }
                            }
                        } else if let kind = CZFContainerPreviewKind.previewKind(for: entry.url) {
                            NavigationLink {
                                CZFContainerFilePreviewView(url: entry.url, name: entry.name, kind: kind, fileSize: entry.size)
                            } label: {
                                czfRow(for: entry)
                            }
                        } else {
                            Button {
                                shareItem = CZFContainerShareItem(url: entry.url)
                            } label: {
                                czfRow(for: entry)
                            }
                            .foregroundStyle(.primary)
                        }
                    }
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $shareItem) { item in
            ActivityViewController(activityItems: [item.url])
        }
        // 第八十二版：文件夹大小统计页（sheet 挂在本页，浏览器根的
        // 安全作用域在弹层期间仍由根视图持有，与预览页同口径）。
        .sheet(item: $czfSizeTarget) { entry in
            CZFContainerFolderSizeView(url: entry.url, name: entry.name)
        }
        .onAppear {
            // 只读一次：从子文件夹返回时不重扫，列表不闪、位置不跳。
            guard !hasLoaded else { return }
            hasLoaded = true
            load()
        }
    }

    private func czfRow(for entry: CZFContainerFileEntry) -> some View {
        HStack(spacing: 10) {
            Image(systemName: czfIconName(for: entry))
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(czfSubtitle(for: entry))
                    .font(.caption)
                    .foregroundStyle(.gray)
            }
        }
    }

    // 行图标按类型分：文件夹/图片/文本/其他，认不出的还是通用 doc。
    private func czfIconName(for entry: CZFContainerFileEntry) -> String {
        if entry.isDirectory { return "folder" }
        switch CZFContainerPreviewKind.previewKind(for: entry.url) {
        case .image: return "photo"
        case .text: return "doc.text"
        case nil: return "doc"
        }
    }

    private func czfSubtitle(for entry: CZFContainerFileEntry) -> String {
        let dateText = entry.modificationDate.map { Self.czfDateFormatter.string(from: $0) } ?? "—"
        if entry.isDirectory {
            // 第八十二版：文件夹显示条目数（数不到就只显示时间，与文件
            // 行大小读不到显示“—”同口径，不许崩）。
            if let childCount = entry.childCount {
                return "\(childCount) 项 · \(dateText)"
            }
            return dateText
        }
        let sizeText = entry.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "—"
        return "\(sizeText) · \(dateText)"
    }

    private static let czfDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter
    }()

    private func load() {
        let dirURL = url
        Task.detached(priority: .userInitiated) {
            let result: Result<[CZFContainerFileEntry], NSError>
            do {
                result = .success(try Self.czfListEntries(in: dirURL))
            } catch let error as NSError {
                result = .failure(error)
            }
            await MainActor.run {
                loading = false
                switch result {
                case .success(let list):
                    entries = list
                case .failure(let error):
                    errorText = Self.czfMessage(for: error)
                }
            }
        }
    }

    // 列一层：只要名字/类型/大小/修改时间四样资源值，不读文件内容。
    // 符号链接按文件处理、不跟进（防链接环把浏览带进死循环，
    // CZFLocalIpaFolderView 递归扫描同款口径）。排序：文件夹在前、
    // 同类按名字 localizedStandardCompare（仓内列表排序同款）。
    nonisolated private static func czfListEntries(in dir: URL) throws -> [CZFContainerFileEntry] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        let urls = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: [])
        var result: [CZFContainerFileEntry] = []
        result.reserveCapacity(urls.count)
        for itemURL in urls {
            let values = try? itemURL.resourceValues(forKeys: Set(keys))
            let isSymlink = values?.isSymbolicLink ?? false
            let isDirectory = !isSymlink && (values?.isDirectory ?? false)
            // 第八十二版：文件夹顺带数一层子项数（只取名字计数、不读
            // 内容；数不到留 nil）。符号链接已按文件处理、不进这一步。
            var childCount: Int? = nil
            if isDirectory {
                childCount = try? FileManager.default.contentsOfDirectory(atPath: itemURL.path).count
            }
            result.append(CZFContainerFileEntry(
                url: itemURL,
                name: itemURL.lastPathComponent,
                isDirectory: isDirectory,
                size: values?.fileSize.map { Int64($0) },
                modificationDate: values?.contentModificationDate,
                childCount: childCount
            ))
        }
        return result.sorted {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    // 报错分原因说人话（CZFLocalIpaFolderView 扫文件夹同款判法）：
    // 260 = 文件夹不存在（容器还没启动过、数据夹没建出来最常见）；
    // 257 = 没权限；其余带系统原文。预览页读文件失败共用同一口径，
    // 故不设 private（3.8.756）。
    nonisolated static func czfMessage(for error: NSError) -> String {
        if error.domain == NSCocoaErrorDomain && error.code == 260 {
            return "这个文件夹还不存在（这个 App 可能还没启动过），或已被移动、删除。"
        }
        if error.domain == NSCocoaErrorDomain && error.code == 257 {
            return "没有权限打开这个文件夹。"
        }
        return "读取文件夹失败：\(error.localizedDescription)"
    }
}

// MARK: - 第八十二版：文件夹大小统计（浏览器补强，只读）
//
// 长按文件夹行 →「查看文件夹大小」：后台递归累加该文件夹下所有
// 文件大小，能取消、算完按路径缓存（只存内存、本次会话内有效，
// 不落盘）。遍历纪律与列目录同口径：符号链接按文件计它自身大小、
// 绝不跟进目录（防链接环）；文件夹本身不计大小、只数文件。防卡
// 界面与防跑飞：条目上限 20 万、深度上限 64 层，任一触顶即停并标
// truncated——界面明说「只统计了前面一部分、数字不完整」，不许
// 拿不完整数字装完整。统计全程只读（enumerator + resourceValues），
// 与浏览器零写入红线一致。

/// 统计结果：总字节数 + 文件数 + 是否被上限截断。
struct CZFContainerFolderSizeResult {
    let totalBytes: Int64
    let fileCount: Int
    let truncated: Bool
}

/// 本次会话的统计缓存：同路径再看直接出结果，不重扫。
final class CZFContainerFolderSizeCache {
    static let shared = CZFContainerFolderSizeCache()
    private var storage: [String: CZFContainerFolderSizeResult] = [:]
    private let lock = NSLock()

    func cachedResult(for path: String) -> CZFContainerFolderSizeResult? {
        lock.lock()
        defer { lock.unlock() }
        return storage[path]
    }

    func store(_ result: CZFContainerFolderSizeResult, for path: String) {
        lock.lock()
        storage[path] = result
        lock.unlock()
    }
}

final class CZFContainerFolderSizeModel: ObservableObject {
    @Published var scannedCount = 0
    @Published var result: CZFContainerFolderSizeResult?
    @Published var failed = false
    private var task: Task<Void, Never>?

    func start(url: URL) {
        if let cached = CZFContainerFolderSizeCache.shared.cachedResult(for: url.path) {
            result = cached
            return
        }
        let path = url.path
        task = Task.detached(priority: .utility) { [weak self] in
            let computed = Self.czfComputeSize(of: url) { count in
                Task { @MainActor [weak self] in
                    self?.scannedCount = count
                }
            }
            let wasCancelled = Task.isCancelled
            await MainActor.run { [weak self] in
                guard let self, !wasCancelled else { return }
                if let computed {
                    CZFContainerFolderSizeCache.shared.store(computed, for: path)
                    self.result = computed
                } else {
                    self.failed = true
                }
            }
        }
    }

    func cancel() {
        task?.cancel()
    }

    // 递归累加：取消或根目录读不了（enumerator 建不出来）返回 nil，
    // 由调用方按 Task.isCancelled 区分取消与失败。进度每 500 项报
    // 一次，避免主线程被进度刷新淹没。
    nonisolated private static func czfComputeSize(of root: URL, onProgress: @escaping @Sendable (Int) -> Void) -> CZFContainerFolderSizeResult? {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: []) else {
            return nil
        }
        let maxEntries = 200_000
        let maxDepth = 64
        var total: Int64 = 0
        var fileCount = 0
        var scanned = 0
        var truncated = false
        while let item = enumerator.nextObject() as? URL {
            if Task.isCancelled { return nil }
            if enumerator.level > maxDepth {
                enumerator.skipDescendants()
                truncated = true
                continue
            }
            scanned += 1
            if scanned > maxEntries {
                truncated = true
                break
            }
            let values = try? item.resourceValues(forKeys: Set(keys))
            if values?.isSymbolicLink ?? false {
                // 符号链接按文件对待：计自身大小，绝不跟进它指向的目录。
                enumerator.skipDescendants()
                if let size = values?.fileSize { total += Int64(size) }
                fileCount += 1
            } else if values?.isDirectory ?? false {
                // 文件夹本身不计大小，只往下走。
            } else {
                if let size = values?.fileSize { total += Int64(size) }
                fileCount += 1
            }
            if scanned % 500 == 0 { onProgress(scanned) }
        }
        return CZFContainerFolderSizeResult(totalBytes: total, fileCount: fileCount, truncated: truncated)
    }
}

/// 文件夹大小统计页：计算中显示已扫描项数 + 取消钮；算完显示总
/// 大小与文件数，截断时橙字明说不完整；读不了给人话失败提示。
/// 关页即取消后台任务（onDisappear），不留尾巴。
struct CZFContainerFolderSizeView: View {
    let url: URL
    let name: String
    @StateObject private var model = CZFContainerFolderSizeModel()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            Group {
                if let result = model.result {
                    VStack(spacing: 10) {
                        Text(ByteCountFormatter.string(fromByteCount: result.totalBytes, countStyle: .file))
                            .font(.title2)
                            .bold()
                        Text("共 \(result.fileCount) 个文件")
                            .foregroundStyle(.gray)
                        if result.truncated {
                            Text("这个文件夹太大了，只统计了前面一部分，上面的数字不完整。")
                                .font(.caption)
                                .foregroundStyle(.orange)
                                .multilineTextAlignment(.center)
                        }
                    }
                    .padding()
                } else if model.failed {
                    Text("统计失败：这个文件夹读不了。")
                        .foregroundStyle(.orange)
                        .padding()
                } else {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("正在统计文件夹大小…")
                        Text("已扫描 \(model.scannedCount) 项")
                            .font(.caption)
                            .foregroundStyle(.gray)
                        Button("取消") {
                            model.cancel()
                            dismiss()
                        }
                    }
                    .padding()
                }
            }
            .navigationTitle(name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .onAppear { model.start(url: url) }
        .onDisappear { model.cancel() }
    }
}

// MARK: - 3.8.756（第六十五版）：容器文件站内预览（图片/文本，只读）
//
// v58 登记项收口：图片与文本文件点开先在 App 里看，预览页右上角
// 保留分享按钮（还是原件 URL 走系统 share sheet），其余类型维持
// v58 的点行直接分享。读取纪律与 v58 一致：全程只读、零写 API；
// 预览页 push 在浏览器同一导航栈内，浏览器根视图的 CZFContainer-
// BrowseAccessHolder 在整段浏览（含预览）期间持有安全作用域，退
// 出浏览器才释放，预览页不另起作用域。坏文件/读失败走 czfMessage
// 同口径人话提示，不白屏不闪退。

/// 预览分流：只认扩展名（小写比对）。认不出的返回 nil、走分享。
enum CZFContainerPreviewKind {
    case image
    case text

    static func previewKind(for url: URL) -> CZFContainerPreviewKind? {
        let ext = url.pathExtension.lowercased()
        if imageExtensions.contains(ext) { return .image }
        if textExtensions.contains(ext) { return .text }
        return nil
    }

    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "heic", "heif", "webp", "bmp", "tif", "tiff",
    ]
    private static let textExtensions: Set<String> = [
        "txt", "text", "log", "json", "plist", "xml", "md", "markdown",
        "csv", "tsv", "html", "htm", "css", "js", "ts", "swift",
        "c", "h", "m", "mm", "cpp", "hpp", "py", "rb", "sh", "zsh",
        "yaml", "yml", "toml", "ini", "cfg", "conf", "strings", "entitlements",
    ]
}

/// 预览分发页：按类型转到图片页/文本页，两页各自带分享入口。
struct CZFContainerFilePreviewView: View {
    let url: URL
    let name: String
    let kind: CZFContainerPreviewKind
    let fileSize: Int64?

    var body: some View {
        switch kind {
        case .image:
            CZFContainerImagePreviewView(url: url, name: name, fileSize: fileSize)
        case .text:
            CZFContainerTextPreviewView(url: url, name: name)
        }
    }
}

/// 预览页共用的分享按钮 + share sheet（原件 URL，不拷副本）。
private struct CZFContainerPreviewShareButton: View {
    let url: URL
    @State private var showShare = false

    var body: some View {
        Button {
            showShare = true
        } label: {
            Image(systemName: "square.and.arrow.up")
        }
        .sheet(isPresented: $showShare) {
            ActivityViewController(activityItems: [url])
        }
    }
}

/// 图片预览：黑底全屏看图，双指捏合缩放、放大后可拖动、双击复位。
/// 后台线程读原件解码；已知大小超过上限的直接提示走分享，不整读
/// 进内存硬解（防超大图把宿主顶崩）。
struct CZFContainerImagePreviewView: View {
    let url: URL
    let name: String
    let fileSize: Int64?

    @State private var image: UIImage?
    @State private var loading = true
    @State private var errorText: String?
    @State private var hasLoaded = false
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    // 图片读取上限 64 MB：容器里正常截图/照片远小于此。
    private static let czfMaxImageBytes: Int64 = 64 * 1024 * 1024

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if loading {
                ProgressView()
                    .tint(.white)
            } else if let errorText {
                Text(errorText)
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
                    .padding()
            } else if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(scale)
                    .offset(offset)
                    .gesture(SimultaneousGesture(zoomGesture, panGesture))
                    .onTapGesture(count: 2) { resetZoom() }
            }
        }
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                CZFContainerPreviewShareButton(url: url)
            }
        }
        .onAppear {
            guard !hasLoaded else { return }
            hasLoaded = true
            load()
        }
    }

    private var zoomGesture: some Gesture {
        MagnificationGesture()
            .onChanged { value in
                scale = min(max(lastScale * value, 1), 8)
            }
            .onEnded { _ in
                lastScale = scale
                if scale <= 1 { resetZoom() }
            }
    }

    private var panGesture: some Gesture {
        DragGesture()
            .onChanged { value in
                guard scale > 1 else { return }
                offset = CGSize(width: lastOffset.width + value.translation.width,
                                height: lastOffset.height + value.translation.height)
            }
            .onEnded { _ in
                lastOffset = offset
            }
    }

    private func resetZoom() {
        scale = 1
        lastScale = 1
        offset = .zero
        lastOffset = .zero
    }

    private func load() {
        let fileURL = url
        let knownSize = fileSize
        Task.detached(priority: .userInitiated) {
            let result: Result<UIImage, NSError>
            if let knownSize, knownSize > Self.czfMaxImageBytes {
                result = .failure(NSError(domain: "CZFContainerPreview", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "这张图片太大了，在这里打不开。点右上角分享，可以到别的 App 里看。",
                ]))
            } else {
                do {
                    let data = try Data(contentsOf: fileURL)
                    if let decoded = UIImage(data: data) {
                        result = .success(decoded)
                    } else {
                        result = .failure(NSError(domain: "CZFContainerPreview", code: 2, userInfo: [
                            NSLocalizedDescriptionKey: "这个图片文件读不出来（可能已损坏），点右上角分享可以换个 App 试试。",
                        ]))
                    }
                } catch let error as NSError {
                    result = .failure(error)
                }
            }
            await MainActor.run {
                loading = false
                switch result {
                case .success(let decoded):
                    image = decoded
                case .failure(let error):
                    // 自造的两条提示已是人话、原样显示；系统错误走共用口径。
                    if error.domain == "CZFContainerPreview" {
                        errorText = error.localizedDescription
                    } else {
                        errorText = CZFContainerDirView.czfMessage(for: error)
                    }
                }
            }
        }
    }
}

/// 文本预览：等宽字体、可滚动可选中。读取上限 512 KB——用
/// FileHandle 先探总大小、只读前面一段，超限不整读入内存，顶部
/// 明说只显示前面一部分。二进制 plist 先用 PropertyListSeriali-
/// zation 解析再转成 XML 文本展示（不糊二进制乱码）；解析不了、
/// 也按 UTF-8/UTF-16 解不开的，提示走分享。
struct CZFContainerTextPreviewView: View {
    let url: URL
    let name: String

    @State private var text: String?
    @State private var truncated = false
    @State private var loading = true
    @State private var errorText: String?
    @State private var hasLoaded = false

    // 文本读取上限 512 KB：日志/配置类文件够看头部，整本大文件
    // 请走分享。
    private static let czfMaxTextBytes = 512 * 1024

    var body: some View {
        Group {
            if loading {
                ProgressView()
            } else if let errorText {
                Text(errorText)
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
                    .padding()
            } else if let text {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        if truncated {
                            Text("文件比较大，这里只显示前面一部分。想看全的，点右上角分享到别的 App 打开。")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                        Text(text)
                            .font(.system(.footnote, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding()
                }
            }
        }
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                CZFContainerPreviewShareButton(url: url)
            }
        }
        .onAppear {
            guard !hasLoaded else { return }
            hasLoaded = true
            load()
        }
    }

    private func load() {
        let fileURL = url
        Task.detached(priority: .userInitiated) {
            let result: Result<(String, Bool), NSError>
            do {
                result = .success(try Self.czfReadText(at: fileURL))
            } catch let error as NSError {
                result = .failure(error)
            }
            await MainActor.run {
                loading = false
                switch result {
                case .success(let (content, isTruncated)):
                    text = content
                    truncated = isTruncated
                case .failure(let error):
                    if error.domain == "CZFContainerPreview" {
                        errorText = error.localizedDescription
                    } else {
                        errorText = CZFContainerDirView.czfMessage(for: error)
                    }
                }
            }
        }
    }

    // 只读前面 czfMaxTextBytes 字节；返回（文本, 是否截断）。
    nonisolated private static func czfReadText(at fileURL: URL) throws -> (String, Bool) {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        let totalSize = try handle.seekToEnd()
        try handle.seek(toOffset: 0)
        let readCount = Int(min(totalSize, UInt64(czfMaxTextBytes)))
        let data = try handle.read(upToCount: readCount) ?? Data()
        let isTruncated = totalSize > UInt64(data.count)

        // 二进制 plist：文件头是 bplist，先解析成对象再转 XML 文本。
        if data.prefix(6) == Data("bplist".utf8) {
            if let plistText = czfPlistText(from: data) {
                return (plistText, isTruncated)
            }
            throw NSError(domain: "CZFContainerPreview", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "这个 plist 是二进制格式，这里解析不出来。点右上角分享，可以到别的 App 里看。",
            ])
        }
        if let decoded = czfDecodeText(data) {
            return (decoded, isTruncated)
        }
        throw NSError(domain: "CZFContainerPreview", code: 4, userInfo: [
            NSLocalizedDescriptionKey: "这个文件不是能直接看的文本。点右上角分享，可以到别的 App 里打开。",
        ])
    }

    // 二进制 plist → XML 文本。只在内存里转，不落盘。
    nonisolated private static func czfPlistText(from data: Data) -> String? {
        guard let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let xmlData = try? PropertyListSerialization.data(fromPropertyList: object, format: .xml, options: 0) else {
            return nil
        }
        return String(data: xmlData, encoding: .utf8)
    }

    // UTF-8 优先；截断可能把尾部多字节字符切一半，先整段试、
    // 不行就尾部逐字节回退再试；再不行试 UTF-16（带 BOM 自认）。
    nonisolated private static func czfDecodeText(_ data: Data) -> String? {
        if let decoded = String(data: data, encoding: .utf8) {
            return decoded
        }
        for trim in 1...3 where data.count > trim {
            if let decoded = String(data: data.prefix(data.count - trim), encoding: .utf8) {
                return decoded
            }
        }
        return String(data: data, encoding: .utf16)
    }
}

// MARK: - 3.8.755（功能⑤第二阶段）：虚拟定位地图选点

// 坐标系口径（要紧，先说清）：
// - 下发给客 App 的坐标是 WGS-84——CLLocation 原生就是 WGS-84，
//   第一阶段手填与城市预设存的都是 WGS-84，本版不改这个口径。
// - 苹果地图在中国大陆的地图数据是 GCJ-02（火星坐标）：地图上
//   读到的中心坐标是 GCJ-02，直接存下去会偏出几百米。
// 所以选点页内部双向换算：打开时把已存的 WGS-84 换成 GCJ-02
// 摆地图中心（准星指着的才是 App 将来报的位置）；确认时把地
// 图中心 GCJ-02 换回 WGS-84 再走原保存入口。中国境外 GCJ-02
// 与 WGS-84 相同，换算函数原样返回，不影响海外选点。
enum CZFLocationCoordConvert {
    private static let czfPi = 3.1415926535897932384626
    private static let czfA = 6378245.0                 // 克拉索夫斯基椭球长半轴
    private static let czfEE = 0.00669342162296594323   // 偏心率平方

    // GCJ-02 偏移只发生在中国大陆范围内，境外两系一致。
    static func czfOutOfChina(lat: Double, lon: Double) -> Bool {
        lon < 72.004 || lon > 137.8347 || lat < 0.8293 || lat > 55.8271
    }

    private static func czfTransformLat(x: Double, y: Double) -> Double {
        var ret = -100.0 + 2.0 * x + 3.0 * y + 0.2 * y * y + 0.1 * x * y + 0.2 * sqrt(abs(x))
        ret += (20.0 * sin(6.0 * x * czfPi) + 20.0 * sin(2.0 * x * czfPi)) * 2.0 / 3.0
        ret += (20.0 * sin(y * czfPi) + 40.0 * sin(y / 3.0 * czfPi)) * 2.0 / 3.0
        ret += (160.0 * sin(y / 12.0 * czfPi) + 320.0 * sin(y * czfPi / 30.0)) * 2.0 / 3.0
        return ret
    }

    private static func czfTransformLon(x: Double, y: Double) -> Double {
        var ret = 300.0 + x + 2.0 * y + 0.1 * x * x + 0.1 * x * y + 0.1 * sqrt(abs(x))
        ret += (20.0 * sin(6.0 * x * czfPi) + 20.0 * sin(2.0 * x * czfPi)) * 2.0 / 3.0
        ret += (20.0 * sin(x * czfPi) + 40.0 * sin(x / 3.0 * czfPi)) * 2.0 / 3.0
        ret += (150.0 * sin(x / 12.0 * czfPi) + 300.0 * sin(x / 30.0 * czfPi)) * 2.0 / 3.0
        return ret
    }

    // WGS-84 → GCJ-02（地图显示用）。
    static func wgsToGcj(lat: Double, lon: Double) -> (lat: Double, lon: Double) {
        if czfOutOfChina(lat: lat, lon: lon) { return (lat, lon) }
        var dLat = czfTransformLat(x: lon - 105.0, y: lat - 35.0)
        var dLon = czfTransformLon(x: lon - 105.0, y: lat - 35.0)
        let radLat = lat / 180.0 * czfPi
        var magic = sin(radLat)
        magic = 1 - czfEE * magic * magic
        let sqrtMagic = sqrt(magic)
        dLat = (dLat * 180.0) / ((czfA * (1 - czfEE)) / (magic * sqrtMagic) * czfPi)
        dLon = (dLon * 180.0) / (czfA / sqrtMagic * cos(radLat) * czfPi)
        return (lat + dLat, lon + dLon)
    }

    // GCJ-02 → WGS-84（选点保存用）：迭代反解，三轮后误差
    // 在 1e-7 度量级（厘米级），足够定位用途。
    static func gcjToWgs(lat: Double, lon: Double) -> (lat: Double, lon: Double) {
        if czfOutOfChina(lat: lat, lon: lon) { return (lat, lon) }
        var wLat = lat
        var wLon = lon
        for _ in 0..<3 {
            let g = wgsToGcj(lat: wLat, lon: wLon)
            wLat -= (g.lat - lat)
            wLon -= (g.lon - lon)
        }
        return (wLat, wLon)
    }
}

// 选点页地名搜索：MKLocalSearchCompleter 出候选，点中一条
// 再用 MKLocalSearch 取坐标。坐标口径：苹果地图在中国的底图
// 与地名数据同出一个服务（中国大陆数据按 GCJ-02 发布），搜
// 索结果坐标与地图显示同系——苹果自家地图搜完直接把结果扎
// 在图上不换算就是证据；境外两边同为 WGS-84。所以搜到的坐
// 标直接设为地图中心即可，仍按 GCJ-02 对待，确认时既有的
// GCJ→WGS 换算照常兜底，不需要为搜索另加换算。
final class CZFLocationSearchHelper: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
    @Published var completions: [MKLocalSearchCompletion] = []
    @Published var failureMessage: String?
    let completer = MKLocalSearchCompleter()

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest, .query]
    }

    func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        completions = completer.results
        failureMessage = nil
    }

    func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        completions = []
        failureMessage = "搜索失败了，检查一下网络再试试。"
    }
}

// 选点页：拖动地图，屏幕中心十字准星指着的就是要选的点
// （iOS 15 的 Map 只有 region 绑定，准星方案读 region.center
// 即可，无手势坐标换算，最稳）。底部实时显示换算后将要保存
// 的 WGS-84 经纬度，点「用这个位置」回填容器页并走原保存
// 入口；直接返回则什么都不改。顶部可搜地名，点中候选地图
// 直接跳过去，其余流程与拖图选点完全一致。
struct CZFLocationMapPickerView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var region: MKCoordinateRegion
    @StateObject private var searchHelper = CZFLocationSearchHelper()
    @State private var searchText = ""
    @State private var searchMessage: String?
    @FocusState private var searchFocused: Bool
    private let onPick: (Double, Double) -> Void

    init(initialLat: Double?, initialLon: Double?, onPick: @escaping (Double, Double) -> Void) {
        self.onPick = onPick
        // 已存坐标（WGS-84）换成地图坐标系摆中心；没存过默认
        // 北京（与第一阶段预设同点，WGS-84 39.9042/116.4074）。
        let savedLat = initialLat ?? 39.9042
        let savedLon = initialLon ?? 116.4074
        let center = CZFLocationCoordConvert.wgsToGcj(lat: savedLat, lon: savedLon)
        _region = State(initialValue: MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: center.lat, longitude: center.lon),
            span: MKCoordinateSpan(latitudeDelta: 0.03, longitudeDelta: 0.03)
        ))
    }

    // 地图中心（GCJ-02）换回将要保存的 WGS-84，底部展示与
    // 实际落盘一致，不让用户看着地图坐标存下去。
    private var pickedWgs: (lat: Double, lon: Double) {
        CZFLocationCoordConvert.gcjToWgs(lat: region.center.latitude, lon: region.center.longitude)
    }

    // 点中一条候选：取它的坐标当新地图中心（口径见上方
    // CZFLocationSearchHelper 注释），然后清空搜索回地图态。
    private func pickCompletion(_ completion: MKLocalSearchCompletion) {
        let request = MKLocalSearch.Request(completion: completion)
        MKLocalSearch(request: request).start { response, _ in
            if let coord = response?.mapItems.first?.placemark.coordinate {
                region = MKCoordinateRegion(
                    center: coord,
                    span: MKCoordinateSpan(latitudeDelta: 0.03, longitudeDelta: 0.03)
                )
                searchText = ""
                searchMessage = nil
                searchFocused = false
            } else {
                searchMessage = "没找到这个地方，换个名字再试试。"
            }
        }
    }

    private var showingSearchResults: Bool {
        !searchText.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private var searchStatusText: String? {
        if let message = searchMessage { return message }
        if let failure = searchHelper.failureMessage { return failure }
        if showingSearchResults && searchHelper.completions.isEmpty {
            return "没找到这个地方，换个名字再试试。"
        }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.gray)
                TextField("搜地名，比如：天安门", text: $searchText)
                    .focused($searchFocused)
                    .autocorrectionDisabled(true)
                    .submitLabel(.search)
                if showingSearchResults {
                    Button {
                        searchText = ""
                        searchMessage = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.gray)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color(.secondarySystemBackground))
            .cornerRadius(10)
            .padding(.horizontal)
            .padding(.vertical, 8)
            .onChange(of: searchText) { newValue in
                searchMessage = nil
                searchHelper.completer.region = region
                searchHelper.completer.queryFragment = newValue
            }
            if showingSearchResults {
                if searchHelper.completions.isEmpty {
                    if let status = searchStatusText {
                        Text(status)
                            .font(.footnote)
                            .foregroundStyle(.gray)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal)
                            .padding(.bottom, 8)
                    }
                } else {
                    List(searchHelper.completions, id: \.self) { completion in
                        Button {
                            pickCompletion(completion)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(completion.title)
                                    .foregroundStyle(.primary)
                                if !completion.subtitle.isEmpty {
                                    Text(completion.subtitle)
                                        .font(.footnote)
                                        .foregroundStyle(.gray)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    .listStyle(.plain)
                    .frame(maxHeight: 260)
                }
            }
            ZStack {
                Map(coordinateRegion: $region, interactionModes: .all)
                // 中心十字准星：不挡手势，地图拖到哪它指到哪。
                Image(systemName: "plus")
                    .font(.system(size: 36, weight: .light))
                    .foregroundStyle(.red)
                    .shadow(color: .white, radius: 2)
                    .allowsHitTesting(false)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("纬度 \(String(format: "%.6f", pickedWgs.lat))　经度 \(String(format: "%.6f", pickedWgs.lon))")
                    .font(.callout)
                    .monospacedDigit()
                Text("拖动地图，让中间的红十字对准想定位的地方，也可以在上方搜地名，点一下就跳过去。地图在中国有几百米偏移，这个页面已经自动换算过，App 读到的就是你指的位置。选好后下次打开那个 App 生效。")
                    .font(.footnote)
                    .foregroundStyle(.gray)
                Button {
                    onPick(pickedWgs.lat, pickedWgs.lon)
                    dismiss()
                } label: {
                    Text("用这个位置")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
            .padding()
        }
        .navigationTitle("在地图上选点")
        .navigationBarTitleDisplayMode(.inline)
    }
}
