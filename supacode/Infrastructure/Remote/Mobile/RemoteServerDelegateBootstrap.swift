import ComposableArchitecture
import Foundation

/// Factory for the app-side `MuxyRemoteServerDelegate`. Called by
/// `MobileServerService` for every server (re)launch; also performs the
/// one-time wiring of the remote-terminal singletons to the live app objects.
enum RemoteServerDelegateBootstrap {
  @MainActor
  static func make(
    server: MuxyRemoteServer,
    store: StoreOf<AppFeature>,
    terminalManager: WorktreeTerminalManager
  ) -> MuxyRemoteServerDelegate? {
    RemoteSurfaceLocator.manager = terminalManager
    RemoteTerminalStreamer.shared.server = server
    let delegate = SupacodeRemoteServerDelegate(store: store, terminalManager: terminalManager)
    delegate.server = server
    return delegate
  }
}
