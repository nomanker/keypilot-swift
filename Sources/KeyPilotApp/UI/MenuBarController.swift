import AppKit
import Combine
import Foundation
import KeyPilotCore

/// Native macOS status bar menu controller (modeled cleanly like Tether's menu bar UX).
@MainActor
final class MenuBarController: NSObject {
    private let statusItem: NSStatusItem
    private let controller: KeyPilotController
    private let settingsWindow: SettingsWindowController
    private var cancellables = Set<AnyCancellable>()

    private let statusLineItem = NSMenuItem(title: "状态：待机", action: nil, keyEquivalent: "")
    private let memoryCountItem = NSMenuItem(title: "已记住肌肉记忆：0 条", action: #selector(openMuscleMemory), keyEquivalent: "")
    private let hudToggleItem = NSMenuItem(title: "提示框：极简避让模式（点击切换隐藏）", action: #selector(toggleHUDVisibility), keyEquivalent: "")
    private let freezeItem = NSMenuItem(title: "📌 冻结画面供截图调试 (激活后按 `)", action: #selector(toggleFreeze), keyEquivalent: "")
    private let recordMacroItem = NSMenuItem(title: "● 开始录制多步宏", action: #selector(toggleMacroRecording), keyEquivalent: "")

    init(controller: KeyPilotController, settingsWindow: SettingsWindowController) {
        self.controller = controller
        self.settingsWindow = settingsWindow
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        configureButton()
        buildMenu()
        observeState()
    }

    private func configureButton() {
        guard let button = statusItem.button else { return }
        if let img = NSImage(systemSymbolName: "keyboard.badge.eye", accessibilityDescription: "KeyPilot")
            ?? NSImage(systemSymbolName: "keyboard", accessibilityDescription: "KeyPilot") {
            img.isTemplate = true
            button.image = img
        } else {
            button.title = "KP"
        }
        button.toolTip = "KeyPilot · 全键盘无鼠操控"
    }

    private func buildMenu() {
        let menu = NSMenu()
        statusLineItem.isEnabled = false
        menu.addItem(statusLineItem)

        menu.addItem(NSMenuItem.separator())

        let toggleItem = NSMenuItem(title: "立即呼出 / 退出操控层 (单按右⌘ / ⌥Space)", action: #selector(toggleActivation), keyEquivalent: "")
        toggleItem.target = self
        menu.addItem(toggleItem)

        memoryCountItem.target = self
        menu.addItem(memoryCountItem)

        hudToggleItem.target = self
        menu.addItem(hudToggleItem)

        freezeItem.target = self
        menu.addItem(freezeItem)

        recordMacroItem.target = self
        menu.addItem(recordMacroItem)

        menu.addItem(NSMenuItem.separator())

        let settingsItem = NSMenuItem(title: "偏好设置与权限引导…", action: #selector(openGeneralSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let cheatItem = NSMenuItem(title: "快捷键速查手册", action: #selector(openCheatSheet), keyEquivalent: "")
        cheatItem.target = self
        menu.addItem(cheatItem)

        let retryItem = NSMenuItem(title: "重新挂载全局快捷键监听", action: #selector(retryTap), keyEquivalent: "")
        retryItem.target = self
        menu.addItem(retryItem)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(title: "退出 KeyPilot", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    private func observeState() {
        controller.$currentMode
            .combineLatest(controller.$lastLatencyMs, controller.$tapInstalled)
            .receive(on: RunLoop.main)
            .sink { [weak self] mode, latency, tapOK in
                guard let self else { return }
                if !tapOK {
                    self.statusLineItem.title = "⚠️ 等待辅助功能权限（请打开设置授权）"
                } else {
                    self.statusLineItem.title = "状态：\(mode.displayName) · 延迟 \(String(format: "%.0fms", latency))"
                }
            }
            .store(in: &cancellables)

        controller.$memoryBindingCount
            .receive(on: RunLoop.main)
            .sink { [weak self] count in
                self?.memoryCountItem.title = "★ 肌肉记忆管理（已记住 \(count) 个快捷键）"
            }
            .store(in: &cancellables)

        controller.$isRecordingMacro
            .receive(on: RunLoop.main)
            .sink { [weak self] recording in
                self?.recordMacroItem.title = recording ? "■ 停止并保存宏录制…" : "● 开始录制多步宏"
            }
            .store(in: &cancellables)

        controller.settingsStore.$settings
            .receive(on: RunLoop.main)
            .sink { [weak self] settings in
                guard let self else { return }
                self.hudToggleItem.title = settings.hudStyle == .hidden
                    ? "提示框：已隐藏（点击恢复极简胶囊）"
                    : "提示框：极简避让（点击彻底隐藏）"
            }
            .store(in: &cancellables)

        controller.$isFrozenForDebug
            .receive(on: RunLoop.main)
            .sink { [weak self] frozen in
                self?.freezeItem.title = frozen ? "📌 取消画面冻结" : "📌 冻结画面供截图调试 (激活后按 `)"
            }
            .store(in: &cancellables)
    }

    @objc private func toggleHUDVisibility() {
        if controller.settingsStore.settings.hudStyle == .hidden {
            controller.settingsStore.settings.hudStyle = .compactAutoAvoid
        } else {
            controller.settingsStore.settings.hudStyle = .hidden
        }
    }

    @objc private func toggleFreeze() {
        controller.toggleFreezeForScreenshot()
    }

    @objc private func toggleActivation() {
        controller.toggleManualActivation()
    }

    @objc private func openMuscleMemory() {
        settingsWindow.show(tab: .muscleMemory)
    }

    @objc private func openGeneralSettings() {
        settingsWindow.show(tab: .general)
    }

    @objc private func openCheatSheet() {
        settingsWindow.show(tab: .cheatSheet)
    }

    @objc private func toggleMacroRecording() {
        if controller.isRecordingMacro {
            settingsWindow.show(tab: .macros)
        } else {
            controller.startMacroRecording()
        }
    }

    @objc private func retryTap() {
        controller.retryInstallEventTap()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
