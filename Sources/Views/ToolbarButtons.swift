import SwiftUI

// Off, it's the symbol alone. On, it names what's redacted in the accent color, as a filter that's on does.
struct RedactTextButton: View {
    @Environment(StitchModel.self) private var model

    var body: some View {
        let status = model.hidingStatus
        Button { model.showsHideTextList = true } label: {
            if let status {
                Label {
                    Text(verbatim: status.names)
                        .lineLimit(1)
                        // Beside Restart to Update, longer names would push this button out of the smallest window.
                        .frame(maxWidth: model.update == nil ? 220 : 90)
                } icon: {
                    Image(systemName: "text.redaction")
                }
                .labelStyle(.titleAndIcon)
                .foregroundStyle(Color.accentColor)
            } else {
                Label("Redact Text", systemImage: "text.redaction")
            }
        }
        .help(status.map { "Redacting \($0.names) in everything you save" }
            ?? "Find text, such as card digits, and cover it with a black box in everything you save")
        .accessibilityLabel("Redact Text")
        .disabled(model.recording.isRecording)
    }
}

// Shows once build.sh installs a newer build over this one. The tooltip lists what it changes.
struct RestartToUpdateButton: View {
    @Environment(StitchModel.self) private var model

    var body: some View {
        if let update = model.update {
            let blocker = model.restartBlocker
            Button { model.restartToUpdate() } label: {
                Label {
                    Text("Restart to Update")
                } icon: {
                    Image(systemName: "arrow.clockwise.circle.fill")
                        .foregroundStyle(blocker == nil ? .green : .secondary)
                }
                .labelStyle(.titleAndIcon)
            }
            .disabled(blocker != nil)
            .help(blocker ?? update.tip)
        }
    }
}
