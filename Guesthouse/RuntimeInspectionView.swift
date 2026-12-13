#if DEBUG
import SwiftUI
import GuesthouseCore
import GuesthouseClientKit

struct RuntimeInspectionView: View {
    let storageLoaded: Bool
    @State private var model = RuntimeInspectionModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Lume candidate").font(.headline)
            Text("Guesthouse verifies the installed app and runs version and help commands with private settings only for an approved build. No development Mac starts.")
                .foregroundStyle(.secondary)
            if !storageLoaded {
                Text("Prepare storage if needed, then check the runtime connection again.")
            }
            HStack {
                Button("Inspect Lume installation", action: model.inspect)
                    .disabled(!storageLoaded || !model.canInspect)
                    .accessibilityIdentifier("inspectRuntime")
                if let work = model.work {
                    ProgressView().controlSize(.small).accessibilityLabel("Inspecting installation")
                    Button("Stop waiting", action: model.stopWaiting).disabled(work.isCancelled)
                }
            }
            if let outcome = model.outcome {
                result(outcome).textSelection(.enabled).accessibilityIdentifier("runtimeInspectionResult")
            }
        }
        .onDisappear(perform: model.stopWaiting)
    }

    @ViewBuilder private func result(_ outcome: RuntimeProbeQuery.Outcome) -> some View {
        switch outcome {
        case .busy:
            Text("An inspection is already running. Wait for it to finish before requesting another.")
        case .unconfirmed:
            Text(RuntimeProbeFailure.outcomeUnknown.userMessage)
        case .report(let report):
            if let failure = report.failure {
                Text(failure.userMessage)
                if failure == .executionHeld {
                    Text("Keep the installation unchanged until a reviewed build enables these commands.")
                } else {
                    Text(failure.recoveryActions.map(\.title).joined(separator: " · ")).foregroundStyle(.secondary)
                }
            } else if let hints = report.advertisements {
                Text("Options advertised in help").font(.headline)
                option("Unattended Tahoe setup", hints.unattendedTahoeAdvertised)
                option("Storage for create, run and attach", hints.createRunAttachStorageAdvertised)
                option("Detached start", hints.detachedRunAdvertised)
                option("Native attachment", hints.nativeAttachAdvertised)
                Text("These options still need live testing. VM and console access remain unavailable.")
            }
        }
    }

    private func option(_ label: LocalizedStringKey, _ advertised: Bool) -> some View {
        LabeledContent(label) { Text(advertised ? "Advertised" : "Not advertised") }
    }
}
#endif
