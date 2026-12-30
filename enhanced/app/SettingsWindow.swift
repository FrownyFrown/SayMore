import AppKit
import SwiftUI

private struct Tabs: View {
  @ObservedObject var r: Recorder
  @Namespace private var selection
  @Environment(\.accessibilityReduceTransparency) private var solid
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  var body: some View {
    if #available(macOS 26, *), !solid {
      GlassEffectContainer(spacing: 4) {
        HStack(spacing: 0) {
          ForEach(MainTab.allCases, id: \.self) { i in
            Button {
              withAnimation(reduceMotion ? nil : .spring(duration: 0.32)) { r.tab = i }
            } label: {
              let label = Label(
                i == .settings && !r.recovery.isEmpty ? "설정 · 복구" : i.title, systemImage: i.icon
              )
              .labelStyle(.titleAndIcon).font(.system(size: 14, weight: .semibold))
              .padding(.horizontal, 16).frame(height: 36).contentShape(Capsule())
              if r.tab == i {
                label.bold().foregroundStyle(.white)
                  .background(Color.graphite, in: Capsule()).glassEffect(
                    .regular.tint(.graphite.opacity(0.78)).interactive(), in: .capsule
                  )
                  .glassEffectID("tab", in: selection)
              } else {
                label
              }
            }.buttonStyle(.plain).accessibilityAddTraits(r.tab == i ? .isSelected : [])
          }
        }.padding(3)
      }
    } else {
      Picker("화면", selection: $r.tab) {
        ForEach(MainTab.allCases, id: \.self) { Text($0.title).tag($0) }
      }.pickerStyle(.segmented).labelsHidden()
    }
  }
}

final class SettingsWindow: NSWindow, NSToolbarDelegate {
  private static let tabs = NSToolbarItem.Identifier("tabs")
  private let recorder: Recorder

  init(_ r: Recorder, keys: ShortcutController) {
    recorder = r
    super.init(
      contentRect: NSRect(x: 0, y: 0, width: 860, height: 646),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered, defer: false)
    title = "SayMore Enhanced"
    titleVisibility = .hidden
    titlebarAppearsTransparent = true
    isReleasedWhenClosed = false
    isOpaque = false
    backgroundColor = .clear
    toolbarStyle = .unified
    let bar = NSToolbar(identifier: "main")
    bar.displayMode = .iconOnly
    bar.delegate = self
    toolbar = bar
    minSize = NSSize(width: 820, height: 620)
    let backdrop = NSHostingView(rootView: WindowBackdrop().ignoresSafeArea())
    backdrop.sizingOptions = []
    let container = NSView(frame: contentView!.bounds)
    contentView = container
    backdrop.frame = container.bounds
    backdrop.autoresizingMask = [.width, .height]
    container.addSubview(backdrop)
    let host = NSHostingView(
      rootView: SettingsView(r: r, keys: keys).environment(\.appearsActive, true))
    host.sizingOptions = []
    host.safeAreaRegions = []
    host.translatesAutoresizingMaskIntoConstraints = false
    container.addSubview(host)
    let guide = contentLayoutGuide as! NSLayoutGuide
    NSLayoutConstraint.activate([
      host.topAnchor.constraint(equalTo: guide.topAnchor),
      host.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
      host.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
      host.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
    ])
    center()
  }

  func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
    [.flexibleSpace, Self.tabs, .flexibleSpace]
  }
  func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
    toolbarAllowedItemIdentifiers(toolbar)
  }
  func toolbar(
    _ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
    willBeInsertedIntoToolbar flag: Bool
  ) -> NSToolbarItem? {
    let item = NSToolbarItem(itemIdentifier: id)
    item.autovalidates = false
    switch id {
    case Self.tabs:
      item.label = "화면"
      item.view = NSHostingView(rootView: Tabs(r: recorder).tint(.graphite).fixedSize())
    default: return nil
    }
    return item
  }
}
