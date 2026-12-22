import SwiftUI

/// Six digits to compare with another screen.
struct PairingCode: View {
    let code: String

    var body: some View {
        Text(code.count == 6 ? "\(code.prefix(3)) \(code.suffix(3))" : code)
            .font(.system(.largeTitle, design: .rounded, weight: .semibold))
            .monospacedDigit()
            .kerning(2)
            .textSelection(.enabled)
            .accessibilityLabel(code)
            .speechSpellsOutCharacters()
    }
}

/// Asks whether a device may control this Mac. Also shown over the window when
/// the Devices screen isn't open.
struct IncomingPairing: View {
    let incoming: DevicesModel.Incoming
    @Environment(DevicesModel.self) private var devices

    var body: some View {
        VStack(spacing: 14) {
            Text("“\(incoming.name)” wants to connect")
                .font(.headline)
            PairingCode(code: incoming.code)
            Text("Allow it only if it shows the same number. It will be able to see, start and answer agents on this Mac.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Button("Don’t Allow") { devices.answerIncoming(false) }
                    .buttonStyle(.bordered)
                Button("Allow") { devices.answerIncoming(true) }
                    .buttonStyle(.borderedProminent)
                    .tint(.carRed)
            }
            .controlSize(.large)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 380)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }
}

/// Follows pairing with a Mac from this device.
struct PairingSheet: View {
    @Environment(DevicesModel.self) private var devices
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        #if os(macOS)
        page.frame(width: 400)
        #else
        ScrollView { page }
            .scrollBounceBehavior(.basedOnSize)
            .defaultScrollAnchor(.center, for: .alignment)
            .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium])
        #endif
    }

    private var page: some View {
        VStack(spacing: 18) {
            switch devices.pairing {
            case .connecting(let name):
                ProgressView()
                Text("Connecting to \(name)…").font(.headline)
                Text("Keep Redcar open on that Mac.").foregroundStyle(.secondary)
            case .compare(let name, let code):
                Text("Does \(name) show this number?").font(.headline)
                PairingCode(code: code)
                Text("If it shows another number, something else is answering. Cancel and try again.")
                    .foregroundStyle(.secondary)
            case .waitingForMac(let name):
                ProgressView()
                Text("Now choose Allow on \(name)").font(.headline)
                Text("Redcar on that Mac is asking whether to let this device connect.").foregroundStyle(.secondary)
            case .alreadyConnected(let name):
                Image(systemName: "checkmark.circle").font(.largeTitle).foregroundStyle(Color.signalGreen)
                Text("\(name) is already connected").font(.headline)
                Text("You don’t need to pair with it again.").foregroundStyle(.secondary)
            case .failed(let reason):
                Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(.red)
                Text("Pairing didn’t work").font(.headline)
                Text(reason).foregroundStyle(.secondary)
            case nil:
                EmptyView()
            }
            HStack(spacing: 12) {
                switch devices.pairing {
                case .compare:
                    Button("Cancel", role: .cancel) { devices.cancelPairing() }.buttonStyle(.bordered).tint(.primary)
                    Button("They Match") { devices.confirmCode() }
                        .buttonStyle(.borderedProminent)
                        .tint(.carRed)
                        .keyboardShortcut(.defaultAction)
                case .failed, .alreadyConnected:
                    Button("Close") { close() }.buttonStyle(.bordered).tint(.primary).keyboardShortcut(.defaultAction)
                default:
                    Button("Cancel", role: .cancel) { devices.cancelPairing() }.buttonStyle(.bordered).tint(.primary)
                }
            }
            .controlSize(.large)
            .padding(.top, 6)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(28)
        .frame(maxWidth: .infinity)
        .interactiveDismissDisabled()
    }

    private func close() {
        devices.cancelPairing()
        devices.pairing = nil
    }
}
