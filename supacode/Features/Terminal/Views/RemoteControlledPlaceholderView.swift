import SwiftUI

/// Overlay shown over a terminal pane that a paired remote (Muxy) device has
/// taken over. The phone drives the PTY size and input while owned; this view
/// hides the Mac's terminal and offers a "Take Over" action to reclaim it.
struct RemoteControlledPlaceholderView: View {
  let deviceName: String
  let onTakeOver: () -> Void

  var body: some View {
    VStack(spacing: 16) {
      Image(systemName: "iphone.gen3")
        .font(.largeTitle)
        .imageScale(.large)
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
      VStack(spacing: 6) {
        Text("Controlled by \(deviceName)")
          .font(.headline)
        Text("This terminal is being used on \(deviceName). Take over to resume it on this Mac.")
          .font(.body)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
          .frame(maxWidth: 360)
      }
      Button("Take Over", action: onTakeOver)
        .buttonStyle(.borderedProminent)
        .keyboardShortcut(.return, modifiers: .command)
        .help("Reclaim this terminal on the Mac (⌘↩)")
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(.background)
    .accessibilityElement(children: .combine)
    .accessibilityLabel("Controlled by \(deviceName)")
    .accessibilityHint("Take over to resume this terminal on the Mac")
  }
}
