import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @State private var inputURL: URL?
    @State private var isProcessing = false
    @State private var framesProcessed: UInt64 = 0
    @State private var estimatedTotalFrames: UInt64 = 0
    @State private var statusMessage = "Choose a video to get started."
    @State private var errorMessage: String?
    @State private var showingError = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Frame Booster")
                    .font(.largeTitle.bold())
                Text("Interpolate a video and export the result as an MKV file.")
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

            if isProcessing {
                VStack(alignment: .leading, spacing: 8) {
                    if estimatedTotalFrames > 0 {
                        ProgressView(value: min(Double(framesProcessed) / Double(estimatedTotalFrames), 1))
                        Text("Processed \(framesProcessed) of about \(estimatedTotalFrames) frames")
                    } else {
                        ProgressView()
                        Text("Processed \(framesProcessed) frames")
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            } else {
                Text(statusMessage)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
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
        panel.allowedContentTypes = [.movie, UTType(filenameExtension: "mkv")].compactMap { $0 }

        guard panel.runModal() == .OK, let url = panel.url else { return }
        inputURL = url
        statusMessage = "Ready to export \(url.lastPathComponent)."
        errorMessage = nil
    }

    private func chooseDestinationAndExport() {
        guard let inputURL else { return }

        let panel = NSSavePanel()
        panel.title = "Export interpolated video"
        panel.message = "Choose where to save the new Matroska video."
        panel.nameFieldStringValue = "\(inputURL.deletingPathExtension().lastPathComponent)-interpolated.mkv"
        panel.allowedContentTypes = [UTType(filenameExtension: "mkv")].compactMap { $0 }
        panel.isExtensionHidden = false
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let selectedOutputURL = panel.url else { return }
        let outputURL = selectedOutputURL.pathExtension.lowercased() == "mkv"
            ? selectedOutputURL
            : selectedOutputURL.appendingPathExtension("mkv")
        startExport(inputURL: inputURL, outputURL: outputURL)
    }

    private func startExport(inputURL: URL, outputURL: URL) {
        isProcessing = true
        framesProcessed = 0
        estimatedTotalFrames = 0
        statusMessage = "Preparing export…"
        errorMessage = nil

        let inputAccess = inputURL.startAccessingSecurityScopedResource()
        let outputAccess = outputURL.startAccessingSecurityScopedResource()

        FrameBoosterRunner().processInputPath(
            inputURL.path,
            outputPath: outputURL.path,
            progress: { processed, total in
                framesProcessed = processed
                estimatedTotalFrames = total
            },
            completion: { message in
                if inputAccess { inputURL.stopAccessingSecurityScopedResource() }
                if outputAccess { outputURL.stopAccessingSecurityScopedResource() }

                isProcessing = false
                if let message {
                    errorMessage = message
                    statusMessage = "Export failed."
                    showingError = true
                } else {
                    statusMessage = "Saved to \(outputURL.path)."
                }
            }
        )
    }
}

#Preview {
    ContentView()
}
