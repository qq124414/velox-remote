import AppKit
import SwiftUI

@MainActor
final class VeloxAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        VeloxEngineController.shared.refreshDiagnostics()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !VeloxEngineController.shared.isHostRunning
    }

    func applicationWillTerminate(_ notification: Notification) {
        VeloxEngineController.shared.shutdown()
    }
}

@main
struct VeloxRemoteApp: App {
    @NSApplicationDelegateAdaptor(VeloxAppDelegate.self) private var appDelegate
    @ViewState private var controller = VeloxEngineController.shared
    @Environment(\.openWindow) private var openWindow

    private var s: VeloxStrings { controller.strings }

    var body: some Scene {
        WindowGroup("Velox Remote", id: "main") {
            MainShellView(controller: controller)
                .frame(minWidth: 900, minHeight: 620)
                .onAppear {
                    controller.bootstrapIfNeeded()
                }
        }
        .defaultSize(width: 1080, height: 720)
        .commands {
            CommandMenu("Velox") {
                Button(s.copyDeviceIdAction) {
                    controller.copyLocalDeviceId()
                }
                .keyboardShortcut("i", modifiers: [.command, .shift])

                Button(s.refreshPasscode) {
                    controller.refreshVerifyPin()
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])

                Divider()

                Button(controller.isHostRunning ? s.stopHostMenu : s.startHostMenu) {
                    controller.toggleHost()
                }

                Button(s.localPreview) {
                    controller.startLoopback(preset: .uhd4k120)
                }

                if controller.isStreamingPresented {
                    Divider()

                    Button(s.hudSyncClipboard) {
                        controller.syncLocalClipboardToRemote()
                    }

                    Button(s.hudScreenshot) {
                        controller.captureStreamScreenshot()
                    }

                    Button(controller.isRecordingStream ? s.hudRecordStop : s.hudRecordStart) {
                        controller.toggleStreamRecording()
                    }

                    Button(s.hudRefreshFrame) {
                        controller.requestKeyframe()
                    }

                    Button(s.hudDisconnect) {
                        controller.disconnect()
                    }
                    .keyboardShortcut("d", modifiers: [.command, .shift])
                }
            }
        }

        WindowGroup("Velox Display", id: "secondary-stream", for: UInt32.self) { $monitorIdx in
            SecondaryStreamWindowView(
                controller: controller,
                initialMonitorIndex: monitorIdx ?? 1
            )
            .frame(minWidth: 720, minHeight: 450)
            .preferredColorScheme(controller.themeMode.preferredColorScheme)
        }
        .defaultSize(width: 1024, height: 640)

        MenuBarExtra {
            menuBarContent
        } label: {
            Image(
                nsImage: VeloxMenuBarIconFactory.makeTemplateImage(
                    isActive: controller.isHostRunning || controller.isStreamingPresented
                )
            )
            .help(controller.isHostRunning ? s.hostReady : s.hostPaused)
        }
        .menuBarExtraStyle(.menu)
    }

    @ViewBuilder
    private var menuBarContent: some View {
        let groupedId = VeloxFormatting.groupedDeviceID(controller.localDeviceId)
        let groupedPin = VeloxFormatting.groupedPin(controller.localVerifyPin, masked: !controller.isPinRevealed)

        Text(controller.isHostRunning ? s.hostReady : s.hostPaused)
            .font(.headline)

        Divider()

        let sep = s.pick("：", ": ")

        Button("\(s.thisDeviceCode)\(sep)\(groupedId)") {
            controller.copyLocalDeviceId()
        }

        Button("\(s.verifyPasscode)\(sep)\(groupedPin)") {
            controller.copyLocalPin()
        }

        Button(s.refreshPasscode) {
            controller.refreshVerifyPin()
        }

        Divider()

        Button(controller.isHostRunning ? s.stopHostMenu : s.startHostMenu) {
            controller.toggleHost()
        }

        Button(s.openMainWindow) {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }

        Button(s.localPreview) {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
            controller.startLoopback(preset: .uhd4k120)
        }

        if controller.isStreamingPresented {
            Divider()
            Button(s.hudDisconnect) {
                controller.disconnect()
            }
        }

        Divider()

        Button(s.quitApp) {
            controller.shutdown()
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q", modifiers: .command)
    }
}
