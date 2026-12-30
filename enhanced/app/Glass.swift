import SwiftUI

extension Color {
  static let graphite = Color(white: 0.32)
  static func warning(_ scheme: ColorScheme) -> Color {
    scheme == .dark ? .orange : Color(red: 0.67, green: 0.30, blue: 0)
  }
}

struct WindowBackdrop: View {
  @Environment(\.accessibilityReduceTransparency) private var solid
  @Environment(\.colorScheme) private var scheme
  var body: some View {
    if solid {
      Color(nsColor: .windowBackgroundColor)
    } else {
      Blur().overlay(Color(white: scheme == .dark ? 0.13 : 0.965).opacity(0.86))
    }
  }
}

private struct Blur: NSViewRepresentable {
  func makeNSView(context: Context) -> NSVisualEffectView {
    let view = NSVisualEffectView()
    view.blendingMode = .behindWindow
    view.material = .underWindowBackground
    view.state = .active
    return view
  }
  func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

private struct PanelMaterial: ViewModifier {
  let reading: Bool
  @Environment(\.accessibilityReduceTransparency) private var solid
  @Environment(\.colorScheme) private var scheme
  @ViewBuilder func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: reading ? 15 : 22, style: .continuous)
    if solid {
      content.background(Color(nsColor: .textBackgroundColor), in: shape)
    } else if reading {
      content.background((scheme == .dark ? Color.black : Color.white).opacity(0.38), in: shape)
        .overlay(shape.strokeBorder(.primary.opacity(0.08)).allowsHitTesting(false))
    } else if #available(macOS 26, *) {
      content.background {
        shape.fill(.clear).glassEffect(
          .clear.tint((scheme == .dark ? Color.black : Color.white).opacity(0.22)), in: shape)
      }
    } else {
      content.background(.regularMaterial, in: shape)
    }
  }
}

extension View {
  func panelMaterial(reading: Bool = false) -> some View {
    modifier(PanelMaterial(reading: reading))
  }
  func glassButton(prominent: Bool = false, accent: Color? = nil) -> some View {
    buttonStyle(GlassButton(prominent: prominent, accent: accent))
  }
}

private struct GlassButton: ButtonStyle {
  let prominent: Bool
  let accent: Color?
  @Environment(\.isEnabled) private var enabled
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceTransparency) private var solid

  func makeBody(configuration: Configuration) -> some View {
    let dark = scheme == .dark
    let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
    let ink = prominent ? (accent != nil || !dark ? Color.white : .black) : .primary
    let fill = prominent ? (accent ?? Color(white: dark ? 0.94 : 0.17))
      : Color(white: dark ? 0.29 : 0.99).opacity(solid ? 1 : 0.78)
    return configuration.label
      .font(.system(size: 14, weight: .semibold)).foregroundStyle(ink)
      .padding(.horizontal, 15).frame(minHeight: 36)
      .background {
        if #available(macOS 26, *), !solid {
          shape.fill(fill).glassEffect(.regular.interactive(), in: shape)
        } else {
          shape.fill(fill)
        }
      }
      .overlay(shape.strokeBorder(Color.primary.opacity(prominent ? 0.08 : 0.18)))
      .contentShape(shape)
      .opacity(enabled ? (configuration.isPressed ? 0.74 : 1) : 0.45)
  }
}

struct Surface: ViewModifier {
  let radius: CGFloat
  let idle: Bool
  let meeting: Bool
  let variant: String
  @Environment(\.accessibilityReduceTransparency) private var solid
  @Namespace private var space
  @ViewBuilder func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    if #available(macOS 26, *), !solid {
      // Soften only the system backdrop. The meter and text stay at full opacity.
      content.clipShape(shape).background {
        GlassEffectContainer(spacing: 10) {
          shape.fill(idle ? Color.gray.opacity(0.56) : Color.clear)
            .glassEffect(meeting ? .regular : .clear.tint(.black.opacity(0.08)), in: shape)
            .glassEffectID("surface", in: space)
            .id(variant)
        }
        .opacity(meeting || idle ? 1 : 0.64)
      }
    } else {
      content.background(
        meeting
          ? Color(nsColor: .windowBackgroundColor)
          : (idle ? Color.gray : Color.black).opacity(solid ? 1 : 0.84),
        in: shape
      ).clipShape(shape)
    }
  }
}

struct MeetingEditor: View {
  @ObservedObject var r: Recorder
  @State private var stored = [String]()
  @State private var previous = [URL]()
  private func refresh() {
    stored = r.library.items.filter { $0.hasPrefix("회의/") }
    let dirs = try? FileManager.default.contentsOfDirectory(
      at: r.library.meetings, includingPropertiesForKeys: nil)
    previous = (dirs ?? []).filter {
      FileManager.default.fileExists(atPath: $0.appending(path: "이번 회의 맥락.txt").path)
    }.sorted { $0.path > $1.path }
  }
  private func use(_ url: URL) {
    do {
      let text = try FileContext(url: url).content()
      r.draft += (r.draft.isEmpty ? "" : "\n") + text
    } catch { r.message = error.localizedDescription }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("이번 회의 맥락").font(.title3.bold())
        Spacer()
        Menu("저장해 둔 맥락") {
          ForEach(stored, id: \.self) { name in
            Button(URL(fileURLWithPath: name).deletingPathExtension().lastPathComponent) {
              use(r.library.context.appending(path: name))
            }
          }
          Divider()
          ForEach(previous, id: \.self) { dir in
            Button(dir.lastPathComponent) { use(dir.appending(path: "이번 회의 맥락.txt")) }
          }
          if stored.isEmpty && previous.isEmpty { Text("저장된 맥락 없음") }
        }.menuStyle(.borderedButton).controlSize(.large).fixedSize()
      }
      Text("안건이나 참석자 이름을 붙여넣으세요.")
        .foregroundStyle(.secondary)
      TextEditor(text: $r.draft).scrollContentBackground(.hidden)
        .font(.system(size: 15)).lineSpacing(5).padding(14).panelMaterial(reading: true)
      HStack {
        Button("회의 맥락으로 저장") {
          r.saveContext()
          refresh()
        }.glassButton().disabled(r.draft.isEmpty)
        Spacer()
        if r.isLong {
          Button("다음 발화부터 적용") {
            r.updateContext()
            refresh()
          }
          .glassButton(prominent: true).disabled(r.phase != .meeting && r.phase != .paused)
        } else {
          StartMeeting(r: r)
        }
      }
    }.padding(20).panelMaterial().onAppear(perform: refresh)
      .onChange(of: r.tab) { if r.tab == .context { refresh() } }
      .onChange(of: r.editor) { if r.editor == .meeting { refresh() } }
  }
}
