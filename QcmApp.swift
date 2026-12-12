import AppKit
import Carbon
import SwiftUI

// MARK: - Fenêtre flottante transparente et déplaçable
final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

// MARK: - Modèle & Logique de capture / appel à agy
@MainActor
final class QcmViewModel: ObservableObject {
    @Published var answerText: String = ""
    @Published var isCapturing: Bool = false

    let model: String
    let effort: String
    private var requestID: Int = 0

    init(model: String = "gemini-4-hydrogen", effort: String = "low") {
        self.model = model
        self.effort = effort
    }

    func capture(window: NSWindow?) {
        guard !isCapturing else { return }
        isCapturing = true
        answerText = "..."
        requestID += 1
        let currentReq = requestID

        // Masquer temporairement l'overlay pour qu'il n'apparaisse pas sur la capture
        window?.orderOut(nil)

        Task {
            try? await Task.sleep(nanoseconds: 250_000_000)

            let pid = ProcessInfo.processInfo.processIdentifier
            let workDir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().path
            let tmpPath = "/tmp/qcm_capture_\(pid).png"
            let imgPath = (workDir as NSString).appendingPathComponent(".qcm_capture_\(pid).png")

            Self.removeFile(tmpPath)
            Self.removeFile(imgPath)

            let captureOK = await Task.detached { () -> Bool in
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                proc.arguments = ["-x", "-t", "png", tmpPath]
                do {
                    try proc.run()
                    proc.waitUntilExit()
                    return proc.terminationStatus == 0
                } catch {
                    return false
                }
            }.value

            // Réafficher la fenêtre immédiatement après la capture d'écran
            window?.orderFrontRegardless()

            guard captureOK,
                  FileManager.default.fileExists(atPath: tmpPath),
                  (try? FileManager.default.attributesOfItem(atPath: tmpPath)[.size] as? Int ?? 0) ?? 0 > 0
            else {
                Self.removeFile(tmpPath)
                self.isCapturing = false
                self.answerText = "Erreur capture"
                return
            }

            do {
                try FileManager.default.moveItem(atPath: tmpPath, toPath: imgPath)
            } catch {
                Self.removeFile(tmpPath)
                Self.removeFile(imgPath)
                self.isCapturing = false
                self.answerText = "Erreur fichier"
                return
            }

            let model = self.model
            let effort = self.effort

            let (_, response) = await Task.detached { () -> (Bool, String) in
                defer { QcmViewModel.removeFile(imgPath) }
                let prompt = QcmViewModel.buildImagePrompt(imagePath: imgPath)
                return QcmViewModel.askAgy(prompt: prompt, model: model, effort: effort, workDir: workDir)
            }.value

            guard currentReq == self.requestID else { return }
            self.isCapturing = false
            self.answerText = response.isEmpty ? "—" : response
        }
    }

    nonisolated static func removeFile(_ path: String) {
        try? FileManager.default.removeItem(atPath: path)
    }

    nonisolated static func buildImagePrompt(imagePath: String) -> String {
        return """
        Lis et analyse la capture d'écran située à : \(imagePath)

        Tu es un assistant spécialisé dans la résolution de QCM.
        La capture peut contenir UNE ou PLUSIEURS questions, avec ou sans numérotation, et les propositions peuvent avoir des lettres/chiffres (a, b, c, 1, 2...) OU AUCUN préfixe.

        Règles strictes :
        1. NE RÉPONDS QU'AUX QUESTIONS dont l'intégralité de l'énoncé ET l'intégralité des propositions sont complètement visibles à l'écran. Ignore totalement toute question ou proposition coupée.
        2. Pour chaque bonne réponse :
           - Si un chiffre ou une lettre figure devant la proposition choisie (ex: 'a)', 'B.', '1.', '2)'), renvoie UNIQUEMENT cette lettre ou ce chiffre (ex: 'b' ou '2'), sans le texte qui suit. (Si plusieurs réponses sont bonnes pour une question, sépare-les par ', '.)
           - S'il n'y a RIEN (ni lettre ni chiffre) devant les propositions, renvoie la phrase entière de la bonne réponse.
        3. Format de sortie :
           - S'il y a une seule question complète : renvoie uniquement la réponse.
           - S'il y a plusieurs questions complètes : renvoie une ligne par question sous la forme :
             Q1 : <réponse>
             Q2 : <réponse>
        4. N'affiche AUCUNE réflexion, AUCUNE explication, AUCUNE phrase d'introduction ou de conclusion. Uniquement la ou les réponses.
        """
    }

    nonisolated static func findAgyExecutable() -> String {
        let candidates = [
            "\(NSHomeDirectory())/.local/bin/agy",
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy"
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return "agy"
    }

    nonisolated static func askAgy(prompt: String, model: String, effort: String, workDir: String) -> (Bool, String) {
        let proc = Process()
        let agyPath = findAgyExecutable()

        if agyPath.contains("/") {
            proc.executableURL = URL(fileURLWithPath: agyPath)
            proc.arguments = [
                "-p", prompt,
                "--disable-slash-commands",
                "--model", model,
                "--effort", effort,
                "--output-format", "json"
            ]
        } else {
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            proc.arguments = [
                "agy",
                "-p", prompt,
                "--disable-slash-commands",
                "--model", model,
                "--effort", effort,
                "--output-format", "json"
            ]
        }

        proc.currentDirectoryURL = URL(fileURLWithPath: workDir)

        var env = ProcessInfo.processInfo.environment
        let extraPaths = "\(NSHomeDirectory())/.local/bin:/opt/homebrew/bin:/usr/local/bin"
        if let existing = env["PATH"] {
            env["PATH"] = "\(extraPaths):\(existing)"
        } else {
            env["PATH"] = "\(extraPaths):/usr/bin:/bin:/usr/sbin:/sbin"
        }
        proc.environment = env

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        do {
            try proc.run()
        } catch {
            return (false, "Erreur agy")
        }

        proc.waitUntilExit()

        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        let outStr = String(data: outData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let errStr = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if proc.terminationStatus != 0 {
            return (false, errStr.isEmpty ? (outStr.isEmpty ? "Erreur \(proc.terminationStatus)" : outStr) : errStr)
        }

        if let jsonData = outStr.data(using: .utf8),
           let payload = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] {
            if let status = payload["status"] as? String, status != "SUCCESS" {
                let errMsg = (payload["error"] as? String) ?? "Statut : \(status)"
                return (false, errMsg)
            }
            if let resp = payload["response"] as? String {
                return (true, resp.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }

        return (true, outStr)
    }
}

// MARK: - Bouton natif AppKit qui permet à la fois de cliquer ET de glisser la fenêtre
struct DraggableCaptureOverlay: NSViewRepresentable {
    var onClick: () -> Void
    weak var window: NSWindow?

    func makeNSView(context: Context) -> ClickOrDragView {
        let view = ClickOrDragView()
        view.onClick = onClick
        view.targetWindow = window
        return view
    }

    func updateNSView(_ nsView: ClickOrDragView, context: Context) {
        nsView.onClick = onClick
        nsView.targetWindow = window
    }

    final class ClickOrDragView: NSView {
        var onClick: (() -> Void)?
        weak var targetWindow: NSWindow?
        private var startMouse: NSPoint = .zero
        private var startOrigin: NSPoint = .zero
        private var didDrag = false

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            startMouse = NSEvent.mouseLocation
            startOrigin = (targetWindow ?? window)?.frame.origin ?? .zero
            didDrag = false
        }

        override func mouseDragged(with event: NSEvent) {
            let current = NSEvent.mouseLocation
            let dx = current.x - startMouse.x
            let dy = current.y - startMouse.y
            if !didDrag && hypot(dx, dy) > 3 {
                didDrag = true
            }
            if didDrag {
                (targetWindow ?? window)?.setFrameOrigin(
                    NSPoint(x: startOrigin.x + dx, y: startOrigin.y + dy)
                )
            }
        }

        override func mouseUp(with event: NSEvent) {
            if !didDrag {
                onClick?()
            }
            didDrag = false
        }
    }
}

struct QcmOverlayView: View {
    @ObservedObject var viewModel: QcmViewModel
    weak var window: NSWindow?

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Button {
                viewModel.capture(window: window)
            } label: {
                Text(viewModel.isCapturing ? "…" : " ")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundStyle(.black)
                    .frame(width: 28, height: 28)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .overlay(
                DraggableCaptureOverlay(
                    onClick: {
                        if !viewModel.isCapturing {
                            viewModel.capture(window: window)
                        }
                    },
                    window: window
                )
            )
            .help("Cliquer pour capturer • Glisser pour déplacer • Option+Space pour afficher/masquer")

            if !viewModel.answerText.isEmpty {
                Text(viewModel.answerText)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(.black)
                    .multilineTextAlignment(.leading)
                    .lineLimit(6)
                    .fixedSize(horizontal: false, vertical: true)
                    .allowsHitTesting(false)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(Color.clear)
        .contextMenu {
            Button("Effacer la réponse") {
                viewModel.answerText = ""
            }
            Divider()
            Button("Quitter") {
                NSApplication.shared.terminate(nil)
            }
        }
    }
}

// MARK: - AppDelegate & Configuration de la fenêtre transparente
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var panel: FloatingPanel!
    var viewModel: QcmViewModel!

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        var model = "gemini-4-hydrogen"
        var effort = "low"

        var i = 1
        while i < args.count {
            if args[i] == "--model", i + 1 < args.count {
                model = args[i + 1]
                i += 2
            } else if args[i] == "--effort", i + 1 < args.count {
                effort = args[i + 1]
                i += 2
            } else {
                i += 1
            }
        }

        viewModel = QcmViewModel(model: model, effort: effort)

        let rect = NSRect(x: 120, y: 720, width: 320, height: 64)
        panel = FloatingPanel(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true

        let contentView = QcmOverlayView(viewModel: viewModel, window: panel)
        let hostingView = NSHostingView(rootView: contentView)
        hostingView.frame = rect
        hostingView.autoresizingMask = [.width, .height]
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor

        panel.contentView = hostingView
        panel.makeKeyAndOrderFront(nil)

        registerGlobalHotKey()
    }

    func toggleVisibility() {
        if panel.isVisible {
            panel.orderOut(nil)
        } else {
            panel.orderFrontRegardless()
        }
    }

    private func registerGlobalHotKey() {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, userData -> OSStatus in
                guard let userData else { return noErr }
                let delegate = Unmanaged<AppDelegate>.fromOpaque(userData).takeUnretainedValue()
                DispatchQueue.main.async {
                    delegate.toggleVisibility()
                }
                return noErr
            },
            1,
            &eventType,
            selfPtr,
            nil
        )

        var hotKeyRef: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x51434D48), id: 1) // 'QCMH'
        RegisterEventHotKey(
            UInt32(kVK_Space),
            UInt32(optionKey),
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
    }
}

// MARK: - Point d'entrée
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.run()
