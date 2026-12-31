import SwiftUI

struct StartMeeting: View {
  @ObservedObject var r: Recorder
  var body: some View {
    Button {
      if r.isLong { r.expanded = true } else { r.request(true) }
    } label: {
      Label(r.isLong ? "회의 패널 보기" : "회의 시작", systemImage: "mic.fill")
        .font(.system(size: 17, weight: .bold)).frame(minWidth: 136, minHeight: 48)
    }.glassButton(prominent: true)
      .disabled(!r.isLong && (r.phase != .idle || r.micBlocked))
  }
}

struct Home: View {
  @ObservedObject var r: Recorder
  @ObservedObject var keys: ShortcutController
  @Environment(\.colorScheme) private var scheme
  @State private var recent = [URL]()

  private var missing: [String] {
    [
      r.micBlocked ? "마이크" : nil, keys.needsAccess ? "입력 모니터링" : nil,
      r.pasteBlocked ? "자동 입력" : nil,
    ].compactMap { $0 }
  }

  private func label(_ folder: URL) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd HH-mm-ss-SSS"
    guard let date = formatter.date(from: folder.lastPathComponent) else {
      return folder.lastPathComponent
    }
    return date.formatted(
      .dateTime.year().month().day().hour().minute().locale(Locale(identifier: "ko_KR")))
  }

  var body: some View {
    VStack(spacing: 16) {
      if !missing.isEmpty || keys.warning != nil || keys.windowWarning != nil {
        HStack {
          Label(
            missing.isEmpty ? "단축키 설정을 확인하세요." : missing.joined(separator: " · ") + " 권한이 필요합니다",
            systemImage: "exclamationmark.triangle.fill"
          ).foregroundStyle(Color.warning(scheme)).fontWeight(.semibold)
          Spacer()
          Button(missing.isEmpty ? "단축키 설정" : "권한 확인") { r.tab = .settings }.glassButton()
        }.padding(.horizontal, 18).padding(.vertical, 10).panelMaterial(reading: true)
      }
      VStack(spacing: 16) {
        Image(systemName: "waveform").font(.system(size: 36, weight: .medium))
          .foregroundStyle(.secondary)
        Text("SayMore Enhanced").font(.title.bold())
        HStack(spacing: 12) {
          StartMeeting(r: r)
          Button(r.draft.isEmpty ? "이번 회의 맥락" : "회의 맥락 편집") {
            r.editor = .meeting
            r.tab = .context
          }.glassButton()
        }
      }.padding(.vertical, 24).frame(maxWidth: .infinity).panelMaterial()
      VStack(alignment: .leading, spacing: 8) {
        HStack {
          Text("최근 회의").font(.title3.bold())
          Spacer()
          Button("전체 보기") { NSWorkspace.shared.open(r.library.meetings) }.glassButton()
        }
        if recent.isEmpty {
          Text("회의가 끝나면 여기에 전사록이 표시됩니다.").foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
          ScrollView {
            VStack(spacing: 0) {
              ForEach(recent, id: \.self) { folder in
                HStack {
                  Button {
                    NSWorkspace.shared.open(folder.appending(path: "전사록.txt"))
                  } label: {
                    Label(label(folder), systemImage: "doc.text")
                      .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                  }.buttonStyle(.plain).help("전사록 열기")
                  Button {
                    NSWorkspace.shared.open(folder)
                  } label: {
                    Image(systemName: "folder").frame(width: 34, height: 30).contentShape(Rectangle())
                  }.buttonStyle(.plain).help("녹음 폴더 열기")
                }.padding(.vertical, 6).padding(.horizontal, 4)
                if folder != recent.last { Divider() }
              }
            }
          }
        }
      }.padding(20).panelMaterial()
    }.onAppear { recent = r.library.recentMeetings() }
      .onChange(of: r.tab) { if r.tab == .home { recent = r.library.recentMeetings() } }
      .onChange(of: r.phase) { if r.phase == .idle { recent = r.library.recentMeetings() } }
  }
}
