//
//  PublisherInstallBrowser.swift
//  Whisky
//
//  This file is part of Whisky.
//
//  Whisky is free software: you can redistribute it and/or modify it under the terms
//  of the GNU General Public License as published by the Free Software Foundation,
//  either version 3 of the License, or (at your option) any later version.
//
//  Whisky is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY;
//  without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
//  PURPOSE. See the GNU General Public License for more details.
//
//  You should have received a copy of the GNU General Public License along with Whisky.
//  If not, see https://www.gnu.org/licenses/.
//

import AppKit
import SwiftUI
import WebKit

struct PublisherInstallerPrompt: Identifiable {
    let title: String
    let pageURL: URL
    let activityID: UUID
    let startInstall: (URL) -> Void

    var id: UUID { activityID }
}

/// Keeps a curated publisher's download flow inside Champagne, then runs only
/// a Windows installer the user explicitly downloaded and chose to install.
struct PublisherInstallBrowser: View {
    @Environment(\.dismiss) private var dismiss

    let gameTitle: String
    let pageURL: URL
    let startInstall: (URL) -> Void

    @State private var downloadedInstallerURL: URL?
    @State private var statusMessage: String?
    @State private var errorMessage: String?
    @State private var isDownloading = false
    @State private var isInstalling = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(gameTitle)
                        .font(.headline)
                    Text("Official publisher page · \(pageURL.host() ?? pageURL.absoluteString)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .disabled(isInstalling)
            }
            .padding(14)

            Divider()

            GeometryReader { geometry in
                let webViewWidth = min(geometry.size.width, geometry.size.height * 9.0 / 16.0)
                PublisherWebView(
                    pageURL: pageURL,
                    onDownloadStarted: {
                        isDownloading = true
                        statusMessage = "Downloading the publisher's installer…"
                    },
                    onDownloadFinished: { url in
                        isDownloading = false
                        downloadedInstallerURL = url
                        statusMessage = "Installer downloaded: \(url.lastPathComponent)"
                    },
                    onDownloadFailed: { message in
                        isDownloading = false
                        statusMessage = nil
                        errorMessage = message
                    }
                )
                .frame(width: webViewWidth, height: webViewWidth * 16.0 / 9.0)
                .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
            }

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                if let downloadedInstallerURL {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Ready to install")
                                .font(.subheadline.weight(.semibold))
                            Text(downloadedInstallerURL.lastPathComponent)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Button("Install in Champagne") {
                            guard !isInstalling else { return }
                            isInstalling = true
                            startInstall(downloadedInstallerURL)
                            dismiss()
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isInstalling)
                    }
                } else if isDownloading {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(statusMessage ?? "Downloading the publisher's installer…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("Download a Windows .exe or .msi installer from this official page. Champagne will ask before running it.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let statusMessage, !isDownloading {
                    Text(statusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(14)
        }
        .frame(
            minWidth: 560, idealWidth: 660, maxWidth: 760,
            minHeight: 700, idealHeight: 920, maxHeight: 1080
        )
        .interactiveDismissDisabled(isInstalling)
        .alert("Publisher installation", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .onDisappear {
            if !isInstalling, let downloadedInstallerURL {
                try? FileManager.default.removeItem(at: downloadedInstallerURL)
            }
        }
    }
}

private struct PublisherWebView: NSViewRepresentable {
    let pageURL: URL
    let onDownloadStarted: () -> Void
    let onDownloadFinished: (URL) -> Void
    let onDownloadFailed: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onDownloadStarted: onDownloadStarted,
            onDownloadFinished: onDownloadFinished,
            onDownloadFailed: onDownloadFailed
        )
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.preferredContentMode = .mobile
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.load(URLRequest(url: pageURL))
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {}

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.stopLoading()
        coordinator.cancelDownload()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
        private let onDownloadStarted: () -> Void
        private let onDownloadFinished: (URL) -> Void
        private let onDownloadFailed: (String) -> Void
        private var destinations: [ObjectIdentifier: URL] = [:]
        private var activeDownloads: [ObjectIdentifier: WKDownload] = [:]

        init(
            onDownloadStarted: @escaping () -> Void,
            onDownloadFinished: @escaping (URL) -> Void,
            onDownloadFailed: @escaping (String) -> Void
        ) {
            self.onDownloadStarted = onDownloadStarted
            self.onDownloadFinished = onDownloadFinished
            self.onDownloadFailed = onDownloadFailed
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }

            guard ["https"].contains(url.scheme?.lowercased() ?? "") else {
                decisionHandler(.cancel)
                onDownloadFailed("This page tried to open a non-secure or external link. Champagne only opens secure web pages here.")
                return
            }

            if navigationAction.shouldPerformDownload {
                onDownloadStarted()
                decisionHandler(.download)
            } else {
                if navigationAction.targetFrame == nil {
                    webView.load(navigationAction.request)
                    decisionHandler(.cancel)
                } else {
                    decisionHandler(.allow)
                }
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationResponse: WKNavigationResponse,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void
        ) {
            if !navigationResponse.canShowMIMEType {
                onDownloadStarted()
                decisionHandler(.download)
            } else {
                decisionHandler(.allow)
            }
        }

        func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
            track(download)
        }

        func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
            track(download)
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            guard navigationAction.targetFrame == nil,
                  let url = navigationAction.request.url,
                  url.scheme?.lowercased() == "https"
            else { return nil }
            webView.load(navigationAction.request)
            return nil
        }

        func download(
            _ download: WKDownload,
            decideDestinationUsing response: URLResponse,
            suggestedFilename: String,
            completionHandler: @escaping @MainActor @Sendable (URL?) -> Void
        ) {
            let filename = URL(fileURLWithPath: suggestedFilename).lastPathComponent
            let fileExtension = URL(fileURLWithPath: filename).pathExtension.lowercased()
            guard ["exe", "msi"].contains(fileExtension) else {
                activeDownloads.removeValue(forKey: ObjectIdentifier(download))
                onDownloadFailed("Champagne can run Windows .exe and .msi installers from this page. This download was not one of those file types.")
                completionHandler(nil)
                return
            }
            guard activeDownloads.count == 1 else {
                activeDownloads.removeValue(forKey: ObjectIdentifier(download))
                onDownloadFailed("Download one installer at a time from this page.")
                completionHandler(nil)
                return
            }

            do {
                let directory = try Self.installersDirectory()
                let destination = directory.appending(path: "\(UUID().uuidString)-\(filename)")
                destinations[ObjectIdentifier(download)] = destination
                completionHandler(destination)
            } catch {
                activeDownloads.removeValue(forKey: ObjectIdentifier(download))
                onDownloadFailed(error.localizedDescription)
                completionHandler(nil)
            }
        }

        func downloadDidFinish(_ download: WKDownload) {
            let identifier = ObjectIdentifier(download)
            activeDownloads.removeValue(forKey: identifier)
            guard let destination = destinations.removeValue(forKey: identifier) else { return }
            onDownloadFinished(destination)
        }

        func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
            activeDownloads.removeValue(forKey: ObjectIdentifier(download))
            if let destination = destinations.removeValue(forKey: ObjectIdentifier(download)) {
                try? FileManager.default.removeItem(at: destination)
            }
            onDownloadFailed(error.localizedDescription)
        }

        func cancelDownload() {
            let downloads = Array(activeDownloads.values)
            let partialFiles = Array(destinations.values)
            activeDownloads.removeAll()
            destinations.removeAll()
            downloads.forEach { $0.cancel { _ in } }
            partialFiles.forEach { try? FileManager.default.removeItem(at: $0) }
        }

        private func track(_ download: WKDownload) {
            activeDownloads[ObjectIdentifier(download)] = download
            download.delegate = self
            onDownloadStarted()
        }

        private static func installersDirectory() throws -> URL {
            let supportDirectory = try FileManager.default.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
            let directory = supportDirectory
                .appending(path: Bundle.main.bundleIdentifier ?? "Champagne", directoryHint: .isDirectory)
                .appending(path: "Publisher Installers", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            return directory
        }
    }
}
