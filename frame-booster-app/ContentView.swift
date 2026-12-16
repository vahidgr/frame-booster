import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Containers the SDK reads: anything FFmpeg opens, plus M3U playlists of media files (joined by the SDK).
/// MP4-family inputs give MP4 output; everything else gives MKV (see sdk/README.md).
let supportedInputExtensions = ["mp4", "mov", "m4v", "3gp", "mkv", "webm", "avi", "ts", "mts", "m2ts",
                                "mpg", "mpeg", "flv", "wmv", "m3u8", "m3u"]

struct ContentView: View {
    @State private var inputURL: URL?
    @State private var referenceURL: URL?
    @State private var method = 3  // 0 learned, 1 classical, 2 hybrid, 3 ensemble (default)
    @State private var runner: FrameBoosterRunner?
    @State private var isProcessing = false
    @State private var isCancelling = false
    @State private var framesProcessed: UInt64 = 0
    @State private var estimatedTotalFrames: UInt64 = 0
    @State private var statusMessage = "Choose a video to get started."
    @State private var psnrMessage: String?
    @State private var errorMessage: String?
    @State private var showingError = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Frame Booster")
                    .font(.largeTitle.bold())
                Text("Interpolate a video and export as MKV or MP4.")
                    .foregroundStyle(.secondary)
            }

            GroupBox("Source video") {
                HStack(spacing: 12) {
                    Image(systemName: "film")
                        .font(.title2)
                        .foregroundStyle(.tint)
                    Text(inputURL?.lastPathComponent ?? "No video selected")
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    Button("Choose Video…", action: chooseInput)
                        .disabled(isProcessing)
                }
                .padding(.vertical, 5)
            }

            GroupBox("Reference video (optional)") {
                HStack(spacing: 12) {
                    Image(systemName: "checkmark.seal")
                        .font(.title2)
                        .foregroundStyle(.tint)
                    Text(referenceURL?.lastPathComponent ?? "None: PSNR is not computed")
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    if referenceURL != nil {
                        Button("Clear", action: clearReference)
                            .disabled(isProcessing)
                    }
                    Button("Choose reference (optional)", action: chooseReference)
                        .disabled(isProcessing)
                }
                .padding(.vertical, 5)
            }

            GroupBox("Method") {
                VStack(alignment: .leading, spacing: 6) {
                    Picker("Method", selection: $method) {
                        Text("Ensemble").tag(3)
                        Text("Hybrid").tag(2)
                        Text("Learned").tag(0)
                        Text("Classical").tag(1)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .disabled(isProcessing)
                    Text(methodDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 5)
            }

            if isProcessing {
                VStack(alignment: .leading, spacing: 8) {
                    if estimatedTotalFrames > 0 {
                        ProgressView(value: min(Double(framesProcessed) / Double(estimatedTotalFrames), 1))
                        Text("Processed \(framesProcessed) of about \(estimatedTotalFrames) frames")
                    } else {
                        ProgressView()
                        Text("Processed \(framesProcessed) frames")
                    }
                    HStack {
                        Text(statusMessage)
                        Spacer()
                        Button("Cancel", action: cancelExport)
                            .disabled(isCancelling)
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text(statusMessage)
                        .lineLimit(2)
                    if let psnrMessage {
                        Text(psnrMessage)
                            .lineLimit(2)
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                Button("Choose Destination & Export", action: chooseDestinationAndExport)
                    .buttonStyle(.borderedProminent)
                    .disabled(inputURL == nil || isProcessing)
            }
        }
        .padding(24)
        .frame(width: 560)
        .alert("Export failed", isPresented: $showingError) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(errorMessage ?? "The export failed.")
        }
    }

    private func chooseInput() {
        let panel = NSOpenPanel()
        panel.title = "Choose a video"
        panel.message = "Select the video you want to interpolate."
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.movie] + supportedInputExtensions.compactMap { UTType(filenameExtension: $0) }

        guard panel.runModal() == .OK, let url = panel.url else { return }
        inputURL = url
        statusMessage = "Ready to export \(url.lastPathComponent)."
        errorMessage = nil
    }

    private func chooseReference() {
        let panel = NSOpenPanel()
        panel.title = "Choose a reference video"
        panel.message = "Optional. Select the ground-truth video. Its frames are compared with the export frame by frame."
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.movie] + supportedInputExtensions.compactMap { UTType(filenameExtension: $0) }

        guard panel.runModal() == .OK, let url = panel.url else { return }
        referenceURL = url
        psnrMessage = nil
    }

    private func clearReference() {
        referenceURL = nil
        psnrMessage = nil
    }

    private func chooseDestinationAndExport() {
        guard let inputURL else { return }

        let panel = NSSavePanel()
        panel.title = "Export interpolated video"
        panel.message = "Choose where to save the new MKV or MP4 video."
        panel.nameFieldStringValue = "\(inputURL.deletingPathExtension().lastPathComponent)-interpolated.mkv"
        panel.allowedContentTypes = ["mkv", "mp4"].compactMap { UTType(filenameExtension: $0) }
        panel.isExtensionHidden = false
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let selectedOutputURL = panel.url else { return }
        let outputExtension = selectedOutputURL.pathExtension.lowercased()
        let outputURL = outputExtension == "mkv" || outputExtension == "mp4"
            ? selectedOutputURL
            : selectedOutputURL.appendingPathExtension("mkv")
        startExport(inputURL: inputURL, outputURL: outputURL, referenceURL: referenceURL, method: method)
    }

    private func startExport(inputURL: URL, outputURL: URL, referenceURL: URL?, method: Int) {
        isProcessing = true
        isCancelling = false
        framesProcessed = 0
        estimatedTotalFrames = 0
        statusMessage = "Preparing export…"
        errorMessage = nil
        psnrMessage = nil

        let inputAccess = inputURL.startAccessingSecurityScopedResource()
        let outputAccess = outputURL.startAccessingSecurityScopedResource()
        let referenceAccess = referenceURL?.startAccessingSecurityScopedResource() ?? false

        let jobRunner = FrameBoosterRunner()
        runner = jobRunner
        jobRunner.processInputPath(
            inputURL.path,
            outputPath: outputURL.path,
            referencePath: referenceURL?.path,
            method: method,
            progress: { processed, total in
                framesProcessed = processed
                estimatedTotalFrames = total
            },
            completion: { cancelled, message, info in
                if inputAccess { inputURL.stopAccessingSecurityScopedResource() }
                if outputAccess { outputURL.stopAccessingSecurityScopedResource() }
                if referenceAccess { referenceURL?.stopAccessingSecurityScopedResource() }

                isProcessing = false
                isCancelling = false
                runner = nil
                if cancelled {
                    statusMessage = "Export canceled. No partial file was saved."
                } else if let message {
                    errorMessage = message
                    statusMessage = "Export failed."
                    showingError = true
                } else {
                    statusMessage = "Saved to \(outputURL.path)."
                    let usedLearned = info?["learned"]?.boolValue ?? false
                    var lines: [String] = []
                    let usedAmt = info?["amt"]?.boolValue ?? false
                    if method != 1 && !usedLearned {
                        lines.append("The learned model is missing from this build, so the classical method was used.")
                    } else if method == 3 && !usedAmt {
                        lines.append("The AMT model could not be loaded, so the ensemble ran as the hybrid method.")
                    } else {
                        lines.append(methodName(method))
                    }
                    if let info, let text = psnrText(info) {
                        lines.append(text)
                    } else if referenceURL != nil {
                        lines.append("PSNR not computed: the reference must have the same size as the output and at least as many frames.")
                    }
                    psnrMessage = lines.joined(separator: "\n")
                }
            }
        )
    }

    private var methodDescription: String {
        switch method {
        case 1: return "Faster and lighter on memory, with lower quality."
        case 0: return "Learned model only. Videos larger than 4K use the classical method."
        case 3: return "Averages three layers: learned, classical and AMT-S with flip and swap variants. Best measured quality (28.2 dB). Non-commercial use only (AMT-S, CC BY-NC-SA)."
        default: return "Averages the learned and classical results. Uses about 0.4 GB more memory than the learned method."
        }
    }

    private func methodName(_ method: Int) -> String {
        switch method {
        case 1: return "Method: classical."
        case 0: return "Method: learned (RIFE)."
        case 3: return "Method: ensemble (learned, classical and AMT-S)."
        default: return "Method: hybrid (learned and classical averaged)."
        }
    }

    private func psnrText(_ info: [String: NSNumber]) -> String? {
        guard let mean = info["meanInterpolated"]?.doubleValue,
              let minimum = info["minInterpolated"]?.doubleValue,
              let overall = info["meanAll"]?.doubleValue else { return nil }
        return String(format: "PSNR (interpolated frames vs reference): %.2f dB, min %.2f dB (all frames: %.2f dB)",
                      mean, minimum, overall)
    }

    private func cancelExport() {
        guard isProcessing, !isCancelling else { return }
        isCancelling = true
        statusMessage = "Cancelling…"
        runner?.cancel()
    }
}

#Preview {
    ContentView()
}
