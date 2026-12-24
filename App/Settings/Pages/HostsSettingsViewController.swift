import OrcaCore
import UIKit

/// Settings › Hosts (app/host-settings.tsx): every paired computer with how it is connected, last connected first.
final class HostsSettingsViewController: SettingsPageViewController {
  private let model = AppModel.shared

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "diagnostics.useTroubleshootDiagnostics.hosts", defaultValue: "Hosts")
  }

  override func updateProperties() {
    super.updateProperties()
    let hosts = model.hosts.sorted { Self.lastConnected($0) > Self.lastConnected($1) }
    var list = Section(rows: [])
    if hosts.isEmpty {
      if !model.loaded {
        list.rows = [.spinner(String(localized: "common.loading", defaultValue: "Loading…"))]
      } else if model.credentialsUnavailable {
        list.rows = [
          .detail(
            .init(
              title: String(localized: "settings.notificationDisplayTest.loadFailed", defaultValue: "Could not load paired desktops."),
              accessory: .button(String(localized: "common.retry", defaultValue: "Retry"), enabled: true) { [model] in
                Task { await model.load() }
              }))
        ]
      } else {
        list.footer = String(localized: "app.terminalSettings.noComputers", defaultValue: "No computers paired yet.")
      }
    } else {
      list.rows = hosts.compactMap { host in
        guard let session = model.session(for: host.id) else { return nil }
        return .detail(
          .init(
            image: Self.glyph(session.machineKind).image(size: 18, strokeWidth: 2), title: session.name,
            subtitle: Self.statusLine(session), subtitleColor: HostConnectionPresentation(session).labelColor, accessory: .chevron,
            action: { [weak self] in
              self?.navigationController?.pushViewController(HostDetailsViewController(session: session), animated: true)
            }))
      }
    }
    sections = [
      list,
      Section(rows: [
        .button(title: String(localized: "home.computers.pairComputer", defaultValue: "Pair a computer")) { [weak self] in
          self?.present(UINavigationController(rootViewController: PairingViewController()), animated: true)
        }
      ]),
    ]
  }

  private static func lastConnected(_ host: PairedHost) -> Date {
    AppModel.shared.session(for: host.id)?.lastConnectedAt ?? host.lastConnectedAt ?? .distantPast
  }

  static func statusLine(_ session: HostSession) -> String {
    [HostConnectionPresentation(session).label, session.pathLabel].compactMap { $0 }.joined(separator: " · ")
  }

  static func glyph(_ kind: String?) -> Lucide {
    switch kind {
    case "laptop": .laptop
    case "server": .server
    default: .monitor
    }
  }
}

/// One paired computer: what it is, how it is reached, and connecting, editing or removing it.
final class HostDetailsViewController: SettingsPageViewController {
  private let session: HostSession

  init(session: HostSession) {
    self.session = session
    super.init()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func updateProperties() {
    super.updateProperties()
    title = session.name
    guard AppModel.shared.hosts.contains(where: { $0.id == session.host.id }) else {
      sections = [Section(footer: String(localized: "host.edit.computerRemoved", defaultValue: "This computer was removed."), rows: [])]
      return
    }
    let status = HostConnectionPresentation(session)
    let machine = Section(
      footer: status.detail,
      rows: [
        .detail(
          .init(
            image: HostsSettingsViewController.glyph(session.machineKind).image(size: 18, strokeWidth: 2),
            title: session.machineLine ?? HostEndpoint.display(session.host.endpoint),
            subtitle: HostsSettingsViewController.statusLine(session), subtitleColor: status.labelColor)),
        .value(
          icon: .edit3, title: String(localized: "hostScreen.hostListActionSheetActions.editComputer", defaultValue: "Edit computer"),
          navigates: true
        ) { [weak self] in
          guard let self else { return }
          navigationController?.pushViewController(EditHostViewController(session: session), animated: true)
        },
      ])

    var link: [Row] = []
    if session.connectionState == .authFailed {
      link.append(
        .button(title: String(localized: "components.desktopLinkPairing.repair", defaultValue: "Pair again")) { [weak self] in
          self?.present(UINavigationController(rootViewController: PairingViewController()), animated: true)
        })
    } else {
      link.append(.button(title: HostActions.connectTitle(session)) { [session] in HostActions.connect(session) })
    }
    if HostActions.isLive(session) {
      link.append(
        .value(
          icon: .powerOff, title: String(localized: "hostScreen.hostListActionSheetActions.disconnect", defaultValue: "Disconnect")
        ) { [session] in session.disconnect() })
    }
    link.append(
      .value(
        icon: .activity,
        title: String(localized: "hostScreen.hostListActionSheetActions.networkDiagnostics", defaultValue: "Network diagnostics"),
        navigates: true
      ) { [weak self] in
        guard let self else { return }
        navigationController?.pushViewController(NetworkDiagnosticsViewController(session: session), animated: true)
      })
    sections = [
      machine, Section(rows: link),
      Section(rows: [
        .button(title: String(localized: "host.edit.removeComputer", defaultValue: "Remove computer"), destructive: true) { [weak self] in
          guard let self else { return }
          HostActions.confirmRemove(session, from: self) { [weak self] in
            self?.navigationController?.popViewController(animated: true)
          }
        }
      ]),
    ]
  }
}
