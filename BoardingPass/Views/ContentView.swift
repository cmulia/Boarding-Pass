import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var session: TestSession

    var body: some View {
        Group {
            switch session.screen {
            case .start: StartView()
            case .confirm: ConfirmView()
            case .running: RunningView()
            case .result: ResultView()
            }
        }
        .padding(26)
        .frame(width: 660, height: 500, alignment: .topLeading)
        .alert(session.alert?.title ?? "",
               isPresented: Binding(get: { session.alert != nil }, set: { if !$0 { session.alert = nil } }),
               actions: { Button("OK") {} },
               message: { Text(session.alert?.message ?? "") })
    }
}

private struct Caption: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 13, weight: .bold)).foregroundStyle(.secondary)
    }
}

struct StartView: View {
    @EnvironmentObject private var session: TestSession

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Caption(text: "F3 MEDIA TEST")
            Text("Test an SD card or USB drive").font(.system(size: 26, weight: .bold))
            Text("F3 fills the drive’s free space with test data, remounts it, and reads everything back to "
                 + "catch fake capacity and bad memory. Logs are saved to Desktop/F3 Logs.")
                .font(.system(size: 14)).fixedSize(horizontal: false, vertical: true)
            Text("Back up anything on the drive first. Use an empty drive for a full-capacity test.")
                .font(.system(size: 14, weight: .semibold)).foregroundStyle(.orange)
            Spacer()
            HStack {
                Text(TestSession.toolsDirectory.map { "F3 tools: " + $0 } ?? "F3 tools not found")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Choose drive…") { session.chooseDrive() }
                    .controlSize(.large).keyboardShortcut(.defaultAction)
            }
        }
    }
}

struct ConfirmView: View {
    @EnvironmentObject private var session: TestSession

    var body: some View {
        if let c = session.candidate {
            VStack(alignment: .leading, spacing: 14) {
                Caption(text: "CONFIRM DRIVE")
                Text("Test \(c.name)?").font(.system(size: 26, weight: .bold))
                Text(c.device + "  ·  " + gb(c.free) + " GB free" + (c.capacity > 0 ? " of " + gb(c.capacity) + " GB" : ""))
                    .font(.system(size: 15, weight: .semibold))
                Text("Back up and verify your footage first. F3 fills free space only, then remounts this volume and "
                     + "reads it back. Use an empty drive for a full-volume test. Close all apps using this drive.")
                    .font(.system(size: 14)).fixedSize(horizontal: false, vertical: true)
                TextField("Asset ID (optional), e.g. SD-07", text: $session.assetID)
                    .textFieldStyle(.roundedBorder).frame(width: 320)
                EraseOptions(candidate: c)
                Spacer()
                HStack {
                    Spacer()
                    Button("Cancel") { session.cancelConfirm() }.keyboardShortcut(.cancelAction)
                    Button(session.eraseFirst ? "Erase and Test…" : "Start test") { session.start() }
                        .keyboardShortcut(.defaultAction)
                        .tint(session.eraseFirst ? .red : nil)
                }.controlSize(.large)
            }
        }
    }

    private func gb(_ bytes: Int64) -> String { String(format: "%.1f", Double(bytes) / 1e9) }
}

/// "Erase drive first" toggle with format and name. Off by default.
struct EraseOptions: View {
    @EnvironmentObject private var session: TestSession
    let candidate: TestSession.Candidate

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: $session.eraseFirst) {
                Text("Erase and format the whole drive first").font(.system(size: 14, weight: .semibold))
            }
            .disabled(candidate.eraseDisk == nil)

            if let disk = candidate.eraseDisk {
                if session.eraseFirst {
                    HStack(spacing: 12) {
                        Picker("Format", selection: $session.eraseFormat) {
                            ForEach(EraseFormat.allCases) { Text($0.label).tag($0) }
                        }
                        .frame(width: 360)
                        TextField("Name", text: $session.eraseName).textFieldStyle(.roundedBorder).frame(width: 150)
                    }
                    Text(warning(disk)).font(.system(size: 12, weight: .semibold)).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("Erase not available: " + (candidate.eraseBlockedReason ?? "unknown reason"))
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
    }

    private func warning(_ disk: WholeDisk) -> String {
        let size = ByteCountFormatter.string(fromByteCount: disk.size, countStyle: .decimal)
        let name = session.eraseFormat.sanitizedName(session.eraseName)
        return "Deletes EVERYTHING on \(disk.mediaName) (\(disk.identifier), \(size))"
            + (disk.volumes.isEmpty ? "" : ", including " + disk.volumes.joined(separator: ", "))
            + ". New volume: “\(name)”. Gives a full-capacity test."
    }
}

struct RunningView: View {
    @EnvironmentObject private var session: TestSession

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Caption(text: "MEDIA TEST IN PROGRESS")
            Text("DO NOT UNPLUG THE DRIVE").font(.system(size: 39, weight: .bold)).foregroundStyle(.red)
                .lineLimit(1).minimumScaleFactor(0.7)
            Text("Don’t eject it or put the Mac to sleep until the test finishes.").font(.system(size: 15))
            Spacer().frame(height: 12)
            Text(session.phaseText).font(.system(size: 21, weight: .bold)).lineLimit(1)
            if session.erasing {
                ProgressView().progressViewStyle(.linear)
            } else {
                ProgressView(value: session.overall, total: 100)
            }
            Text(session.infoText).font(.system(size: 14))
            Spacer()
            HStack {
                Text(session.stopRequested ? "Stopping…" : session.timeText).font(.system(size: 17, weight: .bold))
                Spacer()
                Button("Stop test…") { session.requestStop() }
                    .controlSize(.large).disabled(session.stopRequested || session.erasing)
            }
        }
    }
}

struct ResultView: View {
    @EnvironmentObject private var session: TestSession

    var body: some View {
        if let r = session.outcome {
            VStack(alignment: .leading, spacing: 8) {
                Caption(text: "F3 WRITE / READ RESULT")
                Text(r.verdict.rawValue).font(.system(size: 46, weight: .bold)).foregroundStyle(color(r.verdict))
                Text([r.name, r.asset, r.device].filter { !$0.isEmpty }.joined(separator: "   ·   "))
                    .font(.system(size: 18, weight: .bold))
                Text(r.note).font(.system(size: 13)).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true).frame(minHeight: 40, alignment: .topLeading)
                HStack(alignment: .top) {
                    figure("DATA VERIFIED", r.dataOK, "Write: " + r.writeRate)
                    figure("DATA LOST", r.dataLost, "Read: " + r.readRate)
                }
                Spacer()
                Text(session.statusText).font(.system(size: 14))
                HStack {
                    Button("Open logs") { session.openLogs() }
                    Button("Remove test files…") { session.removeTestFiles() }.disabled(!session.canClean)
                    Spacer()
                    Button("Done") { session.done() }.keyboardShortcut(.defaultAction)
                }.controlSize(.large)
            }
        }
    }

    private func figure(_ caption: String, _ value: String, _ rate: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(caption).font(.system(size: 12, weight: .bold)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 21, weight: .bold))
            Text(rate).font(.system(size: 15))
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func color(_ v: F3Parse.Verdict) -> Color {
        switch v {
        case .pass: .green
        case .fail: .red
        case .needTesting: .orange
        }
    }
}

#Preview("Start") {
    ContentView().environmentObject(TestSession())
}
