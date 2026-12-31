import AppKit
import Combine
import SwiftUI

struct Bars: View {
  let meter: Meter
  var body: some View {
    TimelineView(.animation(minimumInterval: 0.02)) { _ in
      let heights = meter.heights()
      HStack(spacing: 2) {
        ForEach(heights.indices, id: \.self) { n in
          Capsule().frame(width: 2, height: heights[n])
        }
      }
      .frame(width: 38, height: 24)
      .foregroundStyle(.white)
      .shadow(color: .black.opacity(0.78), radius: 1, y: 0.5)
      .shadow(color: .black.opacity(0.38), radius: 2)
    }
  }
}

private struct Processing: View {
  let label: String
  @State private var start = Date()
  var body: some View {
    TimelineView(.animation(minimumInterval: 1 / 30)) { clock in
      let seconds = max(0, clock.date.timeIntervalSince(start))
      let values = [0.0, 0.8, 0.9, 0.95, 0.97, 0.98, 0.982, 0.984, 0.986, 0.988, 0.99]
      let i = min(Int(seconds), 9)
      let fill = values[i] + (values[i + 1] - values[i]) * min(1, seconds - Double(i))
      ZStack {
        Color.white.opacity(0.14).frame(width: 92 * fill, height: 34).frame(
          width: 92, alignment: .leading)
        Text(label).font(.system(size: 14, weight: .medium)).foregroundStyle(.white.opacity(0.85))
          .overlay {
            LinearGradient(
              colors: [.clear, .white, .clear], startPoint: .leading, endPoint: .trailing
            )
            .offset(x: seconds.truncatingRemainder(dividingBy: 1.2) * 120 - 60)
            .mask(Text(label).font(.system(size: 14, weight: .medium)))
          }
      }
    }
  }
}

struct MeetingTranscript: View, Equatable {
  let text, partial: String
  let preview: Bool
  @State private var follow = true

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.text == rhs.text && lhs.partial == rhs.partial && lhs.preview == rhs.preview
  }

  struct Position: Equatable {
    let offset, height, bottom: CGFloat
  }

  var body: some View {
    ScrollViewReader { scroll in
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          if text.isEmpty && partial.isEmpty {
            Text(preview ? "말을 시작하면 여기에 미리보기가 표시됩니다." : "말이 끝나면 여기에 기록됩니다.")
              .foregroundStyle(.secondary)
          }
          if !text.isEmpty {
            Text(verbatim: text.hasSuffix("\n") ? String(text.dropLast()) : text)
              .foregroundStyle(.primary)
          }
          if !partial.isEmpty {
            Text(verbatim: partial).foregroundStyle(.secondary)
              .padding(.top, text.isEmpty ? 0 : 5)
          }
          Color.clear.frame(height: 1).id("end")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .lineSpacing(5).textSelection(.enabled)
      }
      .defaultScrollAnchor(.bottom, for: .initialOffset)
      .onScrollGeometryChange(for: Position.self) { g in
        Position(
          offset: g.contentOffset.y, height: g.contentSize.height,
          bottom: g.contentSize.height - g.visibleRect.maxY)
      } action: { old, new in
        if new.bottom <= 2 {
          follow = true
        } else if new.offset < old.offset && new.height >= old.height {
          follow = false
        }
      }
      .onChange(of: [text, partial]) {
        if follow { scroll.scrollTo("end", anchor: .bottom) }
      }
    }
  }
}

struct Pill: View {
  @ObservedObject var r: Recorder
  var hover: Bool { r.hover }
  @State private var shine = false
  var open: Bool { r.isLong && r.expanded }
  var size: CGSize {
    if open { return CGSize(width: 448, height: 304) }
    let width: CGFloat
    switch r.phase {
    case .idle:
      if r.shortcutArmed { return CGSize(width: 128, height: 36) }
      if r.notice != nil { return CGSize(width: 338, height: 36) }
      return hover ? CGSize(width: 70, height: 34) : CGSize(width: 40, height: 6)
    case .permission: return CGSize(width: 54, height: 12)
    case .short: width = 70
    case .finishing: width = r.isLong ? 216 : 92
    default: width = 216
    }
    return CGSize(width: width, height: 34)
  }
  var bars: Bars { Bars(meter: r.meter) }
  var indicator: some View {
    HStack(spacing: 10) {
      Circle().fill(r.phase == .meeting ? Color.red : .orange).frame(width: 8, height: 8)
      Text("회의").font(.callout.bold())
      Text(String(format: "%02d:%02d", r.seconds / 60, r.seconds % 60)).monospacedDigit()
      bars
      Image(systemName: open ? "chevron.down" : "chevron.up").font(.caption.bold())
    }
  }
  var meeting: some View {
    VStack(spacing: 12) {
      Button {
        r.expanded.toggle()
      } label: {
        indicator
      }
      if open {
        if r.phase == .paused, let issue = r.notice {
          HStack {
            Text(r.message).lineLimit(1)
            if issue == .microphone {
              Button("마이크 설정") { Access.microphone.open() }.glassButton()
            }
          }
        }
        MeetingTranscript(text: r.transcript, partial: r.partial, preview: r.prefs.previewEnabled)
          .equatable().padding(12).panelMaterial(reading: true)
        HStack {
          Text(r.phase == .paused ? "일시정지" : r.phase == .meeting ? "녹음 중" : "전사 마무리 중…")
            .foregroundStyle(.secondary).font(.caption)
          Spacer()
          if r.phase == .paused || r.phase == .meeting {
            Button("맥락") { r.showMeetingContext?() }.glassButton()
            Button(r.phase == .paused ? "이어서" : "일시정지") {
              if r.phase == .paused { r.request(true) } else { r.stop(pause: true) }
            }.glassButton()
            Button("종료") { r.stop() }.glassButton(prominent: true, accent: Color(red: 0.77, green: 0.12, blue: 0.15))
          }
        }
      }
    }.padding(open ? 18 : 0).foregroundStyle(.primary)
  }
  var idle: Bool { r.phase == .idle && !hover && !r.shortcutArmed && r.notice == nil }
  private func notification(_ issue: RecordingNotice) -> some View {
    HStack(spacing: 10) {
      Text(issue.label).font(.callout.bold())
      if issue.result {
        Button("결과 보기") {
          r.editor = .dictionary
          r.showDetails?(.context)
        }.underline()
      }
      if issue == .shortcut {
        Button("설정") { Access.shortcut.open() }.underline()
      } else if issue == .microphone || issue == .paste {
        Button("설정") { (issue == .microphone ? Access.microphone : .paste).open() }.underline()
      } else if !issue.result {
        Button("자세히") { r.showDetails?(.settings) }.underline()
      }
      Button {
        r.notice = nil
      } label: {
        Image(systemName: "xmark")
      }.help("닫기")
    }.frame(maxWidth: .infinity, maxHeight: .infinity).background(.black.opacity(0.72))
  }

  var body: some View {
    ZStack {
      if r.isLong {
        meeting
      } else if r.phase == .permission {
        Circle().fill(.white.opacity(0.3)).frame(width: 27, height: 27).blur(radius: 7)
          .offset(x: shine ? 32 : -32)
          .onAppear { withAnimation(.easeInOut(duration: 0.5).repeatForever()) { shine = true } }
          .onDisappear { shine = false }
      } else if r.phase == .finishing {
        Processing(label: r.polishing ? "정돈 중" : "인식 중").shadow(color: .black.opacity(0.8), radius: 1.4, y: 1)
      } else if r.phase == .short {
        if r.handsFree {
          Button {
            r.stop()
          } label: {
            bars.frame(width: 70, height: 34).contentShape(Capsule())
          }.help("클릭해 받아쓰기 완료 · 취소는 메뉴 막대에서")
        } else {
          bars
        }
      } else if r.shortcutArmed {
        Label("입력 대기", systemImage: "keyboard").font(.system(size: 14, weight: .semibold))
          .frame(maxWidth: .infinity, maxHeight: .infinity).background(.black.opacity(0.72))
      } else if let issue = r.notice {
        notification(issue)
      } else if hover {
        Button {
          r.startDictation()
        } label: {
          bars
        }
        .help("클릭해 시작")
      }
    }
    .environment(\.appearsActive, true)
    .buttonStyle(.plain).foregroundStyle(r.isLong ? Color.primary : Color.white)
    .frame(width: size.width, height: size.height)
    .modifier(
      Surface(
        radius: open ? 24 : size.height / 2, idle: idle, meeting: r.isLong,
        variant: "\(size.width)-\(size.height)")
    )
    .overlay(
      RoundedRectangle(cornerRadius: open ? 24 : size.height / 2).strokeBorder(
        .white.opacity(idle ? 0 : 0.32))
    )
    .shadow(color: .black.opacity(0.24), radius: 3, y: 1)

    .animation(.spring(response: 0.23, dampingFraction: 0.84), value: size)
    .frame(width: 750, height: 492, alignment: .bottom).padding(.bottom, 8)
  }
}

struct ContextEditor: View {
  @ObservedObject var r: Recorder
  @State private var files: [String] = []
  @State private var selected = "키워드.txt"
  @State private var draft = ""
  @State private var original = ""
  @State private var name = ""
  @State private var group = "인물"
  private func title(_ path: String) -> String {
    if path == "키워드.txt" { return "키워드" }
    return (path as NSString).deletingPathExtension.replacingOccurrences(of: "/", with: " · ")
  }
  private func load(_ path: String) {
    do {
      files = r.library.items
      draft = try r.library.read(path)
      original = draft
      selected = path
    } catch { r.message = error.localizedDescription }
  }
  private func add() {
    let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !clean.isEmpty, !clean.hasPrefix("."), !clean.contains("/"), !clean.contains(":") else {
      r.message = "파일 이름을 확인하세요."
      return
    }
    let path = group + "/" + clean + ".md"
    do {
      try Data().write(to: r.library.context.appending(path: path), options: .withoutOverwriting)
      name = ""
      r.prefs.selected.insert(path)
      load(path)
    } catch { r.message = error.localizedDescription }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      NavigationSplitView {
        VStack(alignment: .leading, spacing: 12) {
          Label("맥락 문서", systemImage: "folder").font(.headline)
          ScrollView {
            ForEach(files, id: \.self) { item in
              HStack {
                Toggle(
                  "",
                  isOn: Binding(
                    get: {
                      item == "키워드.txt" ? r.prefs.keywords : r.prefs.selected.contains(item)
                    },
                    set: { enabled in
                      if item == "키워드.txt" {
                        r.prefs.keywords = enabled
                      } else if enabled {
                        r.prefs.selected.insert(item)
                      } else {
                        r.prefs.selected.remove(item)
                      }
                    })
                ).labelsHidden().toggleStyle(.checkbox)
                Button {
                  load(item)
                } label: {
                  Text(title(item)).lineLimit(1)
                    .truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(draft != original)
              }.padding(6).background(
                item == selected ? Color.primary.opacity(0.13) : .clear,
                in: RoundedRectangle(cornerRadius: 7))
            }
          }
          Text("선택한 문서를 다음 녹음에 씁니다. 키워드는 받아쓰기에 항상 포함됩니다.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          Picker("", selection: $group) {
            Text("인물").tag("인물")
            Text("회의").tag("회의")
          }.labelsHidden().pickerStyle(.segmented).controlSize(.large)
          HStack {
            TextField("새 문서 이름", text: $name).textFieldStyle(.plain).padding(7).panelMaterial(
              reading: true)
            Button {
              add()
            } label: {
              Image(systemName: "plus")
            }.glassButton().help("문서 추가").disabled(draft != original || name.isEmpty)
          }
        }.padding(14).frame(minWidth: 212)
          .toolbar(removing: .sidebarToggle).navigationSplitViewColumnWidth(
            min: 212, ideal: 230, max: 270)
      } detail: {
        VStack(alignment: .leading, spacing: 12) {
          Label(title(selected), systemImage: "doc.text").font(.title3.bold()).lineLimit(1)
          TextEditor(text: $draft).scrollContentBackground(.hidden)
            .font(.body).lineSpacing(5).padding(14).panelMaterial(reading: true)
          HStack {
            Text("이름과 주요 용어를 적어 두세요.").font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button("다시 읽기") { load(selected) }.glassButton()
            Button("저장") {
              do {
                guard try r.library.save(draft, to: selected, replacing: original) else {
                  r.message = "편집하는 동안 파일이 바뀌어 저장하지 않았습니다. 쓴 내용을 복사한 뒤 다시 읽기를 누르세요."
                  return
                }
                original = draft
                r.message = "저장했습니다."
              } catch { r.message = error.localizedDescription }
            }.glassButton(prominent: true).disabled(draft == original)
          }
        }.padding(18).panelMaterial().padding(.leading, 10)
      }.navigationSplitViewStyle(.balanced)
    }.onAppear {
      files = r.library.items
      if draft == original { load(selected) }
    }.onChange(of: r.editor) {
      guard r.editor == .defaults else { return }
      files = r.library.items
      if draft == original { load(selected) }
    }.onChange(of: r.tab) {
      guard r.tab == .context else { return }
      files = r.library.items
      if draft == original { load(selected) }
    }
  }
}

struct DictionaryEditor: View {
  @ObservedObject var r: Recorder
  @State private var from = ""
  @State private var to = ""
  @State private var edit = ""
  @State private var word = ""
  @State private var words = [String]()
  @State private var hints = ""

  static let cannotMove = "이 단어는 버튼으로 옮길 수 없습니다. 기본 맥락의 키워드 문서에서 순서를 바꾸세요."

  private func show(_ text: String) {
    var seen = Set<String>()
    words = terms(in: text).filter { seen.insert($0).inserted }
    let sent = cloudTerms(text)
    let skipped = words.count - sent.first.count - sent.library.count
    hints = "ElevenLabs 우선 단어 \(sent.first.count)개, 추가 단어 \(sent.library.count)개"
      + (skipped > 0 ? ", 보내지 않는 단어 \(skipped)개" : "")
  }
  private func reload() {
    do { show(try r.library.read("키워드.txt")) } catch { r.message = error.localizedDescription }
  }
  // 다른 곳에서 고친 내용을 덮지 않도록 쓰기 직전에 다시 읽는다.
  private func change(_ edit: (String) -> String) -> Bool {
    do {
      let old = try r.library.read("키워드.txt")
      let new = edit(old)
      if new != old {
        try new.write(
          to: r.library.context.appending(path: "키워드.txt"), atomically: true, encoding: .utf8)
      }
      show(new)
      r.message = ""
      return new != old
    } catch {
      r.message = error.localizedDescription
      return false
    }
  }
  private func add() {
    if change({ adding(word, to: $0) }) {
      word = ""
    } else if r.message.isEmpty {
      r.message = terms(in: word).isEmpty
        ? "문장이나 긴 표현은 추가할 수 없습니다. 5어절, 36자 이내의 단어로 입력하세요." : "이미 있는 단어입니다."
    }
  }

  private var wordList: some View {
    VStack(alignment: .leading, spacing: 12) {
      Label("단어", systemImage: "textformat").font(.title3.bold())
      HStack {
        TextField("이름이나 용어", text: $word).textFieldStyle(.plain).padding(9)
          .panelMaterial(reading: true).onSubmit(add)
        Button("추가", action: add).glassButton(prominent: true)
          .disabled(word.allSatisfy(\.isWhitespace))
      }
      // List는 순서를 바꾼 뒤 스크롤이 밀려 첫 줄이 잘린다.
      ScrollView {
        LazyVStack(spacing: 0) {
          ForEach(words, id: \.self) { item in
            HStack {
              Text(item).lineLimit(1).help(item)
              Spacer()
              Button("맨 위로") {
                if !change({ movingToTop(item, in: $0) }), r.message.isEmpty {
                  r.message = Self.cannotMove
                }
              }.disabled(item == words.first)
              Button("삭제") { _ = change { removing(item, from: $0) } }
            }.glassButton().padding(.vertical, 4).padding(.horizontal, 8)
            Divider().padding(.leading, 8)
          }
        }
      }.frame(maxWidth: .infinity).overlay {
        if words.isEmpty {
          Text("자주 쓰는 이름이나 용어를 추가하세요.").foregroundStyle(.secondary)
        }
      }.panelMaterial(reading: true)
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
      Text(hints).font(.caption).foregroundStyle(.secondary)
    }
  }

  private var ruleList: some View {
    VStack(alignment: .leading, spacing: 12) {
      Label("바꿔 쓰기", systemImage: "character.book.closed").font(.title3.bold())
      HStack {
        TextField("들리는 말", text: $from).textFieldStyle(.plain).padding(9).panelMaterial(
          reading: true)
        Image(systemName: "arrow.right")
        TextField("쓸 표기", text: $to).textFieldStyle(.plain).padding(9).panelMaterial(reading: true)
        Button("추가 · 변경") {
          r.prefs.rules[from] = to
          from = ""
          to = ""
        }.glassButton(prominent: true).disabled(from.isEmpty || to.isEmpty)
      }
      List(r.prefs.rules.keys.sorted(), id: \.self) { key in
        HStack {
          Text(key)
          Image(systemName: "arrow.right")
          Text(r.prefs.rules[key] ?? "")
          Spacer()
          Button("수정") {
            from = key
            to = r.prefs.rules[key] ?? ""
          }
          Button("삭제") { r.prefs.rules[key] = nil }
        }.glassButton().listRowBackground(Color.clear)
      }.listStyle(.plain).scrollContentBackground(.hidden).panelMaterial(reading: true)
      Text("인식이 끝난 글에서 들리는 말을 쓸 표기로 바꿉니다.").font(.caption).foregroundStyle(.secondary)
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Label("마지막 받아쓰기", systemImage: "waveform").font(.title3.bold())
      TextField("잘못 들은 단어를 고치면 사전 등록을 제안합니다.", text: $edit, axis: .vertical)
        .lineLimit(2...4).lineSpacing(4).textFieldStyle(.plain).padding(14).panelMaterial(
          reading: true)
      HStack {
        if let (a, b) = correction(r.last, edit) {
          Button("‘\(a)’ → ‘\(b)’ 사전에 추가") { r.prefs.rules[a] = b }.glassButton()
        }
        Spacer()
        if r.lastPolished {
          Button("원문으로 되돌리기") { r.revertLastToRaw() }.glassButton()
          Button("원문 복사") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(r.lastRaw, forType: .string)
          }.glassButton()
        }
        Button("복사") {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(edit, forType: .string)
        }.glassButton().disabled(edit.isEmpty)
      }
      Divider()
      HStack(alignment: .top, spacing: 20) {
        wordList
        ruleList
      }
    }.padding(20).panelMaterial().onAppear {
      edit = r.last
      reload()
    }.onChange(of: r.last) { edit = r.last }
      .onChange(of: r.editor) { if r.editor == .dictionary { reload() } }
      .onChange(of: r.tab) { if r.tab == .context { reload() } }
  }
}

struct SettingsView: View {
  @ObservedObject var r: Recorder
  @ObservedObject var keys: ShortcutController

  @Environment(\.colorScheme) private var scheme
  @State private var cloudKey = ""
  @State private var polishKey = ""
  @State private var discarding = false

  // 저장이 끝났는지는 cloudStatus가 알린다.
  private func saveKey() {
    let entered = cloudKey
    _ = r.saveCloudKey(entered) {
      if cloudKey == entered { cloudKey = "" }  // 실패하면 다시 저장할 수 있게 남긴다
    }
  }
  private func savePolishKey() {
    let entered = polishKey
    _ = r.savePolishKey(entered) {
      if polishKey == entered { polishKey = "" }
    }
  }
  private var discardDetail: String {
    guard let take = r.oldestFailed else { return "" }
    let korean = Locale(identifier: "ko_KR")
    let time = take.at.formatted(.dateTime.month().day().hour().minute().locale(korean))
    let length = Duration.seconds(max(1, take.seconds)).formatted(
      .units(allowed: [.minutes, .seconds], width: .wide).locale(korean))
    // 확인 창은 단어 중간에서도 줄을 바꾸므로 한 줄을 짧게 둔다.
    return "\(time), \(length) 녹음\n버리면 되돌릴 수 없습니다."
  }

  private func permission(_ name: String, _ access: Access, _ state: PermissionState) -> some View {
    let icon = state == .allowed ? "checkmark.circle.fill"
      : state == .denied ? "xmark.circle.fill" : "exclamationmark.triangle.fill"
    let color: Color = switch state {
    case .needed: .warning(scheme)
    case .allowed: scheme == .dark ? .green : Color(red: 0, green: 0.42, blue: 0.19)
    case .denied: scheme == .dark ? Color(red: 1, green: 0.42, blue: 0.42) : Color(red: 0.76, green: 0.1, blue: 0.1)
    }
    return HStack(spacing: 16) {
      Text(name).fontWeight(.medium)
      Spacer()
      Label(state.title, systemImage: icon).foregroundStyle(color).fontWeight(.semibold)
        .frame(width: 110, alignment: .leading)
      ZStack {
        if state == .needed { Button("설정 열기") { access.open() }.glassButton() }
      }.frame(width: 100)
    }.frame(minHeight: 36)
  }

  private func shortcut(window: Bool) -> some View {
    let key = window ? keys.windowKey : keys.current
    let active = keys.capturing && keys.capturingWindow == window
    let warning = window ? keys.windowWarning : keys.warning
    let error = window ? keys.windowError : keys.error
    return VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 12) {
        Text(window ? "앱 열기" : "받아쓰기").fontWeight(.semibold)
        Spacer()
        if !active, let warning, !window && keys.needsAccess {
          Label(warning, systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(Color.warning(scheme)).fontWeight(.semibold)
        }
        Button {
          if active { keys.cancel() } else { keys.begin(window: window) }
        } label: {
          Label(active ? (keys.preview.isEmpty ? "키를 누르세요…" : keys.preview) : key.label,
                systemImage: active ? "record.circle" : "keyboard")
            .frame(minWidth: 172).lineLimit(2)
        }.glassButton(prominent: active, accent: active ? .red : nil)
        Button("기본값으로") {
          if window { keys.applyWindow(.windowDefault) } else { keys.apply(.standard) }
        }.glassButton()
      }.disabled(r.phase != .idle || (keys.capturing && !active))
      if !active, let issue = !error.isEmpty ? error : (!window && keys.needsAccess ? nil : warning) {
        Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(Color.warning(scheme))
      } else if active {
        Text(window ? "수식키 하나와 글자 또는 기능키를 누르세요. Esc로 취소합니다."
                    : "수식키만 누르고 떼거나 F1~F20 또는 일반 조합을 누르세요. Esc로 취소합니다.")
      } else if !window && keys.sharedLegacy {
        Text("macOS도 ⌃⌥Space를 사용합니다. 동작이 겹치면 다른 조합을 선택하세요.").foregroundStyle(Color.warning(scheme))
      } else {
        Text(window ? "창을 앞으로 가져오고, 이미 앞에 있으면 닫습니다."
             : key.isChord && key.modifiers.nonzeroBitCount == 1
             ? "이 키만 눌렀다 떼면 녹음을 시작하거나 마칩니다."
             : "짧게 누르면 연속 녹음, 0.6초 이상 누르면 손을 뗄 때까지 녹음합니다.")
          .foregroundStyle(.secondary)
      }
    }
  }

  private func group(_ title: String, _ icon: String, @ViewBuilder content: () -> some View)
    -> some View
  {
    VStack(alignment: .leading, spacing: 12) {
      Label(title, systemImage: icon).font(.system(size: 16, weight: .bold))
      content()
    }.padding(18).frame(maxWidth: .infinity, alignment: .leading).panelMaterial()
  }

  private var preferences: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        group("단축키", "keyboard") {
          shortcut(window: false)
          Divider()
          shortcut(window: true)
        }
        group("권한", "lock") {
          VStack(spacing: 6) {
            permission("마이크", .microphone, r.microphoneAccess)
            Divider()
            permission("입력 모니터링", .shortcut, r.listening ? .allowed : .needed)
            Divider()
            permission("자동 입력 · 손쉬운 사용", .paste, r.pasteBlocked ? .needed : .allowed)
          }
          if r.micBlocked {
            Text("시스템 설정 → 개인정보 보호 및 보안 → 마이크에서 허용하세요.").foregroundStyle(.secondary)
          }
        }
        group("받아쓰기 엔진", "text.bubble") {
          Picker("받아쓰기 엔진", selection: $r.prefs.useCloud) {
            Text("ElevenLabs").tag(true)
            Text("로컬").tag(false)
          }.labelsHidden().pickerStyle(.segmented).controlSize(.large).fixedSize()
          HStack {
            SecureField(r.hasCloudKey ? "저장됨 · 바꾸려면 새 키 입력" : "ElevenLabs API 키", text: $cloudKey)
              .textFieldStyle(.plain).padding(9).panelMaterial(reading: true).onSubmit(saveKey)
            Button("저장", action: saveKey).glassButton(prominent: true)
              .disabled(cloudKey.allSatisfy(\.isWhitespace))
            Button("삭제") {
              r.deleteCloudKey()
              r.message = ""
            }.glassButton().disabled(!r.hasCloudKey)
          }
          HStack {
            Text(r.cloudStatus).foregroundStyle(.secondary)
            Spacer()
            if r.prefs.useCloud {
              Button("다시 연결") { r.reconnectCloud() }.glassButton()
            }
          }
          Text("ElevenLabs를 쓰면 음성과 단어 목록이 미국 서버로 전송되고 보관됩니다. 민감한 내용은 로컬을 선택하세요. 무료 계정은 보관을 끌 수 없으며, 학습 사용은 ElevenLabs 계정 설정에서 거부할 수 있습니다.")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        group("문장 정돈", "sparkles") {
          Toggle("받아쓴 글 정돈", isOn: $r.prefs.polish)
          HStack {
            SecureField(r.hasPolishKey ? "저장됨 · 바꾸려면 새 키 입력" : "Gemini API 키", text: $polishKey)
              .textFieldStyle(.plain).padding(9).panelMaterial(reading: true).onSubmit(savePolishKey)
            Button("저장", action: savePolishKey).glassButton(prominent: true)
              .disabled(polishKey.allSatisfy(\.isWhitespace))
            Button("삭제") {
              r.deletePolishKey()
              r.message = ""
            }.glassButton().disabled(!r.hasPolishKey)
          }
          HStack {
            Text(r.polishStatus).foregroundStyle(.secondary)
            Spacer()
            if r.prefs.polish {
              Button("다시 연결") { r.reconnectPolish() }.glassButton()
            }
          }
          Text("켜면 받아쓴 글과 사전 단어가 Google Gemini로 전송됩니다. 무료 등급은 보낸 글이 Google의 제품 개선에 쓰이거나 사람이 볼 수 있으니 민감한 내용은 끄고 사용하세요.")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        group("녹음", "waveform") {
          Toggle("항상 내장 마이크 사용", isOn: $r.prefs.useBuiltInMic)
          Toggle("시작·종료 효과음", isOn: $r.prefs.sounds)
          Toggle("실시간 미리보기 (말하는 동안 2초마다 글자 표시, 배터리를 더 씀)", isOn: $r.prefs.previewEnabled)
            .fixedSize(horizontal: false, vertical: true)
          if !r.soundError.isEmpty { Text(r.soundError) }
        }
        DisclosureGroup(r.recovery.isEmpty ? "고급 설정" : "고급 설정 · 복구할 녹음 \(r.recovery.count)개") {
          VStack(spacing: 14) {
            group("받아쓰기 진단", "waveform") {
              Toggle("진단용 최근 받아쓰기 녹음 저장", isOn: $r.prefs.diagnosticsEnabled)
              Text("최근 10개의 원본·변환 음성, 발화 구간, 맥락과 인식 결과를 이 Mac에만 저장합니다. 끄면 즉시 삭제됩니다.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            group("음성 인식", "cpu") {
              HStack {
                Picker("모델 로드", selection: $r.prefs.always) {
                  Text("쓸 때만").tag(false)
                  Text("항상 켜두기").tag(true)
                }.pickerStyle(.segmented).fixedSize()
                Spacer()
                Stepper("유휴 \(r.prefs.minutes)분 후 해제", value: $r.prefs.minutes, in: 1...240)
                  .disabled(r.prefs.always)
              }
              HStack {
                Text(r.status).foregroundStyle(.secondary)
                Spacer()
                Button("모델 다시 준비") { r.prepare() }.glassButton().disabled(r.phase != .idle)
              }
              Text("목소리 학습은 일반 받아쓰기 정확도가 낮아져 제공을 보류했습니다.")
                .font(.callout).foregroundStyle(.secondary)
            }
            group("미완 녹음 복구", "clock.arrow.circlepath") {
              if r.recovery.isEmpty {
                Text("복구할 녹음이 없습니다.").foregroundStyle(.secondary)
              }
              ForEach(r.recovery, id: \.self) { url in
                Button("복구 · " + url.lastPathComponent) { r.recover(url) }
                  .glassButton().disabled(r.phase != .idle)
              }
            }
          }.padding(.top, 10)
        }.padding(16).panelMaterial()
      }.padding(4)
    }
  }

  private var editors: some View {
    VStack(spacing: 12) {
      Picker("편집할 항목", selection: $r.editor) {
        ForEach(Editor.allCases, id: \.self) { Text($0.rawValue).tag($0) }
      }.labelsHidden().pickerStyle(.segmented).controlSize(.large).fixedSize()
      ZStack {
        MeetingEditor(r: r).tabVisible(r.editor == .meeting)
        ContextEditor(r: r).tabVisible(r.editor == .defaults)
        DictionaryEditor(r: r).tabVisible(r.editor == .dictionary)
      }
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if let f = r.progress {
        ProgressView("준비 중 \(Int(f*100))%", value: f)
      }
      if !r.message.isEmpty && (r.tab != .home || r.lastIssue != .microphone) {
        HStack {
          Text(r.message).textSelection(.enabled).lineLimit(2)
          Spacer()
          Button {
            r.message = ""
          } label: {
            Image(systemName: "xmark")
          }.buttonStyle(.plain)
            .help("닫기")
        }.padding(.horizontal, 8)
      }
      if r.canRetry {
        HStack {
          Text("인식하지 못한 받아쓰기가 있습니다. 결과는 마지막 받아쓰기에 표시됩니다.")
          Spacer()
          Button("버리기") { discarding = true }.glassButton().disabled(r.phase != .idle)
          Button("다시 인식") {
            r.editor = .dictionary
            r.tab = .context
            r.retryFailed()
          }.glassButton().disabled(r.phase != .idle)
        }.padding(.horizontal, 8)
          .alert("가장 오래된 녹음을 버릴까요?", isPresented: $discarding) {
            Button("버리기", role: .destructive) { r.discardFailed() }
            Button("취소", role: .cancel) {}
          } message: {
            Text(discardDetail)
          }
      }
      // Keep drafts and editor selection alive across tab changes.
      GeometryReader { area in
        ZStack {
          Home(r: r, keys: keys).tabVisible(r.tab == .home)
          editors.tabVisible(r.tab == .context)
          preferences.tabVisible(r.tab == .settings)
        }.frame(width: area.size.width, height: area.size.height)
      }
    }
    .padding(.horizontal, 18).padding(.top, 8).padding(.bottom, 18)
    .font(.system(size: 14))
    .tint(.graphite).accentColor(.graphite)
    .onChange(of: r.tab) { keys.cancel() }
    .onChange(of: r.phase) { if keys.capturing { keys.cancel() } }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) {
      _ in
      if keys.capturing { keys.cancel() }
    }
  }
}

extension View {
  fileprivate func tabVisible(_ visible: Bool) -> some View {
    opacity(visible ? 1 : 0).disabled(!visible).allowsHitTesting(visible).accessibilityHidden(
      !visible)
  }
}
