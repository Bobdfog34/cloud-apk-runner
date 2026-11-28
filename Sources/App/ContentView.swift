import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ContentView: View {
    @State private var authenticated = false
    @State private var isAuthenticating = false
    @State private var authCode: String?
    @State private var verificationURI = "https://github.com/login/device"
    @State private var apkURL: URL?
    @State private var apkSize: Int64 = 0
    @State private var packageName = ""
    @State private var duration = 90
    @State private var status = "Войдите через GitHub и выберите APK до 150 МБ"
    @State private var lastError: String?
    @State private var isBusy = false
    @State private var showPicker = false
    @State private var runID: Int?
    @State private var resultURL: URL?
    @State private var shareItem: ShareItem?
    @State private var authTask: Task<Void, Never>?
    @State private var pollingTask: Task<Void, Never>?

    private let maxAPKSize: Int64 = 150 * 1024 * 1024

    var body: some View {
        NavigationView {
            Form {
                Section("GitHub") {
                    if authenticated {
                        Label("GitHub подключён", systemImage: "checkmark.circle.fill")
                            .foregroundColor(.green)
                        Button("Выйти", role: .destructive) {
                            logout()
                        }
                    } else {
                        Button {
                            authTask = Task { await login() }
                        } label: {
                            HStack {
                                Image(systemName: "person.badge.key")
                                Text(isAuthenticating ? "Ожидаю GitHub…" : "Войти через GitHub")
                            }
                        }
                        .disabled(isAuthenticating)
                    }

                    if let authCode {
                        VStack(spacing: 10) {
                            Text("Код для GitHub").font(.caption).foregroundColor(.secondary)
                            Text(authCode)
                                .font(.system(size: 32, weight: .bold, design: .monospaced))
                                .textSelection(.enabled)
                            HStack {
                                Button("Открыть GitHub") {
                                    openVerificationURL()
                                }
                                Button("Копировать код") {
                                    UIPasteboard.general.string = authCode
                                }
                            }
                            Text("Введите код на github.com/login/device")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .padding(.vertical, 4)
                    }

                    if isAuthenticating {
                        HStack {
                            ProgressView()
                            Text("Подтвердите вход в браузере")
                        }
                    }

                    Text("Токен выдаётся GitHub через Device Flow, хранится в Keychain и не вшит в IPA.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Section("APK") {
                    Button {
                        showPicker = true
                    } label: {
                        HStack {
                            Image(systemName: "doc.badge.plus")
                            Text(apkURL?.lastPathComponent ?? "Выбрать APK")
                        }
                    }
                    .disabled(isBusy)

                    if apkSize > 0 {
                        Text("Размер: \(ByteCountFormatter.string(fromByteCount: apkSize, countStyle: .file))")
                            .font(.caption)
                            .foregroundColor(apkSize <= maxAPKSize ? .green : .red)
                    }

                    TextField("PACKAGE NAME (необязательно)", text: $packageName)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    Picker("Длительность записи", selection: $duration) {
                        Text("30 сек").tag(30)
                        Text("60 сек").tag(60)
                        Text("90 сек").tag(90)
                        Text("120 сек").tag(120)
                        Text("180 сек").tag(180)
                    }
                }

                Section("Запуск") {
                    Button {
                        Task { await start() }
                    } label: {
                        HStack {
                            Image(systemName: "cloud.fill")
                            Text("Запустить в облаке")
                        }
                    }
                    .disabled(isBusy || !authenticated || apkURL == nil || apkSize > maxAPKSize)

                    Button("Обновить статус") {
                        Task { await refresh() }
                    }
                    .disabled(isBusy || runID == nil)

                    if isBusy {
                        HStack {
                            ProgressView()
                            Text("Работаю…")
                        }
                    }

                    Text(status)
                        .font(.footnote)

                    if let error = lastError {
                        Text(error)
                            .font(.footnote)
                            .foregroundColor(.red)
                    }
                }

                Section("Результат") {
                    Button {
                        Task { await downloadResult() }
                    } label: {
                        HStack {
                            Image(systemName: "square.and.arrow.down")
                            Text("Скачать ZIP результата")
                        }
                    }
                    .disabled(isBusy || runID == nil)

                    if let resultURL {
                        Button("Поделиться ZIP") {
                            shareItem = ShareItem(url: resultURL)
                        }
                    }

                    Text("В ZIP: видео экрана, последний скриншот, logcat и логи установки.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle("Cloud APK Runner")
        }
        .sheet(isPresented: $showPicker) {
            APKPicker { url in
                selectAPK(url)
                showPicker = false
            }
        }
        .sheet(item: $shareItem) { item in
            ShareSheet(item: item.url)
        }
        .onAppear {
            authenticated = !(Keychain.load() ?? "").isEmpty
            if authenticated {
                status = "GitHub подключён. Выберите APK до 150 МБ"
            }
        }
        .onDisappear {
            authTask?.cancel()
            pollingTask?.cancel()
        }
    }

    private func login() async {
        await MainActor.run {
            isAuthenticating = true
            lastError = nil
            authCode = nil
        }

        do {
            let device = try await GitHubDeviceAuth.requestCode()
            await MainActor.run {
                authCode = device.userCode
                verificationURI = device.verificationURI.absoluteString
                status = "Введите код на github.com/login/device"
                if let url = URL(string: verificationURI) {
                    UIApplication.shared.open(url)
                }
            }

            let token = try await GitHubDeviceAuth.poll(device: device)
            Keychain.save(token)
            await MainActor.run {
                authenticated = true
                isAuthenticating = false
                authCode = nil
                status = "GitHub подключён. Выберите APK до 150 МБ"
            }
        } catch is CancellationError {
            await MainActor.run {
                isAuthenticating = false
                authCode = nil
            }
        } catch {
            await MainActor.run {
                isAuthenticating = false
                authCode = nil
                lastError = error.localizedDescription
                status = "Не удалось подключить GitHub"
            }
        }
    }

    private func logout() {
        authTask?.cancel()
        Keychain.delete()
        authenticated = false
        isAuthenticating = false
        authCode = nil
        runID = nil
        resultURL = nil
        lastError = nil
        status = "Войдите через GitHub и выберите APK до 150 МБ"
    }

    private func openVerificationURL() {
        guard let url = URL(string: verificationURI) else { return }
        UIApplication.shared.open(url)
    }

    private func makeClient() throws -> GitHubClient {
        guard let token = Keychain.load(), !token.isEmpty else {
            throw GitHubClient.APIError.invalidToken
        }
        return try GitHubClient(token: token)
    }

    private func selectAPK(_ url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
            lastError = "Не удалось прочитать размер APK"
            return
        }
        apkURL = url
        apkSize = Int64(size)
        lastError = apkSize > maxAPKSize ? "APK больше 150 МБ" : nil
        status = apkSize > maxAPKSize ? "Файл слишком большой" : "APK готов к загрузке"
    }

    private func start() async {
        guard let apkURL else { return }

        let client: GitHubClient
        do {
            client = try makeClient()
        } catch {
            lastError = error.localizedDescription
            return
        }

        isBusy = true
        lastError = nil
        defer { isBusy = false }

        do {
            let accessed = apkURL.startAccessingSecurityScopedResource()
            defer {
                if accessed { apkURL.stopAccessingSecurityScopedResource() }
            }

            let data = try Data(contentsOf: apkURL)
            guard Int64(data.count) <= maxAPKSize else {
                throw NSError(domain: "APK", code: 413, userInfo: [
                    NSLocalizedDescriptionKey: "APK больше 150 МБ"
                ])
            }

            let name = apkURL.lastPathComponent
            status = "Проверяю release…"
            let release = try await client.ensureRelease()

            status = "Удаляю старый asset…"
            try await client.deleteAsset(named: name, in: release)

            status = "Загружаю APK…"
            try await client.uploadAsset(to: release, name: name, data: data)

            status = "Запускаю GitHub Actions…"
            let startedAt = Date()
            try await client.dispatch(
                assetName: name,
                packageName: packageName.trimmingCharacters(in: .whitespacesAndNewlines),
                duration: min(180, max(30, duration))
            )

            status = "Ищу запуск workflow…"
            if let run = try await client.findRun(after: startedAt) {
                runID = run.id
                resultURL = nil
                status = "Запуск #\(run.id): \(run.status)"
                startPolling()
            } else {
                status = "Workflow запущен, но запуск ещё не виден. Нажмите «Обновить статус» позже."
            }
        } catch {
            lastError = error.localizedDescription
            status = "Ошибка запуска"
        }
    }

    private func refresh() async {
        guard let runID else { return }

        let client: GitHubClient
        do {
            client = try makeClient()
        } catch {
            lastError = error.localizedDescription
            return
        }

        do {
            if let run = try await client.run(withID: runID) {
                status = "Запуск #\(run.id): \(run.status)"
                    + (run.conclusion.map { " • \($0)" } ?? "")
                if run.status == "completed" {
                    pollingTask?.cancel()
                    status += " • результат готов"
                }
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func startPolling() {
        pollingTask?.cancel()
        pollingTask = Task {
            for _ in 0..<180 {
                guard !Task.isCancelled else { return }
                await refresh()
                if status.contains("completed") { return }
                try? await Task.sleep(nanoseconds: 10_000_000_000)
            }
        }
    }

    private func downloadResult() async {
        guard let runID else { return }

        let client: GitHubClient
        do {
            client = try makeClient()
        } catch {
            lastError = error.localizedDescription
            return
        }

        isBusy = true
        defer { isBusy = false }
        do {
            status = "Скачиваю ZIP результата…"
            let data = try await client.downloadArtifact(runID: runID)
            let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let file = documents.appendingPathComponent("apk-run-\(runID).zip")
            try data.write(to: file)
            resultURL = file
            shareItem = ShareItem(url: file)
            status = "ZIP сохранён"
        } catch {
            lastError = error.localizedDescription
            status = "Не удалось скачать результат"
        }
    }
}

private struct APKPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void
    @Environment(\.presentationMode) private var presentationMode

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, onCancel: { presentationMode.wrappedValue.dismiss() })
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let type = UTType("com.android.package-archive") ?? UTType(filenameExtension: "apk") ?? UTType.data
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [type], asCopy: true)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void
        let onCancel: () -> Void

        init(onPick: @escaping (URL) -> Void, onCancel: @escaping () -> Void) {
            self.onPick = onPick
            self.onCancel = onCancel
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else { return }
            onPick(url)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onCancel()
        }
    }
}
