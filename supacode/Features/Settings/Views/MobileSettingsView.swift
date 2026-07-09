// Ported from Muxy (https://github.com/muxy-app/muxy), MIT License, Copyright (c) 2026 Muxy.
import AppKit
import CoreImage.CIFilterBuiltins
import Network
import SwiftUI

/// Settings pane for the Muxy-protocol mobile remote server: enable
/// toggle, port, pairing QR, and the approved-devices list. Reads the
/// app-target singletons directly (`MobileServerService`,
/// `ApprovedDevicesStore`); it deliberately does not go through
/// `SettingsFeature`, whose target cannot see those types.
struct MobileSettingsView: View {
  private let service = MobileServerService.shared
  private let devices = ApprovedDevicesStore.shared

  @State private var portText = ""
  @State private var portValidationError: String?
  @State private var showFreePortConfirmation = false
  @State private var deviceToRevoke: ApprovedDevice?
  @State private var didCopyPairingLink = false
  @State private var pairingHosts: [MobilePairingHost] = []
  @State private var selectedNetwork: MobilePairingNetwork = .local

  private var enabledBinding: Binding<Bool> {
    Binding(
      get: { service.isEnabled },
      set: { newValue in
        if newValue, !commitPort() { return }
        service.setEnabled(newValue)
      }
    )
  }

  var body: some View {
    Form {
      serverSection
      if service.isEnabled, let host = selectedHost, let uri = pairingURI(for: host) {
        pairingSection(host: host, uri: uri)
      }
      devicesSection
    }
    .formStyle(.grouped)
    .padding(.top, -20)
    .padding(.leading, -8)
    .padding(.trailing, -6)
    .navigationTitle("Mobile")
    .onAppear {
      portText = String(service.port)
      refreshPairingHosts()
    }
    .task {
      // NWPathMonitor is an AsyncSequence; iterating starts it and
      // task cancellation (view disappearing) stops it. Keeps the
      // pairing hosts fresh when interfaces (e.g. Tailscale) change.
      for await _ in NWPathMonitor() {
        refreshPairingHosts()
      }
    }
    .onChange(of: service.port) { _, newValue in
      let text = String(newValue)
      if portText != text { portText = text }
    }
    .onChange(of: service.isEnabled) { _, _ in
      refreshPairingHosts()
    }
    .alert(
      "Free port \(String(service.port))?",
      isPresented: $showFreePortConfirmation
    ) {
      Button("Free Port", role: .destructive) {
        service.freePort()
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("This will terminate any process currently listening on port \(String(service.port)).")
    }
    .alert(
      "Revoke \(deviceToRevoke?.name ?? "device")?",
      isPresented: Binding(
        get: { deviceToRevoke != nil },
        set: { if !$0 { deviceToRevoke = nil } }
      ),
      presenting: deviceToRevoke
    ) { device in
      Button("Revoke", role: .destructive) {
        devices.revoke(deviceID: device.id)
      }
      Button("Cancel", role: .cancel) {}
    } message: { _ in
      Text("The device will be disconnected immediately and must request approval again to reconnect.")
    }
  }

  // MARK: - Server section.

  private var serverSection: some View {
    Section {
      Toggle(isOn: enabledBinding) {
        Text("Allow mobile device connections")
        Text("Starts a WebSocket server the Muxy mobile app connects to.")
      }
      .help("Start or stop the mobile remote server.")

      LabeledContent {
        HStack(spacing: 6) {
          if service.port != MobileServerService.defaultPort {
            Button {
              service.port = MobileServerService.defaultPort
              portText = String(MobileServerService.defaultPort)
              portValidationError = nil
            } label: {
              Image(systemName: "arrow.uturn.backward")
                .accessibilityLabel("Revert to the default port")
            }
            .buttonStyle(.borderless)
            .help("Revert to the default port (\(String(MobileServerService.defaultPort))).")
          }
          TextField(String(MobileServerService.defaultPort), text: $portText)
            .font(.body.monospaced())
            .multilineTextAlignment(.trailing)
            .frame(width: 80)
            .onChange(of: portText) { _, _ in
              guard portText != String(service.port) else { return }
              portValidationError = nil
              if service.isEnabled {
                service.setEnabled(false)
              }
            }
            .onSubmit { _ = commitPort() }
        }
      } label: {
        Text("Port")
        Text("Changing the port stops the server; re-enable it to listen on the new port.")
      }

      if let error = portValidationError ?? service.lastError {
        HStack(spacing: 6) {
          Text(error)
            .font(.subheadline)
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
          Spacer()
          if service.isPortInUse {
            Button("Free Port") {
              showFreePortConfirmation = true
            }
            .help("Terminate the process currently listening on port \(String(service.port)).")
          }
        }
      } else if service.isEnabled {
        Label {
          Text("Listening on port \(String(service.port))")
            .font(.subheadline)
            .foregroundStyle(.secondary)
        } icon: {
          Image(systemName: "circle.fill")
            .foregroundStyle(.green)
            .imageScale(.small)
        }
      }
    } footer: {
      Text(
        "Supacode listens on the configured port for the Muxy mobile app over your local network "
          + "or a private VPN such as Tailscale."
      )
    }
  }

  // MARK: - Pairing section.

  private func pairingSection(host: MobilePairingHost, uri: String) -> some View {
    Section {
      if pairingHosts.count > 1 {
        Picker("Network", selection: $selectedNetwork) {
          ForEach(pairingHosts, id: \.network) { option in
            Text(option.network.displayName).tag(option.network)
          }
        }
        .pickerStyle(.segmented)
        .help("Choose which network address the pairing link uses.")
      }

      HStack(alignment: .top, spacing: 14) {
        MobilePairingQRView(uriString: uri, size: 132)
        VStack(alignment: .leading, spacing: 6) {
          Text("Open the Muxy mobile app, tap Add device, and scan this code.")
            .fixedSize(horizontal: false, vertical: true)
          Text(host.host)
            .font(.body.monospaced())
            .textSelection(.enabled)
            .lineLimit(1)
            .truncationMode(.middle)
          Text("Port \(String(service.port))")
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        Spacer(minLength: 0)
      }

      HStack(spacing: 8) {
        Text(uri)
          .font(.caption.monospaced())
          .foregroundStyle(.secondary)
          .textSelection(.enabled)
          .lineLimit(1)
          .truncationMode(.middle)
          .frame(maxWidth: .infinity, alignment: .leading)
        Button {
          copyPairingLink(uri)
        } label: {
          Label(
            didCopyPairingLink ? "Copied" : "Copy",
            systemImage: didCopyPairingLink ? "checkmark" : "doc.on.doc"
          )
          .labelStyle(.titleAndIcon)
        }
        .buttonStyle(.borderless)
        .help("Copy the pairing link to the clipboard.")
      }
    } header: {
      Text("Pair Mobile Device")
    } footer: {
      Text(
        "Scan this with the Muxy mobile app to add this Mac. The QR carries no token — "
          + "first-time pairing still needs your approval."
      )
    }
  }

  // MARK: - Approved devices section.

  private var devicesSection: some View {
    Section {
      if devices.devices.isEmpty {
        Text("No devices approved yet.")
          .foregroundStyle(.secondary)
      } else {
        ForEach(devices.devices) { device in
          deviceRow(device)
        }
      }
    } header: {
      Text("Approved Devices")
    } footer: {
      Text("Revoking removes the device's access. It will need to request approval again to reconnect.")
    }
  }

  private func deviceRow(_ device: ApprovedDevice) -> some View {
    HStack {
      VStack(alignment: .leading, spacing: 2) {
        Text(device.name)
        Text(lastSeenText(device))
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }
      Spacer()
      Button("Revoke", role: .destructive) {
        deviceToRevoke = device
      }
      .help("Disconnect \(device.name) and remove its access.")
    }
  }

  private func lastSeenText(_ device: ApprovedDevice) -> String {
    let formatter = RelativeDateTimeFormatter()
    formatter.unitsStyle = .short
    if let seen = device.lastSeenAt {
      return "Last seen \(formatter.localizedString(for: seen, relativeTo: Date()))"
    }
    return "Approved \(formatter.localizedString(for: device.approvedAt, relativeTo: Date()))"
  }

  // MARK: - Helpers.

  private func commitPort() -> Bool {
    let trimmed = portText.trimmingCharacters(in: .whitespaces)
    guard let value = UInt16(trimmed), MobileServerService.isValid(port: value) else {
      portValidationError =
        "Enter a port between \(String(MobileServerService.minPort)) and \(String(MobileServerService.maxPort))."
      return false
    }
    portValidationError = nil
    service.port = value
    portText = String(value)
    return true
  }

  private var selectedHost: MobilePairingHost? {
    pairingHosts.first(where: { $0.network == selectedNetwork }) ?? pairingHosts.first
  }

  private func pairingURI(for host: MobilePairingHost) -> String? {
    MobilePairingService.pairingURIString(for: host, port: service.port)
  }

  private func refreshPairingHosts() {
    pairingHosts = MobilePairingService.availableHosts()
    if !pairingHosts.contains(where: { $0.network == selectedNetwork }) {
      selectedNetwork = pairingHosts.first?.network ?? .local
    }
  }

  private func copyPairingLink(_ uri: String) {
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(uri, forType: .string)
    didCopyPairingLink = true
    Task {
      try? await Task.sleep(for: .seconds(2))
      didCopyPairingLink = false
    }
  }
}

// MARK: - QR code rendering.

/// Renders the pairing URI as a QR code via CoreImage. The white
/// background is intentional (QR quiet zone), not a themed color.
private struct MobilePairingQRView: View {
  let uriString: String
  let size: CGFloat

  @State private var cachedImage: NSImage?
  @State private var cacheKey: String?

  var body: some View {
    Group {
      if let image = currentImage {
        Image(nsImage: image)
          .interpolation(.none)
          .resizable()
          .frame(width: size, height: size)
          .accessibilityLabel("Pairing QR code")
      } else {
        placeholder
      }
    }
    .background(Color.white)
    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 6, style: .continuous)
        .strokeBorder(.separator, lineWidth: 1)
    )
    .onAppear(perform: rebuildIfNeeded)
    .onChange(of: uriString) { _, _ in rebuildIfNeeded() }
    .onChange(of: size) { _, _ in rebuildIfNeeded() }
  }

  private var currentImage: NSImage? {
    cacheKey == Self.key(uriString: uriString, size: size) ? cachedImage : nil
  }

  private func rebuildIfNeeded() {
    let key = Self.key(uriString: uriString, size: size)
    guard cacheKey != key else { return }
    cachedImage = Self.makeQRImage(uriString: uriString, size: size)
    cacheKey = key
  }

  private static func key(uriString: String, size: CGFloat) -> String {
    "\(Int(size.rounded()))|\(uriString)"
  }

  private var placeholder: some View {
    ZStack {
      Color.white
      Image(systemName: "qrcode")
        .resizable()
        .scaledToFit()
        .padding(size * 0.2)
        .foregroundStyle(.tertiary)
        .accessibilityHidden(true)
    }
    .frame(width: size, height: size)
  }

  private static func makeQRImage(uriString: String, size: CGFloat) -> NSImage? {
    guard let data = uriString.data(using: .utf8) else { return nil }
    let filter = CIFilter.qrCodeGenerator()
    filter.message = data
    filter.correctionLevel = "M"

    guard let baseImage = filter.outputImage else { return nil }
    let extent = baseImage.extent
    guard extent.width > 0, extent.height > 0 else { return nil }

    let scale = max(1, size / extent.width)
    let scaled = baseImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))

    let context = CIContext(options: nil)
    guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }

    let pixelSize = NSSize(width: scaled.extent.width, height: scaled.extent.height)
    return NSImage(cgImage: cgImage, size: pixelSize)
  }
}
