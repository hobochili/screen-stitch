import SwiftUI

// The Software Update window, which Check for Updates… opens: what main brings, and updating to it.
struct UpdateCheckView: View {
    @Environment(StitchModel.self) private var model
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let check = model.updateCheck {
                content(check)
            }
        }
        .padding(20)
        .frame(width: 500, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            if model.updateCheck == nil {
                model.checkForUpdates()
            }
        }
    }

    @ViewBuilder private func content(_ check: UpdateCheck) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(verbatim: title(check))
                        .font(.headline)
                    if check.isBusy {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
                if let detail = detail(check) {
                    Text(verbatim: detail)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if case let .blocked(reason) = check.state {
                    Label { Text(verbatim: reason) } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        if !check.incoming.isEmpty, [.available, .pulling, .building].contains(check.state) || isBlocked(check) {
            changes(check.incoming)
        }
        if !check.log.isEmpty, showsLogToggle(check) {
            DisclosureGroup("Log", isExpanded: Binding(get: { check.showsLog }, set: { check.showsLog = $0 })) {
                log(check.log)
            }
        }
        HStack {
            if check.state == .buildFailed || failed(check) {
                Button("Copy Log") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(check.log, forType: .string)
                }
                .disabled(check.log.isEmpty)
            }
            Spacer()
            buttons(check)
        }
    }

    @ViewBuilder private func buttons(_ check: UpdateCheck) -> some View {
        switch check.state {
        case .checking, .pulling, .building:
            Button("Hide") { dismissWindow(id: "updates") }
                .keyboardShortcut(.cancelAction)
        case .available:
            Button("Not Now") { dismissWindow(id: "updates") }
                .keyboardShortcut(.cancelAction)
            Button("Update") { Task { await check.update() } }
                .keyboardShortcut(.defaultAction)
        case .upToDate where model.update == nil:
            Button("OK") { dismissWindow(id: "updates") }
                .keyboardShortcut(.defaultAction)
        case .upToDate, .installed:
            Button("Later") { dismissWindow(id: "updates") }
                .keyboardShortcut(.cancelAction)
            Button("Restart to Update") { model.restartToUpdate() }
                .keyboardShortcut(.defaultAction)
                .disabled(model.update == nil || model.restartBlocker != nil)
        case .blocked, .failed, .buildFailed:
            Button("Close") { dismissWindow(id: "updates") }
                .keyboardShortcut(.cancelAction)
            Button("Check Again") { model.checkForUpdates() }
                .keyboardShortcut(.defaultAction)
        }
    }

    private func title(_ check: UpdateCheck) -> String {
        let count = check.incoming.count == 1 ? "1 change" : "\(check.incoming.count) changes"
        switch check.state {
        case .checking: return "Checking for updates…"
        case .upToDate: return model.update == nil ? "Screen Stitch is up to date" : "A newer build is installed"
        case .available, .blocked: return "\(count) on main since this build"
        case let .failed(title, _): return title
        case .pulling: return "Pulling \(count)…"
        case .building: return "Building Screen Stitch…"
        case .installed: return "The new build is installed"
        case .buildFailed: return "The build failed"
        }
    }

    private func detail(_ check: UpdateCheck) -> String? {
        let source = check.source.map(abbreviatedPath) ?? ""
        switch check.state {
        case .checking: return "Fetching main into \(source)."
        case .upToDate:
            return model.update == nil ? "Version \(Update.versionLabel) has everything on main." : restartDetail
        case .available:
            return "Update pulls them into \(source), then builds and installs Screen Stitch, which takes about a minute. "
                + "You can keep working meanwhile."
        case .blocked: return nil
        case let .failed(_, reason): return reason
        case .pulling: return "Into \(source)."
        case .building: return "This takes about a minute. You can keep working meanwhile."
        case .installed: return restartDetail
        case .buildFailed: return "Nothing was installed, so this copy is as it was. The log says what went wrong."
        }
    }

    private var restartDetail: String {
        model.restartBlocker ?? "Restart Screen Stitch to use it. You can also restart later from the Screen Stitch menu."
    }

    private func isBlocked(_ check: UpdateCheck) -> Bool {
        if case .blocked = check.state { return true }
        return false
    }

    private func failed(_ check: UpdateCheck) -> Bool {
        if case .failed = check.state { return true }
        return false
    }

    private func showsLogToggle(_ check: UpdateCheck) -> Bool {
        check.state == .building || check.state == .buildFailed || failed(check)
    }

    private func changes(_ subjects: [String]) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(subjects.enumerated()), id: \.offset) { _, subject in
                    Text(verbatim: "· \(subject)")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(10)
        }
        .frame(height: min(CGFloat(subjects.count) * 22 + 20, 180))
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
    }

    private func log(_ text: String) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                Text(verbatim: text)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                Color.clear.frame(height: 1).id("end")
            }
            .frame(height: 180)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 6))
            .onChange(of: text) { proxy.scrollTo("end", anchor: .bottom) }
            .onAppear { proxy.scrollTo("end", anchor: .bottom) }
        }
    }
}
