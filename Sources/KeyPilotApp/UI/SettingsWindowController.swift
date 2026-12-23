import AppKit
import KeyPilotCore
import SwiftUI

/// Hosts the native SwiftUI Settings & Muscle-Memory Inspector window.
@MainActor
final class SettingsWindowController {
    private var window: NSWindow?
    private let controller: KeyPilotController

    init(controller: KeyPilotController) {
        self.controller = controller
    }

    func show(tab: SettingsTab = .general) {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let rootView = SettingsRootView(controller: controller, initialTab: tab)
        let hosting = NSHostingController(rootView: rootView)
        let win = NSWindow(contentViewController: hosting)
        win.title = "KeyPilot · 全键盘无鼠操控与肌肉记忆"
        win.setContentSize(NSSize(width: 760, height: 540))
        win.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        win.center()
        win.isReleasedWhenClosed = false
        self.window = win

        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

enum SettingsTab: Hashable {
    case general
    case muscleMemory
    case macros
    case cheatSheet
}

struct SettingsRootView: View {
    @ObservedObject var controller: KeyPilotController
    @ObservedObject var settingsStore: SettingsStore
    @ObservedObject var permissions: PermissionManager
    @State private var selectedTab: SettingsTab

    init(controller: KeyPilotController, initialTab: SettingsTab = .general) {
        self.controller = controller
        self.settingsStore = controller.settingsStore
        self.permissions = controller.permissionManager
        _selectedTab = State(initialValue: initialTab)
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            GeneralSettingsTab(controller: controller, settingsStore: settingsStore, permissions: permissions)
                .tabItem { Label("通用与权限", systemImage: "slider.horizontal.3") }
                .tag(SettingsTab.general)

            MuscleMemoryInspectorTab(controller: controller)
                .tabItem { Label("肌肉记忆 (\(controller.memoryBindingCount))", systemImage: "star.circle.fill") }
                .tag(SettingsTab.muscleMemory)

            MacrosAndAITab(controller: controller, settingsStore: settingsStore)
                .tabItem { Label("宏与本地 AI", systemImage: "bolt.horizontal.circle") }
                .tag(SettingsTab.macros)

            CheatSheetTab()
                .tabItem { Label("快捷键速查", systemImage: "keyboard") }
                .tag(SettingsTab.cheatSheet)
        }
        .padding(16)
        .frame(minWidth: 720, minHeight: 500)
    }
}

// MARK: - Tab 1: General & Permissions

private struct GeneralSettingsTab: View {
    @ObservedObject var controller: KeyPilotController
    @ObservedObject var settingsStore: SettingsStore
    @ObservedObject var permissions: PermissionManager

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                GroupBox("系统权限与监听状态") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Image(systemName: permissions.accessibilityGranted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundColor(permissions.accessibilityGranted ? .green : .orange)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("辅助功能（必需）").font(.headline)
                                Text("用于全局快捷键拦截、读取原生控件、发送点击/拖拽/滚动与调整窗口")
                                    .font(.caption).foregroundColor(.secondary)
                            }
                            Spacer()
                            if !permissions.accessibilityGranted {
                                Button("授权") { permissions.promptAccessibility() }
                                Button("打开设置") { permissions.openAccessibilitySettings() }
                            } else {
                                Text("已授权").foregroundColor(.green).font(.caption.bold())
                            }
                        }

                        Divider()

                        HStack {
                            Image(systemName: permissions.screenRecordingGranted ? "checkmark.circle.fill" : "sparkles")
                                .foregroundColor(permissions.screenRecordingGranted ? .green : .blue)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("屏幕录制（全应用混合视觉兼容推荐）").font(.headline)
                                Text("100% 本地端侧 Apple Vision OCR 与图标检测，不联网不落盘，兼容游戏/微信/远程桌面/Canvas")
                                    .font(.caption).foregroundColor(.secondary)
                            }
                            Spacer()
                            if !permissions.screenRecordingGranted {
                                Button("授权") { permissions.promptScreenRecording() }
                                Button("打开设置") { permissions.openScreenRecordingSettings() }
                            } else {
                                Text("已授权").foregroundColor(.green).font(.caption.bold())
                            }
                        }

                        Divider()

                        HStack {
                            Image(systemName: controller.tapInstalled ? "antenna.radiowaves.left.and.right" : "xmark.octagon.fill")
                                .foregroundColor(controller.tapInstalled ? .green : .red)
                            Text(controller.tapInstalled ? "全局按键事件钩子运行中" : "事件钩子未就绪（授权辅助功能后点击重试）")
                                .font(.subheadline)
                            Spacer()
                            Button("重试挂载") { controller.retryInstallEventTap() }
                            Button("测试呼出") { controller.toggleManualActivation() }
                        }
                    }
                    .padding(8)
                }

                GroupBox("激活方式与提示框外观（免按住 · 防遮挡）") {
                    VStack(alignment: .leading, spacing: 12) {
                        Picker("触发模式", selection: $settingsStore.settings.triggerMode) {
                            ForEach(TriggerMode.allCases, id: \.self) { mode in
                                Text(mode.displayTitle).tag(mode)
                            }
                        }
                        .pickerStyle(.radioGroup)

                        if settingsStore.settings.triggerMode.isTapMode {
                            Text("单按一下右 ⌘/⌥ 即可松手，双手自由输入标号或搜屏；点完自动退出，再单按一次或按 Esc 取消。组合键（如右 ⌘+C）原样透传。")
                                .font(.caption).foregroundColor(.secondary)
                        } else if settingsStore.settings.triggerMode.isHoldMode {
                            HStack {
                                Text("长按激活延迟：\(settingsStore.settings.holdActivationDelayMs) ms")
                                Slider(
                                    value: Binding(
                                        get: { Double(settingsStore.settings.holdActivationDelayMs) },
                                        set: { settingsStore.settings.holdActivationDelayMs = Int($0) }
                                    ),
                                    in: 60...280,
                                    step: 5
                                )
                            }
                        }

                        Divider()

                        Picker("悬浮提示框", selection: $settingsStore.settings.hudStyle) {
                            ForEach(HUDStyle.allCases, id: \.self) { style in
                                Text(style.displayTitle).tag(style)
                            }
                        }
                        .pickerStyle(.radioGroup)
                        Text("极简小胶囊会自动避开按钮与底部输入框；随时按 ? 可呼出/关闭完整模式帮助卡。")
                            .font(.caption).foregroundColor(.secondary)
                    }
                    .padding(8)
                }

                GroupBox("三通道感知、单键升级与空间热区自学习") {
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle("启用混合视觉兼容（暗色曝光增强 OCR + 端侧图标检测）", isOn: $settingsStore.settings.enableHybridVision)
                        Toggle("启用后台脏区域预热（16 窗口 LRU 内存直出 <5ms 秒出）", isOn: $settingsStore.settings.enableBackgroundPrewarm)
                        Toggle("自动激活 Electron / Chromium 应用的无障碍树", isOn: $settingsStore.settings.autoEnableElectronAccessibility)
                        Toggle("金色高亮已记住的肌肉记忆快捷键（★ 徽标）", isOn: $settingsStore.settings.highlightMuscleMemoryBadges)
                        Toggle("双键记忆自动升级为单个顺手按键（如 NG→F；原本是单键则保持不变）", isOn: $settingsStore.settings.promoteMuscleMemoryToSingleKey)
                        Toggle("; 网格点击自动记住为空间热区（含 12×12 图像校验；Shift+Space 临时点不记）", isOn: $settingsStore.settings.autoLearnGridHotspots)
                        Toggle("后台静默学习鼠标高频点击盲区（同一图标位置点满 2 次自动收编为单键）", isOn: $settingsStore.settings.autoLearnRepeatedMouseClicks)
                        Toggle("文字搜屏点击后自动记住永久快捷键并提示", isOn: $settingsStore.settings.teachShortcutsFromSearch)

                        HStack {
                            Text("平滑滚动速度倍率：\(String(format: "%.1fx", settingsStore.settings.scrollSpeed))")
                            Slider(value: $settingsStore.settings.scrollSpeed, in: 0.4...2.5, step: 0.1)
                        }
                    }
                    .padding(8)
                }
            }
            .padding(4)
        }
    }
}

// MARK: - Tab 2: Muscle Memory Inspector ★

private struct MuscleMemoryInspectorTab: View {
    @ObservedObject var controller: KeyPilotController
    @State private var bindings: [MuscleMemoryBinding] = []
    @State private var filterText: String = ""
    @State private var editingBindingId: String?
    @State private var editingCode: String = ""
    @State private var editingLabel: String = ""

    private var filteredBindings: [MuscleMemoryBinding] {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return bindings }
        return bindings.filter {
            $0.appName.lowercased().contains(q)
                || $0.displayLabel.lowercased().contains(q)
                || $0.code.lowercased().contains(q)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("肌肉记忆与空间热区库").font(.title3.bold())
                    Text("双键触发自动升级为单键（原本是单键则保持不变）；网格或高频鼠标点出的热区带 12×12 图像校验，切换页面不会乱弹。可点铅笔随时改名、改键或删除。")
                        .font(.caption).foregroundColor(.secondary)
                }
                Spacer()
                Button("刷新") { reload() }
                Button("清空全部", role: .destructive) {
                    controller.memoryStore.clearAll()
                    reload()
                }
            }

            TextField("按应用名、按钮/热区名称或快捷键筛选…", text: $filterText)
                .textFieldStyle(.roundedBorder)

            if filteredBindings.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "star.slash").font(.largeTitle).foregroundColor(.secondary)
                    Text("暂无已学习的肌肉记忆记录")
                        .font(.headline).foregroundColor(.secondary)
                    Text("单按右 ⌘ 触发任意按钮、用 ; 网格点盲区，或鼠标连续点同一图标 2 次后都会自动收录于此。")
                        .font(.caption).foregroundColor(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                List {
                    ForEach(filteredBindings) { binding in
                        HStack(spacing: 12) {
                            if editingBindingId == binding.id {
                                TextField("键位", text: $editingCode)
                                    .frame(width: 48)
                                    .textFieldStyle(.roundedBorder)
                                TextField("名称", text: $editingLabel)
                                    .frame(minWidth: 120)
                                    .textFieldStyle(.roundedBorder)
                                Button("保存") {
                                    _ = controller.memoryStore.updateBindingCode(id: binding.id, newCode: editingCode, pin: true)
                                    _ = controller.memoryStore.updateBindingLabel(id: binding.id, newLabel: editingLabel)
                                    editingBindingId = nil
                                    reload()
                                }
                                .buttonStyle(.borderedProminent)
                                Button("取消") { editingBindingId = nil }
                            } else {
                                Text(binding.isPinned ? "★\(binding.code)" : binding.code)
                                    .font(.system(.body, design: .monospaced).bold())
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.orange.opacity(0.22))
                                    .foregroundColor(.orange)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                    .frame(minWidth: 46)
                                    .onTapGesture {
                                        editingBindingId = binding.id
                                        editingCode = binding.code
                                        editingLabel = binding.displayLabel
                                    }

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(binding.displayLabel).font(.body.weight(.medium))
                                        if binding.isSpatialHotspot {
                                            Text(binding.visualPatch != nil ? "空间热区·图像校验" : "空间热区")
                                                .font(.caption2.bold())
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(Color.blue.opacity(0.18))
                                                .foregroundColor(.blue)
                                                .clipShape(Capsule())
                                        }
                                    }
                                    Text("\(binding.appName) · \(binding.fingerprint.role.rawValue) · 命中 \(binding.hitCount) 次")
                                        .font(.caption).foregroundColor(.secondary)
                                }
                            }

                            Spacer()

                            Button {
                                editingBindingId = binding.id
                                editingCode = binding.code
                                editingLabel = binding.displayLabel
                            } label: {
                                Image(systemName: "pencil")
                            }
                            .help("自定义名称与快捷键并固定")

                            Button {
                                controller.memoryStore.togglePin(id: binding.id)
                                reload()
                            } label: {
                                Image(systemName: binding.isPinned ? "pin.fill" : "pin")
                                    .foregroundColor(binding.isPinned ? .orange : .secondary)
                            }
                            .help(binding.isPinned ? "取消固定" : "高优先级固定")

                            Button(role: .destructive) {
                                controller.memoryStore.removeBinding(id: binding.id)
                                reload()
                            } label: {
                                Image(systemName: "trash")
                            }
                            .help("删除该条记忆")
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .onAppear { reload() }
    }

    private func reload() {
        bindings = controller.memoryStore.allBindings()
        controller.refreshMemoryCount()
    }
}

// MARK: - Tab 3: Macros & Local AI Router

private struct MacrosAndAITab: View {
    @ObservedObject var controller: KeyPilotController
    @ObservedObject var settingsStore: SettingsStore
    @State private var macros: [MacroWorkflow] = []
    @State private var macroName: String = ""
    @State private var macroPhrase: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            GroupBox("多步工作流宏录制（跨步直达）") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        if controller.isRecordingMacro {
                            TextField("宏名称（如：导出 PDF）", text: $macroName)
                            TextField("触发词（如：pdf）", text: $macroPhrase)
                            Button("保存录制 (\(controller.recordedStepCount) 步)") {
                                _ = controller.stopMacroRecording(name: macroName, triggerPhrase: macroPhrase)
                                macroName = ""
                                macroPhrase = ""
                                reload()
                            }
                            .buttonStyle(.borderedProminent)
                            Button("取消") { controller.cancelMacroRecording() }
                        } else {
                            Button("● 开始录制新宏") {
                                controller.startMacroRecording()
                            }
                            .buttonStyle(.borderedProminent)
                            Text("录制期间使用 KeyPilot 执行点击、菜单或窗口分屏，结束后可一键按 \\ 搜索触发。")
                                .font(.caption).foregroundColor(.secondary)
                        }
                    }

                    if !macros.isEmpty {
                        List {
                            ForEach(macros) { wf in
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(wf.name).font(.headline)
                                        Text("触发词: \(wf.triggerPhrase.isEmpty ? "无" : wf.triggerPhrase) · \(wf.steps.count) 步 · 已执行 \(wf.useCount) 次")
                                            .font(.caption).foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    Button("运行") { controller.executeMacro(wf) }
                                    Button(role: .destructive) {
                                        controller.macroEngine.removeWorkflow(id: wf.id)
                                        reload()
                                    } label: {
                                        Image(systemName: "trash")
                                    }
                                }
                            }
                        }
                        .frame(height: 150)
                    }
                }
                .padding(6)
            }

            GroupBox("可选：本地端侧模型路由（Ollama / OpenAI 兼容接口）") {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("启用本地自然语言意图路由（搜屏无直接匹配时按 Enter 触发）", isOn: $settingsStore.settings.enableLocalLLMRouter)
                    TextField("接口地址", text: $settingsStore.settings.localLLMEndpoint)
                        .textFieldStyle(.roundedBorder)
                    TextField("本地模型名称", text: $settingsStore.settings.localLLMModel)
                        .textFieldStyle(.roundedBorder)
                    Text("仅与本机地址通信，绝不向云端上传屏幕内容。支持在 ~/.config/keypilot/models/ui-detector.mlpackage 放入自定义 CoreML UI 检测模型。")
                        .font(.caption).foregroundColor(.secondary)
                }
                .padding(6)
            }

            Spacer()
        }
        .onAppear { reload() }
    }

    private func reload() {
        macros = controller.macroEngine.allWorkflows()
    }
}

// MARK: - Tab 4: Cheat Sheet

private struct CheatSheetTab: View {
    private let rows: [(String, String, String)] = [
        ("单按右 ⌘（松手即可）", "呼出 / 退出操控层", "无需一直按住！点完目标自动退出；右 ⌘+C 等组合键原样透传"),
        ("⌥ + Space", "备用切换快捷键", "同样可随时呼出/关闭，按 Esc 退出"),
        ("直接敲字母标号", "点击元素并记住", "金色标号 = 肌肉记忆；Shift=右键，⌥=双击，⌃=仅悬停"),
        ("继续输入文字 或 /", "全屏文字搜屏", "支持中文与拼音首字母（如 fs→发送），搜中后自动记住永久快捷键"),
        ("?", "开关快捷键帮助卡", "极简模式下不遮挡界面，忘记按键时按 ? 随时查看"),
        (";", "3×3 像素网格", "QWE/ASD/ZXC 递归缩放，HJKL 微调，F 全屏，Space 点击（100% 应用兼容）"),
        (",", "两步抓放拖拽", "先敲起点标号，再敲终点标号，平滑模拟鼠标拖拽"),
        (".", "OCR 选字复制", "敲标号复制整段；Shift+标号 选起点，再敲终点复制区间"),
        ("] 或 ↑/↓", "平滑惯性滚动", "J/K/H/L 平滑滚动，D/U 翻页，Tab 切换页面内的多个滚动容器"),
        ("[", "窗口平铺与多屏", "H/L/K/J 半屏，M 铺满，C 居中，1/2/3 三分屏，D/A 跨显示器，Tab 切窗"),
        ("=", "滑块与进度条", "H/L ±5%，Shift±1%，0-9 直接跳 0%~90%，Tab 切滑块"),
        ("\\", "菜单栏与宏面板", "直接搜索并执行任意四级深层菜单项（AXPress）或已录制宏")
    ]

    var body: some View {
        List {
            ForEach(rows, id: \.0) { key, title, desc in
                HStack(alignment: .top, spacing: 14) {
                    Text(key)
                        .font(.system(.callout, design: .monospaced).bold())
                        .frame(width: 155, alignment: .leading)
                        .foregroundColor(.accentColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.headline)
                        Text(desc).font(.caption).foregroundColor(.secondary)
                    }
                }
                .padding(.vertical, 3)
            }
        }
    }
}
