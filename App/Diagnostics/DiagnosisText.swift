import OrcaCore

extension DiagnosisText {
  /// The line in the app's language, for the screen.
  var localized: String {
    switch self {
    case .healthy:
      String(localized: "diagnostics.analysis.healthy", defaultValue: "Connection is healthy.")
    case .noActionNeeded:
      String(localized: "diagnostics.analysis.noActionNeeded", defaultValue: "No action needed.")
    case .relayResumeRejected:
      String(localized: "diagnostics.analysis.relayResumeRejected", defaultValue: "Relay rejected the saved resume credential.")
    case .repairPhone:
      String(localized: "diagnostics.analysis.repairPhone", defaultValue: "Re-pair this phone.")
    case .relayCredentialRefusedNextStep:
      String(localized: "diagnostics.analysis.relayCredentialRefusedNextStep", defaultValue: "Connect once on the desktop's network to refresh Relay access, or re-pair.")
    case .relayUnavailable:
      String(localized: "diagnostics.analysis.relayUnavailable", defaultValue: "Relay service was temporarily unavailable.")
    case .keepOpenRetryAuto:
      String(localized: "diagnostics.analysis.keepOpenRetryAuto", defaultValue: "Keep Orca open; recovery should retry automatically.")
    case .relayDialBeforeCell:
      String(localized: "diagnostics.analysis.relayDialBeforeCell", defaultValue: "The Relay dial failed before the cell answered.")
    case .relayHostOfflineNextStep:
      String(localized: "diagnostics.analysis.relayHostOfflineNextStep", defaultValue: "Check the desktop is awake, Orca is running, and it is signed in to Orca Cloud.")
    case .relayUnreachableNextStep:
      String(localized: "diagnostics.analysis.relayUnreachableNextStep", defaultValue: "Check this phone’s network connection; Relay recovery retries automatically.")
    case .relayDialClosedNextStep:
      String(localized: "diagnostics.analysis.relayDialClosedNextStep", defaultValue: "Keep Orca open while Relay recovery retries.")
    case .suspendedDial:
      String(localized: "diagnostics.analysis.suspendedDial", defaultValue: "Connection deadline delivery was delayed; the app may have been suspended.")
    case .suspendedDialNextStep:
      String(localized: "diagnostics.analysis.suspendedDialNextStep", defaultValue: "Orca is re-dialing to check the connection. Keep the app open while it retries.")
    case .livenessTimeoutNextStep:
      String(localized: "diagnostics.analysis.livenessTimeoutNextStep", defaultValue: "Orca closed the stale session and started recovery.")
    case .relaySessionFailed:
      String(localized: "diagnostics.analysis.relaySessionFailed", defaultValue: "The active Relay session closed unexpectedly.")
    case .relaySessionFailedNextStep:
      String(localized: "diagnostics.analysis.relaySessionFailedNextStep", defaultValue: "Orca started Relay recovery; the event history includes the cell close reason.")
    case .authRejected:
      String(localized: "diagnostics.analysis.authRejected", defaultValue: "The desktop rejected this device during authentication.")
    case .authRejectedNextStep:
      String(localized: "diagnostics.analysis.authRejectedNextStep", defaultValue: "Confirm the device is still paired; pair it again if the rejection repeats.")
    case .tailscaleTimeout:
      String(localized: "diagnostics.analysis.tailscaleTimeout", defaultValue: "The saved Tailscale endpoint did not answer before the connection timeout.")
    case .directTimeout:
      String(localized: "diagnostics.analysis.directTimeout", defaultValue: "The saved direct endpoint did not answer before the connection timeout.")
    case .relayRecoveryInProgress:
      String(localized: "diagnostics.analysis.relayRecoveryInProgress", defaultValue: "Relay recovery is in progress; keep Orca open while it retries.")
    case .checkNetworkAndDesktop:
      String(localized: "diagnostics.analysis.checkNetworkAndDesktop", defaultValue: "Check the local/VPN network and confirm the desktop is awake.")
    case .handshakeTimeout:
      String(localized: "diagnostics.analysis.handshakeTimeout", defaultValue: "The endpoint opened, but the encrypted Orca handshake did not finish.")
    case .handshakeTimeoutNextStep:
      String(localized: "diagnostics.analysis.handshakeTimeoutNextStep", defaultValue: "Confirm the desktop is running a compatible Orca version and retry.")
    case .relayPending:
      String(localized: "diagnostics.analysis.relayPending", defaultValue: "Relay recovery is selected, but no more specific failure is recorded yet.")
    case .relayPendingNextStep:
      String(localized: "diagnostics.analysis.relayPendingNextStep", defaultValue: "Keep this page open while the next recovery event is recorded.")
    case .unknown:
      String(localized: "diagnostics.analysis.unknown", defaultValue: "No single failure cause can be determined from the recorded events.")
    case .unknownNextStep:
      String(localized: "diagnostics.analysis.unknownNextStep", defaultValue: "Run diagnostics and copy the report again after the next connection attempt.")
    case .relayHostOffline(let code):
      String(
        format: String(localized: "diagnostics.analysis.relayHostOffline", defaultValue: "Relay answered, but the desktop is not connected to it (close code %1$@, host offline)."),
        String(code))
    case .relayCredentialRefused(let code):
      String(
        format: String(localized: "diagnostics.analysis.relayCredentialRefused", defaultValue: "Relay refused this device’s relay credential (close code %1$@)."),
        String(code))
    case .relayUnreachable(let code):
      String(
        format: String(localized: "diagnostics.analysis.relayUnreachable", defaultValue: "The phone could not reach the Relay cell (transport close %1$@)."),
        String(code))
    case .relayDialClosedRetry(let code):
      String(
        format: String(localized: "diagnostics.analysis.relayDialClosedRetry", defaultValue: "Relay closed the dial with code %1$@; recovery will retry."),
        String(code))
    case .relayUnavailableRetry(let delay):
      String(
        format: String(localized: "diagnostics.analysis.relayUnavailableRetry", defaultValue: "Relay service was temporarily unavailable and asked Orca to retry in %1$@."),
        delay)
    case .healthyVia(let path):
      String(format: String(localized: "diagnostics.analysis.healthyViaPath", defaultValue: "Connection is healthy via %1$@."), path.localizedName)
    case .livenessTimeout(let relay):
      String(
        format: String(localized: "diagnostics.analysis.livenessTimeout", defaultValue: "%1$@ stopped answering authenticated health checks."),
        relay ? "Relay" : String(localized: "diagnostics.analysis.connectedHost", defaultValue: "The connected host"))
    case .beforeNetworkChange(let cause):
      String(
        format: String(localized: "diagnostics.analysis.beforeBoundary", defaultValue: "Before %1$@: %2$@"),
        String(localized: "diagnostics.analysis.boundaryNetworkChanged", defaultValue: "the last network change"), cause.localized)
    case .beforeResume(let cause):
      String(
        format: String(localized: "diagnostics.analysis.beforeBoundary", defaultValue: "Before %1$@: %2$@"),
        String(localized: "diagnostics.analysis.boundaryAppResumed", defaultValue: "the app last resumed"), cause.localized)
    case .relayOnlyUnusable:
      String(
        localized: "orcaios.diagnosis.relayOnlyUnusable",
        defaultValue: "Relay only is selected but no usable Relay credential remains.")
    case .relayOnlyNextStep:
      String(
        localized: "orcaios.diagnosis.relayOnlyNextStep",
        defaultValue: "Retry with Reconnect or choose Automatic in Edit computer to allow a direct connection.")
    }
  }
}

extension ConnectionLogEntry.Path {
  var localizedName: String {
    switch self {
    case .relay: "Relay"
    case .tailscale: String(localized: "diagnostics.analysis.pathTailscaleDirect", defaultValue: "Tailscale/direct")
    case .lan: String(localized: "diagnostics.analysis.pathLanDirect", defaultValue: "LAN/direct")
    }
  }
}
