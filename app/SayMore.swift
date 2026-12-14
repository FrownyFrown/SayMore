import AppKit
import SwiftUI
import AVFoundation
import Speech
import CoreAudio
import AudioToolbox
import ApplicationServices
import QuartzCore
import Darwin
import ServiceManagement

// UI·키 상태·세션 수명은 메인 액터, 오디오 변환은 AudioFeed의 잠금 안에서만 다룬다.
@MainActor
func logEvent(_ event: String, count: Int = 0, app: Bool = false) {
    let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/SayMore")
    do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("app.log")
        if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        try file.seekToEnd()
        let context = app ? " app=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "unknown")" : ""
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(event)\(context) chars=\(count)\n"
        try file.write(contentsOf: Data(line.utf8))
    } catch { /* 로그 실패 때문에 입력을 중단하지 않는다. 전사·오류 본문은 기록하지 않는다. */ }
}

struct InputDevice {
    let id: AudioDeviceID
    let uid: String
    let name: String

    static func all() -> [InputDevice] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        guard size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        let result = ids.withUnsafeMutableBytes { bytes -> OSStatus in
            guard let base = bytes.baseAddress else { return kAudioHardwareBadDeviceError }
            return AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, base)
        }
        guard result == noErr else { return [] }
        return ids.compactMap { id in
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
            var bytes: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &bytes) == noErr, bytes > 0,
                  let uid = string(id, kAudioDevicePropertyDeviceUID) else { return nil }
            return InputDevice(id: id, uid: uid, name: string(id, kAudioObjectPropertyName) ?? "마이크")
        }
    }
    static func string(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var a = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?; var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &value) == noErr else { return nil }
        // CoreAudio 명세상 caller가 반환된 CFObject를 release한다.
        return value?.takeRetainedValue() as String?
    }
    static var defaultID: AudioDeviceID {
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id: AudioDeviceID = 0; var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        _ = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &id)
        return id
    }
}

let modifierCodes: Set<UInt16> = [54, 55, 56, 60, 58, 61, 59, 62, 63, 57]
func keyName(_ code: UInt16) -> String {
    let names: [UInt16: String] = [54:"오른쪽 ⌘",55:"왼쪽 ⌘",56:"왼쪽 ⇧",60:"오른쪽 ⇧",58:"왼쪽 ⌥",61:"오른쪽 ⌥",59:"왼쪽 ⌃",62:"오른쪽 ⌃",63:"Fn 🌐",57:"Caps Lock",36:"Return",48:"Tab",49:"Space",51:"Delete",53:"Escape",123:"←",124:"→",125:"↓",126:"↑",122:"F1",120:"F2",99:"F3",118:"F4",96:"F5",97:"F6",98:"F7",100:"F8",101:"F9",109:"F10",103:"F11",111:"F12"]
    if let name = names[code] { return name }
    let letters: [UInt16: String] = [0:"A",1:"S",2:"D",3:"F",4:"H",5:"G",6:"Z",7:"X",8:"C",9:"V",11:"B",12:"Q",13:"W",14:"E",15:"R",16:"Y",17:"T",18:"1",19:"2",20:"3",21:"4",22:"6",23:"5",24:"=",25:"9",26:"7",27:"-",28:"8",29:"0",30:"]",31:"O",32:"U",33:"[",34:"I",35:"P",37:"L",38:"J",39:"'",40:"K",41:";",42:"\\",43:",",44:"/",45:"N",46:"M",47:".",50:"`"]
    return letters[code] ?? "키 \(code)"
}

@MainActor final class UIState: ObservableObject {
    @Published var devices: [InputDevice] = []
    @Published var microphoneUID = ""
    @Published var busy = false
    @Published var volatile = ""
    @Published var level: Double = 0
    @Published var hold = false
    @Published var elapsed = "0:00"
    @Published var permissions = [false, false, false]
    @Published var needsRestart = false
    var permissionCount: Int { permissions.enumerated().filter { $0.element && ($0.offset != 1 || !needsRestart) }.count }
    @Published var draftKey: UInt16 = 61
    @Published var draftThreshold = 1.0
    @Published var draftToggle = true
    @Published var capturing = true
}

struct AudioLevelBars: View {
    var level: Double
    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<6) { i in
                Capsule().fill(Color.red)
                    .frame(width: 3, height: 4 + CGFloat(level) * CGFloat([10,18,14,20,12,8][i]))
            }
        }.frame(height: 22).animation(.linear(duration: 0.08), value: level)
    }
}

struct PillView: View {
    @ObservedObject var state: UIState
    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 12) {
                AudioLevelBars(level: state.level)
                Text(state.hold ? "홀드" : "토글").font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 7).padding(.vertical, 3).background(state.hold ? Color.red : .blue).clipShape(RoundedRectangle(cornerRadius: 6))
                if !state.hold { Text(state.elapsed).font(.system(size: 12).monospacedDigit()) }
            }
            Text(state.volatile.isEmpty ? "듣고 있어요…" : state.volatile)
                .font(.system(size: 14)).foregroundStyle(state.volatile.isEmpty ? Color.gray : Color.white).lineLimit(8).truncationMode(.head).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.horizontal, 22).padding(.vertical, 10).frame(width: 560).frame(minHeight: 76)
            .background(Color.black).clipShape(RoundedRectangle(cornerRadius: 22)).foregroundStyle(.white)
    }
}
final class QuietPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

struct PermissionMenuView: View {
    @ObservedObject var state: UIState
    var enable: (Int) -> Void
    var restart: () -> Void
    var body: some View {
        VStack(spacing: 12) {
            ForEach(0..<3) { i in
                HStack(spacing: 10) {
                    Image(systemName: ["mic.fill", "option", "character.cursor.ibeam"][i]).foregroundStyle(.white)
                        .frame(width: 28, height: 28).background([Color.red, .purple, .blue][i])
                        .clipShape(RoundedRectangle(cornerRadius: 7))
                    Text(["마이크", "키 감지", "글자 넣기"][i])
                    Spacer()
                    if i == 1 && state.needsRestart {
                        Button("다시 시작", action: restart).buttonStyle(.borderedProminent).tint(.orange)
                    } else if state.permissions[i] { Text("허용됨").foregroundStyle(.green) }
                    else { Button("켜기") { enable(i) }.buttonStyle(.borderedProminent).tint(.blue) }
                }
            }
        }.font(.system(size: 12)).controlSize(.small).padding(14).frame(width: 260)
    }
}
struct AppSettingsView: View {
    @ObservedObject var state: UIState
    @ObservedObject var long: LongTranscription
    var toggleLong: () -> Void
    var enable: (Int) -> Void
    var restart: () -> Void
    var selectDevice: @MainActor @Sendable (String) -> Void
    var shortcuts: () -> Void
    var body: some View {
        VStack(spacing: 12) {
            PermissionMenuView(state: state, enable: enable, restart: restart)
            Divider()
            Picker("마이크", selection: Binding(get: { state.microphoneUID }, set: { selectDevice($0) })) {
                if !state.devices.contains(where: { $0.uid == state.microphoneUID }) {
                    Text(state.microphoneUID.isEmpty ? "사용 가능한 마이크 없음" : "선택한 마이크 연결 끊김")
                        .tag(state.microphoneUID)
                }
                ForEach(state.devices, id: \.uid) { device in
                    Text(device.name).tag(device.uid)
                }
            }.pickerStyle(.menu).disabled(state.busy || long.active)
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                Label("장기 전사", systemImage: "waveform").font(.headline)
                Button(action: toggleLong) {
                    Label(long.active ? "종료" : "전사 시작", systemImage: long.active ? "stop.fill" : "record.circle")
                        .frame(maxWidth: .infinity)
                }.tint(.red).buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(state.busy || long.stopping)
                Toggle("음성 파일도 저장", isOn: $long.saveAudio).toggleStyle(.checkbox)
                HStack(spacing: 8) {
                    Image(systemName: "folder").foregroundStyle(.secondary)
                    Text(long.folder.path).font(.caption).lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button { long.chooseFolder() } label: { Image(systemName: "folder.badge.gearshape") }
                        .help("폴더 바꾸기").disabled(long.active)
                    Button { long.openFolder() } label: { Image(systemName: "arrow.up.forward.app") }
                        .help("폴더 열기")
                }.buttonStyle(.borderless).controlSize(.small)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Divider()
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Button("단축키 설정…", action: shortcuts)
                    Text("오른쪽 ⌘ + ⌥ = 이 창").font(.caption).foregroundStyle(.secondary)
                    LoginToggle()
                }
                Spacer()
                Button("종료") { NSApp.terminate(nil) }
            }
        }.padding(20).frame(width: 300)
    }
}
struct PermissionHintView: View {
    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath))
                .resizable().frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 5) {
                Text("목록에서 SayMore 스위치를 켜 주세요").font(.system(size: 13))
                Text("목록에 없으면 + 누르고 응용 프로그램 > SayMore")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }.padding(16).background(.regularMaterial).clipShape(RoundedRectangle(cornerRadius: 14))
    }
}
struct KeySettingsView: View {
    @ObservedObject var state: UIState
    var save: () -> Void
    var body: some View {
        VStack(spacing: 18) {
            Text("단축키").font(.system(size: 17, weight: .semibold))
            Button { state.capturing = true } label: {
                Text(keyName(state.draftKey)).font(.system(size: 22, weight: .semibold)).frame(minWidth: 160, minHeight: 72)
                    .background(Color(NSColor.controlBackgroundColor)).clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(.blue, lineWidth: 2))
            }.buttonStyle(.plain)
            Text(state.capturing ? "바꾸려면 새 키를 누르세요" : "다시 바꾸려면 키캡을 누르세요").foregroundStyle(.blue).font(.system(size: 13))
            HStack { Text("길게 누름 기준"); Picker("", selection: $state.draftThreshold) {
                Text("0.5초").tag(0.5); Text("1초").tag(1.0); Text("1.5초").tag(1.5)
            }.pickerStyle(.segmented).labelsHidden().frame(width: 200) }
            HStack { Text("짧게 탭"); Spacer(); Picker("", selection: $state.draftToggle) {
                Text("토글").tag(true); Text("끔").tag(false)
            }.pickerStyle(.segmented).labelsHidden().frame(width: 200) }
            HStack {
                Button("기본값") { state.draftKey = 61; state.draftThreshold = 1; state.draftToggle = true; state.capturing = true }.frame(maxWidth: .infinity)
                Button("저장", action: save).buttonStyle(.borderedProminent).frame(maxWidth: .infinity)
            }
        }.padding(26).frame(width: 460)
    }
}

// AVAudioConverter의 동기 pull 콜백에 입력을 한 번만 공급한다.
// 버퍼는 convert가 반환되기 전까지만 접근하며, 상태는 잠금으로 보호한다.
private final class ConverterInput: @unchecked Sendable {
    private let buffer: AVAudioPCMBuffer
    private let lock = NSLock()
    private var supplied = false
    init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }
    func take(_ status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
        lock.lock(); defer { lock.unlock() }
        guard !supplied else { status.pointee = .noDataNow; return nil }
        supplied = true; status.pointee = .haveData; return buffer
    }
}

// 탭이 넘겨준 버퍼는 콜백 반환 뒤 재사용된다. 콜백 안에서 별도 출력 버퍼로 변환한다.
// finish도 같은 잠금을 취하므로 종료된 스트림에 오디오를 추가하지 않는다.
final class AudioFeed: @unchecked Sendable {
    private let lock = NSLock()
    private var closed = false
    private let converter: AVAudioConverter
    private let format: AVAudioFormat
    private let continuation: AsyncStream<AnalyzerInput>.Continuation
    private let meter: @Sendable (Double) -> Void
    private let failed: @Sendable () -> Void
    private var lastMeter = 0.0
    init?(source: AVAudioFormat, target: AVAudioFormat, continuation: AsyncStream<AnalyzerInput>.Continuation,
          meter: @escaping @Sendable (Double) -> Void, failed: @escaping @Sendable () -> Void) {
        guard let converter = AVAudioConverter(from: source, to: target) else { return nil }
        self.converter = converter; self.format = target; self.continuation = continuation; self.meter = meter; self.failed = failed
    }
    func receive(_ input: AVAudioPCMBuffer) {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastMeter > 0.05, let channels = input.floatChannelData, input.frameLength > 0 {
            lastMeter = now
            var sum: Float = 0
            for i in 0..<Int(input.frameLength) { let x = channels[0][i]; sum += x * x }
            meter(min(1, Double(sqrt(sum / Float(input.frameLength))) * 8))
        }
        let capacity = AVAudioFrameCount(ceil(Double(input.frameLength) * format.sampleRate / input.format.sampleRate)) + 64
        let pull = ConverterInput(input)
        while true {
            guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { fail(); return }
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, status in pull.take(status) }
            if error != nil || status == .error { fail(); return }
            if output.frameLength > 0 {
                if case .dropped = continuation.yield(AnalyzerInput(buffer: output)) { fail(); return }
            }
            if status != .haveData || output.frameLength == 0 { break }
        }
    }
    private func fail() { closed = true; continuation.finish(); failed() }
    func finish() {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { return }
        closed = true
        // 샘플레이트 변환기 내부의 마지막 샘플도 전달한다.
        while let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096) {
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, status in status.pointee = .endOfStream; return nil }
            if output.frameLength > 0 { continuation.yield(AnalyzerInput(buffer: output)) }
            if status != .haveData || output.frameLength == 0 { break }
        }
        continuation.finish()
    }
}

// 오디오 탭과 메인 액터 사이의 파일·일시정지·실패 상태는 모두 같은 잠금으로 보호한다.
// 분석기 재시작 사이에도 파일은 유지하며, 입력 샘플레이트 그대로 모노 AAC로 저장한다.
final class AudioFileSink: @unchecked Sendable {
    private let lock = NSLock()
    private var file: AVAudioFile?
    private var paused = false
    private var failed = false
    private var frames: AVAudioFramePosition = 0
    private var converter: AVAudioConverter?
    private let onFailure: @Sendable () -> Void

    init(url: URL, source: AVAudioFormat, onFailure: @escaping @Sendable () -> Void) throws {
        self.onFailure = onFailure
        guard !FileManager.default.fileExists(atPath: url.path) else { throw CocoaError(.fileWriteFileExists) }
        file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: source.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue
        ], commonFormat: source.commonFormat, interleaved: source.isInterleaved)
    }
    func setPaused(_ value: Bool) {
        lock.lock(); defer { lock.unlock() }
        paused = value
    }
    func receive(_ input: AVAudioPCMBuffer) {
        lock.lock(); defer { lock.unlock() }
        guard !paused, !failed, let file else { return }
        do {
            if input.format == file.processingFormat {
                try file.write(from: input); frames += AVAudioFramePosition(input.frameLength)
            } else {
                // 다른 입력 포맷으로 복구되더라도 기존 파일의 샘플레이트는 바꾸지 않는다.
                if converter?.inputFormat != input.format {
                    converter = AVAudioConverter(from: input.format, to: file.processingFormat)
                }
                guard let converter else { throw AppError.audioFormat }
                let capacity = AVAudioFrameCount(ceil(Double(input.frameLength) * file.processingFormat.sampleRate / input.format.sampleRate)) + 64
                let pull = ConverterInput(input)
                while true {
                    guard let output = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: capacity) else { throw AppError.audioFormat }
                    var error: NSError?
                    let status = converter.convert(to: output, error: &error) { @Sendable _, status in pull.take(status) }
                    guard error == nil, status != .error else { throw AppError.audioFormat }
                    if output.frameLength > 0 {
                        try file.write(from: output); frames += AVAudioFramePosition(output.frameLength)
                    }
                    if status != .haveData || output.frameLength == 0 { break }
                }
            }
        } catch {
            failed = true; self.file = nil; converter = nil; onFailure()
        }
    }
    func close() -> (saved: Bool, failed: Bool) {
        lock.lock(); defer { lock.unlock() }
        file = nil; converter = nil
        return (frames > 0 && !failed, failed)
    }
}

@MainActor struct PreparedSpeech {
    let transcriber: SpeechTranscriber
    let analyzer: SpeechAnalyzer
    let format: AVAudioFormat
}

@MainActor final class Recording {
    let id = UUID()
    let engine = AVAudioEngine()
    var analyzer: SpeechAnalyzer?
    var feed: AudioFeed?
    var continuation: AsyncStream<AnalyzerInput>.Continuation?
    var reader: Task<Void, Never>?
    var setup: Task<Void, Never>?
    var tapInstalled = false
    var stopRequested = false
    var cancelled = false
    var pending: [String] = []
    var previous: String = ""
    var gate = true
    var volatileCount = 0
    func stopAudio() {
        engine.stop()
        if tapInstalled { engine.inputNode.removeTap(onBus: 0); tapInstalled = false }
        feed?.finish(); continuation?.finish()
    }
}

func elapsedLabel(_ seconds: TimeInterval) -> String {
    let value = max(0, Int(seconds))
    if value >= 3600 { return String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60) }
    return String(format: "%d:%02d", value / 60, value % 60)
}

// 로그인 시 자동 실행. 시스템 설정 > 일반 > 로그인 항목에도 보인다
struct LoginToggle: View {
    @State private var on = SMAppService.mainApp.status == .enabled
    var body: some View {
        Toggle("로그인 시 실행", isOn: Binding(get: { on }, set: { v in
            do { if v { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
            catch { logEvent("login-item success=false") }
            on = SMAppService.mainApp.status == .enabled
        })).toggleStyle(.checkbox).font(.caption)
    }
}

struct LongPillView: View {
    @ObservedObject var controller: LongTranscription
    var body: some View {
        HStack(spacing: 8) { // 한 줄로 얇게
            if controller.active {
                HStack(spacing: 8) {
                    AudioLevelBars(level: controller.level)
                    if controller.saveFailed || controller.audioSaveFailed || controller.stopping {
                        Text(controller.saveFailed ? "저장 실패" : (controller.audioSaveFailed ? "음성 저장 실패" : "마무리 중"))
                    }
                    Text(controller.elapsed).monospacedDigit()
                    Spacer()
                    Group {
                        Button { controller.togglePause() } label: { Image(systemName: controller.paused ? "play.fill" : "pause.fill") }
                            .help(controller.paused ? "재개" : "일시정지")
                        Button { controller.stop() } label: { Image(systemName: "stop.fill") }.help("종료")
                    }.disabled(controller.stopping)
                }
            } else {
                HStack(spacing: 5) {
                    Text(controller.saveFailed ? "저장 실패" : "저장됨 · \(controller.fileURL?.lastPathComponent ?? "")")
                        .lineLimit(1).truncationMode(.middle)
                    if controller.audioSaved { Image(systemName: "waveform").font(.caption).help("음성 파일도 저장됨") }
                }
                HStack {
                    if controller.audioSaveFailed { Text("음성 저장 실패").foregroundStyle(.orange) }
                    Button { controller.revealFile() } label: { Image(systemName: "folder") }.help("폴더에서 보기").disabled(controller.fileURL == nil)
                    Button { controller.dismiss() } label: { Image(systemName: "xmark") }.help("닫기")
                }
            }
        }.font(.system(size: 12)).controlSize(.small).buttonStyle(.bordered)
            .padding(.horizontal, 12).frame(width: 320, height: 34).background(Color.black)
            .foregroundStyle(.white).clipShape(Capsule())
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { controller.openFile() }
    }
}

// 하나의 수명 관리 작업만 분석기를 정리한다. 확정 구절은 메모리에 모으지 않는다.
@MainActor final class LongTranscription: ObservableObject {
    @Published private(set) var active = false
    @Published private(set) var paused = false
    @Published private(set) var stopping = false
    @Published private(set) var saveFailed = false
    @Published var saveAudio = UserDefaults.standard.bool(forKey: "longSaveAudio") {
        didSet { UserDefaults.standard.set(saveAudio, forKey: "longSaveAudio") }
    }
    @Published private(set) var audioSaveFailed = false
    @Published private(set) var audioSaved = false
    @Published private(set) var level: Double = 0
    private var audioSink: AudioFileSink?
    private var sessionID = UUID()
    private var characters = 0
    private var restarts = 0, lastRestartChars = -1
    @Published private(set) var elapsed = "0:00"
    @Published private(set) var folder: URL
    @Published private(set) var fileURL: URL?
    var changed: (() -> Void)?
    private var file: FileHandle?
    private var run: Recording?
    private var signal: AsyncStream<Void>.Continuation?
    private(set) var task: Task<Void, Never>?
    private var panel: QuietPanel?
    private var timer: Timer?
    private var dismissTask: Task<Void, Never>?
    private var accumulated: TimeInterval = 0
    private var clockStart: TimeInterval?

    init() {
        folder = UserDefaults.standard.string(forKey: "longFolder").map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/SayMore", isDirectory: true)
        do { try ensureFolder() } catch { logEvent("long folder success=false") }
    }
    private func timestamp(_ format: String, at date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        return formatter.string(from: date)
    }
    private func ensureFolder() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    func chooseFolder() {
        guard !active else { return }
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true; picker.canChooseFiles = false
        picker.allowsMultipleSelection = false; picker.canCreateDirectories = true
        picker.directoryURL = folder
        guard picker.runModal() == .OK, let selected = picker.url else { return }
        folder = selected; UserDefaults.standard.set(selected.path, forKey: "longFolder")
        do { try ensureFolder() } catch { storageFailure() }
    }
    func openFolder() {
        do { try ensureFolder(); NSWorkspace.shared.open(folder) }
        catch { storageFailure() }
    }
    func openFile() {
        guard !active, let fileURL else { return }
        NSWorkspace.shared.open(fileURL)
    }
    func revealFile() {
        if let fileURL { NSWorkspace.shared.activateFileViewerSelecting([fileURL]) }
    }
    func dismiss() { panel?.orderOut(nil) }
    private func show() {
        if panel == nil {
            let pill = QuietPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            pill.level = .statusBar; pill.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            pill.ignoresMouseEvents = false; pill.hidesOnDeactivate = false
            pill.isOpaque = false; pill.backgroundColor = .clear; pill.hasShadow = false
            pill.contentView = NSHostingView(rootView: LongPillView(controller: self))
            panel = pill
        }
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let top = min(screen.visibleFrame.maxY, screen.frame.maxY - screen.safeAreaInsets.top) - 4
        panel?.setFrame(NSRect(x: screen.frame.midX - 160, y: top - 38, width: 320, height: 34), display: true)
        panel?.orderFrontRegardless()
    }
    private func storageFailure() {
        saveFailed = true; logEvent("long save success=false", count: characters)
        show()
        if active { stop() }
    }
    @discardableResult private func append(_ line: String) -> Bool {
        guard !saveFailed, let file else { return false }
        do {
            try file.write(contentsOf: Data(line.utf8))
            try file.synchronize()
            return true
        } catch { storageFailure(); return false }
    }
    func start(shortBusy: Bool) {
        guard !active, !shortBusy else { logEvent("long start blocked"); return }
        dismissTask?.cancel(); dismissTask = nil
        saveFailed = false; fileURL = nil; characters = 0; elapsed = "0:00"
        accumulated = 0; paused = false; stopping = false
        audioSaveFailed = false; audioSaved = false; level = 0
        restarts = 0; lastRestartChars = -1; sessionID = UUID()
        let recordAudio = saveAudio
        let now = Date()
        do {
            try ensureFolder()
            let url = folder.appendingPathComponent("SayMore \(timestamp("yyyy-MM-dd HH-mm-ss", at: now)).txt")
            // 같은 분의 기존 기록을 절대로 덮어쓰지 않는다.
            let descriptor = url.withUnsafeFileSystemRepresentation { path in
                guard let path else { return Int32(-1) }
                return Darwin.open(path, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
            }
            guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
            file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true); fileURL = url
        } catch { storageFailure(); return }
        guard append("시작: \(timestamp("yyyy-MM-dd HH:mm:ss", at: now))\n") else {
            try? file?.close(); file = nil; return
        }
        active = true; clockStart = ProcessInfo.processInfo.systemUptime
        show(); changed?(); logEvent("long start")
        let tick = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshClock() }
        }
        timer = tick; RunLoop.main.add(tick, forMode: .common)
        let uid = UserDefaults.standard.string(forKey: "microphoneUID")
        task = Task { await self.transcribe(uid: uid, recordAudio: recordAudio) }
    }
    private func refreshClock() {
        elapsed = elapsedLabel(accumulated + (clockStart.map { ProcessInfo.processInfo.systemUptime - $0 } ?? 0))
    }
    private func freezeClock() {
        if let clockStart { accumulated += ProcessInfo.processInfo.systemUptime - clockStart }
        clockStart = nil; refreshClock()
    }
    func togglePause() {
        guard active, !stopping else { return }
        if paused {
            guard append("재개: \(timestamp("yyyy-MM-dd HH:mm:ss"))\n") else { return }
            do {
                audioSink?.setPaused(false)
                if let run, run.tapInstalled { try run.engine.start() }
                paused = false; clockStart = ProcessInfo.processInfo.systemUptime
                logEvent("long resume")
            } catch { audioSink?.setPaused(true); logEvent("long audio resume success=false"); signal?.yield(()) }
        } else {
            paused = true; audioSink?.setPaused(true); level = 0; run?.engine.pause(); freezeClock(); logEvent("long pause")
        }
    }
    func stop() {
        guard active, !stopping else { return }
        stopping = true; audioSink?.setPaused(true); level = 0; freezeClock(); run?.stopAudio(); signal?.yield(())
        changed?(); logEvent("long stop")
    }
    private func audioFailure() {
        guard !audioSaveFailed else { return }
        audioSaveFailed = true; logEvent("long audio save success=false")
    }
    private func transcribe(uid: String?, recordAudio: Bool) async {
        let id = sessionID
        while !stopping {
            let current = Recording(); run = current
            let (events, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
            signal = continuation
            do {
                let ready = try await App.prepareSpeech()
                current.analyzer = ready.analyzer
                if !stopping {
                    let input = current.engine.inputNode
                    if let uid {
                        guard let device = InputDevice.all().first(where: { $0.uid == uid }), let unit = input.audioUnit else { throw AppError.device }
                        var id = device.id
                        guard AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, UInt32(MemoryLayout<AudioDeviceID>.size)) == noErr else { throw AppError.device }
                    }
                    let source = input.outputFormat(forBus: 0)
                    guard source.sampleRate > 0, source.channelCount > 0 else { throw AppError.device }
                    let (stream, audio) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingOldest(256))
                    current.continuation = audio
                    guard let feed = AudioFeed(source: source, target: ready.format, continuation: audio,
                        meter: { @Sendable [weak self, weak current] level in
                            Task { @MainActor in
                                guard let self, let current, self.run === current, !self.paused, !self.stopping else { return }
                                self.level = level
                            }
                        }, failed: { @Sendable in continuation.yield(()) }) else { throw AppError.audioFormat }
                    current.feed = feed
                    current.reader = Task {
                        do {
                            for try await result in ready.transcriber.results {
                                if result.isFinal {
                                    let phrase = String(result.text.characters)
                                    if self.append("[\(self.timestamp("HH:mm:ss"))] \(phrase)\n") { self.characters += phrase.count }
                                }
                            }
                        } catch {
                            if !self.stopping { logEvent("long results success=false") }
                        }
                        continuation.yield(())
                    }
                    try await ready.analyzer.start(inputSequence: stream)
                    if !stopping {
                        if recordAudio && audioSink == nil && !audioSaveFailed, let fileURL {
                            do {
                                audioSink = try AudioFileSink(url: fileURL.deletingPathExtension().appendingPathExtension("m4a"), source: source) { @Sendable [weak self] in
                                    Task { @MainActor in
                                        guard let self, self.sessionID == id else { return }
                                        self.audioFailure()
                                    }
                                }
                                audioSink?.setPaused(paused)
                            } catch { audioFailure() }
                        }
                        let sink = audioSink
                        input.installTap(onBus: 0, bufferSize: 1024, format: source) { @Sendable buffer, _ in
                            sink?.receive(buffer)
                            feed.receive(buffer)
                        }
                        current.tapInstalled = true; current.engine.prepare()
                        if !paused { try current.engine.start() }
                        // 정상 실행에서는 한 분석기를 유지하고, 종료·스트림 실패 때만 깨어난다.
                        for await _ in events { break }
                    }
                }
            } catch { logEvent("long setup success=false") }
            current.stopAudio()
            if let analyzer = current.analyzer {
                if stopping && current.reader != nil {
                    do { try await analyzer.finalizeAndFinishThroughEndOfInput() }
                    catch { logEvent("long finalize success=false"); await analyzer.cancelAndFinishNow() }
                } else { await analyzer.cancelAndFinishNow() }
            }
            await current.reader?.value
            continuation.finish(); signal = nil
            current.reader = nil; current.feed = nil; current.continuation = nil; current.analyzer = nil
            run = nil
            if !stopping {
                // ponytail: 연속 실패만 센다. 5번 연속 준비 실패(마이크 빠짐 등)면 저장하고 멈춘다
                restarts = characters == lastRestartChars ? restarts + 1 : 0; lastRestartChars = characters
                if restarts >= 5 { logEvent("long restart giveup", count: characters); stopping = true; continue }
                logEvent("long restart", count: characters)
                try? await Task.sleep(for: .seconds(restarts == 0 ? 1 : 3))
            }
        }
        if let result = audioSink?.close() {
            audioSaved = result.saved
            if result.failed { audioFailure() }
        }
        audioSink = nil; level = 0; freezeClock()
        do { try file?.synchronize(); try file?.close() }
        catch { storageFailure(); try? file?.close() }
        file = nil; timer?.invalidate(); timer = nil
        active = false; stopping = false; paused = false; task = nil
        changed?(); logEvent("long closed", count: characters)
        dismissTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            self?.dismiss()
        }
    }
}

@MainActor final class Inserter {
    // 구절 사이 띄어쓰기: 앞 끝과 뒤 처음이 둘 다 공백이 아니면 한 칸
    static func join(_ parts: [String]) -> String {
        parts.reduce(into: "") { acc, p in
            guard !p.isEmpty else { return }
            if let a = acc.last, let b = p.first, !a.isWhitespace, !b.isWhitespace { acc += " " }
            acc += p
        }
    }
    // 끝난 전사를 클립보드에 두고(복원하지 않는다) 커서에 Cmd+V.
    // AX kAXSelectedText 는 디스코드(Electron)에서 success 를 주고 실제로는 안 넣었다 — 쓰지 않는다
    func paste(_ text: String) async {
        let board = NSPasteboard.general
        board.clearContents()
        guard board.setString(text, forType: .string) else { logEvent("insert method=paste success=false", count: text.count, app: true); return }
        guard AXIsProcessTrusted(), NSWorkspace.shared.frontmostApplication?.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              let down = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: false) else {
            logEvent("insert method=clipboard-only", count: text.count, app: true); return
        }
        try? await Task.sleep(nanoseconds: 80_000_000) // 단축키를 막 뗀 직후 수정자 상태가 섞이지 않게
        down.flags = .maskCommand; up.flags = .maskCommand
        down.setIntegerValueField(.eventSourceUserData, value: 0x564F4943)
        up.setIntegerValueField(.eventSourceUserData, value: 0x564F4943)
        down.post(tap: .cghidEventTap); up.post(tap: .cghidEventTap)
        logEvent("insert method=paste success=true delivery=unverified", count: text.count, app: true)
    }
}

@MainActor final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let state = UIState()
    let inserter = Inserter()
    let long = LongTranscription()
    var shortStart: TimeInterval?
    var item: NSStatusItem!
    var panel: QuietPanel!
    var pillGeneration = 0
    var pillTransitioning = false
    var pillShown = false
    var permissionHint: QuietPanel?
    var waitingPermission: Int?
    var permissionItem: NSMenuItem?
    var permissionSeparator: NSMenuItem?
    var appSettingsPanel: NSPanel?
    var settingsWindow: NSWindow?
    var timer: Timer?
    var localMonitor: Any?
    var eventTap: CFMachPort?
    var tapSource: CFRunLoopSource?
    var warmup: Task<Void, Error>?
    var prepared: PreparedSpeech?
    var session: Recording?
    var recording = false
    var busy = false { didSet { state.busy = busy } }
    var status = "대기 중"
    var key: UInt16 = 61
    var settingsCombo = false
    var threshold = 1.0
    var toggle = true
    var pressed = false
    var pressTime = 0.0
    var recentTaps: [(press: Double, release: Double)] = []
    var pressCancelled = false
    var startedByPress = false
    var wasRecording = false
    var holdTimer: Timer?
    var otherKeys: Set<UInt16> = []
    var terminating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let defaults = UserDefaults.standard
        defaults.register(defaults: ["hotkey":61, "threshold":1.0, "toggle":true])
        key = UInt16(clamping: defaults.integer(forKey: "hotkey"))
        threshold = [0.5, 1.0, 1.5].contains(defaults.double(forKey: "threshold")) ? defaults.double(forKey: "threshold") : 1
        toggle = defaults.bool(forKey: "toggle")
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        panel = QuietPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar; panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.ignoresMouseEvents = true; panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
        panel.hidesOnDeactivate = false; panel.contentView = NSHostingView(rootView: PillView(state: state))
        long.changed = { [weak self] in self?.rebuildMenu() }
        refreshPermissions(); rebuildMenu(); installTap()
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self, self.settingsWindow?.isKeyWindow == true, self.state.capturing else { return event }
            if event.type == .keyDown || Self.modifierDown(event.keyCode, CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue))) {
                self.state.draftKey = event.keyCode; self.state.capturing = false
                return nil
            }
            return event
        }
        timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.refreshPermissions(); self.installTap()
                if self.recording, let start = self.shortStart {
                    self.state.elapsed = elapsedLabel(ProcessInfo.processInfo.systemUptime - start)
                }
                if self.recording && !self.state.permissions.allSatisfy({ $0 }) { self.stop(cancel: true) }
            }
        }
        if let timer { RunLoop.main.add(timer, forMode: .common) }
        let first = !defaults.bool(forKey: "launched")
        defaults.set(true, forKey: "launched")
        prewarm()
        logEvent("launch")
        // 처음 한 번만 기본으로 켠다. 사용자가 끄면 다시 켜지 않는다
        if !defaults.bool(forKey: "loginItemDefaulted") {
            defaults.set(true, forKey: "loginItemDefaulted")
            do { try SMAppService.mainApp.register(); logEvent("login-item register success=true") }
            catch { logEvent("login-item register success=false") }
        }
        if state.permissionCount < 3 {
            DispatchQueue.main.async { [weak self] in self?.showAppSettings() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            let visible = self.statusItemVisible()
            logEvent("status-item visible=\(visible)", app: false)
            if first && self.state.permissionCount == 3 && !visible { self.showAppSettings() }
        }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showAppSettings()
        return true
    }
    func statusItemVisible() -> Bool {
        guard let window = item.button?.window, window.isVisible else { return false }
        return NSScreen.screens.contains { $0.frame.intersects(window.frame) }
    }
    func showAppSettings() {
        refreshPermissions(); rebuildMenu()
        if appSettingsPanel == nil {
            let window = NSPanel(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "SayMore"; window.isReleasedWhenClosed = false; window.hidesOnDeactivate = false
            // 다른 앱 창 뒤나 다른 Space 에 묻혀 안 보였다. 모든 Space · 전체화면 위 · 떠 있는 층
            window.level = .floating; window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            let content = NSHostingView(rootView: AppSettingsView(state: state, long: long, toggleLong: { [weak self] in self?.toggleLong() },
                enable: { [weak self] i in self?.enablePermission(i, fromSettings: true) },
                restart: { [weak self] in self?.restart() },
                selectDevice: { [weak self] uid in self?.selectMicrophone(uid) },
                shortcuts: { [weak self] in self?.showSettings() }))
            window.contentView = content; window.setContentSize(content.fittingSize)
            appSettingsPanel = window
        }
        if let window = appSettingsPanel, let screen = NSScreen.main ?? NSScreen.screens.first {
            window.setFrameOrigin(NSPoint(x: screen.visibleFrame.midX - window.frame.width / 2,
                                          y: screen.visibleFrame.maxY - 60 - window.frame.height))
        }
        NSApp.activate(ignoringOtherApps: true); appSettingsPanel?.makeKeyAndOrderFront(nil)
    }
    func prewarm() {
        warmup = Task { self.prepared = try await Self.prepareSpeech() }
        Task {
            do { try await warmup?.value; logEvent("model-ready success=true") }
            catch { status = "모델 준비 실패 · 다시 시도해 주세요"; logEvent("model-ready success=false"); rebuildMenu() }
        }
    }
    static func prepareSpeech() async throws -> PreparedSpeech {
        let transcriber = Self.transcriber()
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) { try await request.downloadAndInstall() }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else { throw AppError.audioFormat }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        try await analyzer.prepareToAnalyze(in: format)
        return PreparedSpeech(transcriber: transcriber, analyzer: analyzer, format: format)
    }
    static func transcriber() -> SpeechTranscriber {
        SpeechTranscriber(locale: Locale(identifier: "ko_KR"), transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
    }
    func refreshPermissions() {
        state.permissions = [AVCaptureDevice.authorizationStatus(for: .audio) == .authorized, CGPreflightListenEventAccess(), AXIsProcessTrusted()]
        state.needsRestart = state.permissions[1] && eventTap == nil
        updatePermissionMenu()
        if let index = waitingPermission, state.permissions[index] {
            permissionHint?.orderOut(nil); waitingPermission = nil
        }
    }
    func updatePermissionMenu() {
        let hidden = state.permissionCount == 3
        permissionItem?.isHidden = hidden; permissionSeparator?.isHidden = hidden
    }
    func installTap() {
        defer {
            state.needsRestart = CGPreflightListenEventAccess() && eventTap == nil
            updatePermissionMenu()
        }
        guard eventTap == nil, CGPreflightListenEventAccess() else { return }
        let mask = [CGEventType.flagsChanged, .keyDown, .keyUp].reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly, eventsOfInterest: mask, callback: { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            // 이 포트는 메인 RunLoop에만 등록한다.
            MainActor.assumeIsolated {
                let app = Unmanaged<App>.fromOpaque(info).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    if let tap = app.eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
                    app.cancelPress(); app.pressed = false; app.otherKeys.removeAll()
                } else { app.handle(type, event) }
            }
            return Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
        eventTap = tap
        tapSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        if let source = tapSource { CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes) }
        CGEvent.tapEnable(tap: tap, enable: true)
        logEvent("event-tap success=true")
    }
    // 수정자 키 눌림은 이벤트의 기기별 플래그로 본다. keyState(hidSystemState) 는 일부 기기에서 오른쪽 Option 을 늘 false 로 줬다
    static func modifierDown(_ code: UInt16, _ flags: CGEventFlags) -> Bool {
        let bit: UInt64 = [59: 0x1, 56: 0x2, 60: 0x4, 55: 0x8, 54: 0x10, 58: 0x20, 61: 0x40, 62: 0x2000][code] ?? 0
        if bit != 0 { return flags.rawValue & bit != 0 }
        if code == 63 { return flags.contains(.maskSecondaryFn) }
        if code == 57 { return flags.contains(.maskAlphaShift) }
        return false
    }
    func handle(_ type: CGEventType, _ event: CGEvent) {
        if event.getIntegerValueField(.eventSourceUserData) == 0x564F4943 { return }
        let code = UInt16(clamping: event.getIntegerValueField(.keyboardEventKeycode))
        let down = type == .keyDown || (type == .flagsChanged && Self.modifierDown(code, event.flags))
        if settingsWindow?.isVisible == true { return }
        // 설정 창 = 오른쪽 Command + 오른쪽 Option 동시. 둘 다 놓을 때까지 한 번만
        if type == .flagsChanged {
            let both = event.flags.rawValue & 0x50 == 0x50
            if both && !settingsCombo {
                settingsCombo = true
                if pressed { cancelPress(); pressed = false }
                if recording { stop(cancel: true) }
                logEvent("key decision=settings-combo", app: true); showAppSettings(); return
            }
            if !both && settingsCombo { settingsCombo = false; return }
            if settingsCombo { return }
        }
        if long.active {
            if code == key { logEvent("key decision=long-busy", app: true) }
            return
        }
        if code == key { logEvent("key raw type=\(type.rawValue) down=\(down)") } // 진단: 단축키 이벤트 도착 여부 (keycode 만, 글자 없음)
        // ESC = 전사 취소. 붙여넣기·클립보드 없음. listenOnly 라 ESC 는 앞 앱에도 간다
        if type == .keyDown && code == 53 && code != key && recording {
            if pressed { pressCancelled = true; holdTimer?.invalidate(); holdTimer = nil }
            logEvent("key decision=esc-cancel", app: true); stop(cancel: true); return
        }
        if code != key {
            if down {
                otherKeys.insert(code)
                if pressed && modifierCodes.contains(key) { cancelPress() }
            } else { otherKeys.remove(code) }
            return
        }
        if type == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return }
        if down {
            guard !pressed else { return }
            pressed = true; pressTime = ProcessInfo.processInfo.systemUptime; pressCancelled = false
            wasRecording = recording; startedByPress = false
            if modifierCodes.contains(key) && (!otherKeys.isEmpty || modifierCodes.subtracting([key]).contains(where: { Self.modifierDown($0, event.flags) })) {
                pressCancelled = true; logEvent("key decision=combo-ignore", app: true); return
            }
            if busy && !recording { return } // 녹음 정리 중에도 짧은 탭은 센다.
            if !recording { start(); startedByPress = recording }
            if modifierCodes.contains(key) { session?.gate = true }
            holdTimer?.invalidate()
            holdTimer = Timer(timeInterval: threshold, repeats: false) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.pressed, !self.pressCancelled, self.recording else { return }
                    self.recentTaps.removeAll()
                    self.state.hold = true; logEvent("key decision=hold", app: true)
                    self.releaseGate() // 홀드 확정 뒤엔 수정자 키여도 실시간 삽입 (Cmd+V 는 flags 를 명시해 Option 이 섞이지 않는다)
                }
            }
            if let holdTimer { RunLoop.main.add(holdTimer, forMode: .common) }
        } else {
            guard pressed else { return }
            pressed = false; holdTimer?.invalidate(); holdTimer = nil
            guard !pressCancelled else { recentTaps.removeAll(); return }
            let now = ProcessInfo.processInfo.systemUptime
            let held = now - pressTime >= threshold
            if held {
                recentTaps.removeAll()
                releaseGate(); stop()
                return
            }
            recentTaps.removeAll { now - $0.press > 0.8 }
            recentTaps.append((press: pressTime, release: now))
            if toggle {
                logEvent("key decision=tap-toggle", app: true)
                if wasRecording {
                    releaseGate(); stop()
                } else {
                    // ponytail: 삼중 탭 확정 전 첫 탭은 기존대로 게이트를 연다. 0.8초 안에는 인식 확정이 없다고 가정한다.
                    releaseGate(); state.hold = false
                }
            } else {
                logEvent("key decision=tap-off", app: true)
                if startedByPress { stop(cancel: true) }
            }
        }
    }
    func cancelPress() {
        recentTaps.removeAll()
        pressCancelled = true; holdTimer?.invalidate(); holdTimer = nil
        logEvent("key decision=combo-cancel", app: true)
        if startedByPress { stop(cancel: true) }
        else { releaseGate() }
    }
    func releaseGate() {
        guard let session, !session.cancelled else { return }
        session.gate = false
    }
    func start() {
        guard !long.active else { logEvent("key decision=long-busy", app: true); return }
        refreshPermissions()
        guard !busy, state.permissions.allSatisfy({ $0 }) else {
            logEvent("record blocked busy=\(busy) perms=\(state.permissions.map { $0 ? 1 : 0 })")
            if !busy { showAppSettings() }; return
        }
        let run = Recording(); session = run; recording = true; busy = true; status = "녹음 중"
        shortStart = ProcessInfo.processInfo.systemUptime; state.elapsed = "0:00"
        state.hold = false; state.volatile = ""; state.level = 0
        showPill(); rebuildMenu(); logEvent("record start", app: true)
        let uid = UserDefaults.standard.string(forKey: "microphoneUID")
        run.setup = Task { [weak self] in
            guard let self else { return }
            do {
                do { try await self.warmup?.value } catch { /* 첫 시도 실패 시 아래에서 재시도 */ }
                guard !run.stopRequested else { await self.finish(run); return }
                let ready: PreparedSpeech
                if let cached = self.prepared { ready = cached; self.prepared = nil }
                else { ready = try await Self.prepareSpeech() }
                let transcriber = ready.transcriber, analyzer = ready.analyzer, format = ready.format
                run.analyzer = analyzer
                guard !run.stopRequested else { await self.finish(run); return }
                let input = run.engine.inputNode
                if let uid {
                    guard let device = InputDevice.all().first(where: { $0.uid == uid }), let unit = input.audioUnit else { throw AppError.device }
                    var id = device.id
                    guard AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, UInt32(MemoryLayout<AudioDeviceID>.size)) == noErr else { throw AppError.device }
                }
                let source = input.outputFormat(forBus: 0)
                guard source.sampleRate > 0, source.channelCount > 0 else { throw AppError.device }
                let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingOldest(256))
                run.continuation = continuation
                guard let feed = AudioFeed(source: source, target: format, continuation: continuation, meter: { [weak self, weak run] level in
                    Task { @MainActor in
                        guard let self, let run, self.session === run, self.recording else { return }
                        self.state.level = level
                    }
                }, failed: { [weak self, weak run] in
                    Task { @MainActor in
                        guard let self, let run, self.session === run else { return }
                        self.status = "오디오 처리 실패"; logEvent("audio success=false", app: true); self.stop(cancel: true)
                    }
                }) else { throw AppError.audioFormat }
                run.feed = feed
                run.reader = Task { [weak self] in
                    do {
                        for try await result in transcriber.results {
                            guard let self, !run.cancelled else { continue }
                            let phrase = String(result.text.characters)
                            if result.isFinal {
                                run.pending.append(phrase)
                                if self.session === run { self.state.volatile = Inserter.join(run.pending); self.fitPill() }
                            } else { run.volatileCount += 1; if self.session === run { self.state.volatile = Inserter.join(run.pending + [phrase]); self.fitPill() } }
                        }
                    } catch {
                        guard !run.cancelled else { return }
                        logEvent("transcription success=false", app: true)
                        if let self, self.session === run { self.status = "음성 인식 실패"; self.stop(cancel: true) }
                    }
                }
                try await analyzer.start(inputSequence: stream)
                guard !run.stopRequested else { await self.finish(run); return }
                input.installTap(onBus: 0, bufferSize: 1024, format: source) { @Sendable buffer, _ in feed.receive(buffer) } // 오디오 스레드에서 불린다. MainActor 를 상속하면 SIGTRAP
                run.tapInstalled = true
                run.engine.prepare(); try run.engine.start()
                logEvent("audio start success=true", app: true)
            } catch {
                run.cancelled = true; self.status = "녹음 준비 실패 · 마이크/모델 확인"
                logEvent("record start success=false", app: true)
                self.recording = false; self.hidePill()
                await self.finish(run)
            }
        }
    }
    func stop(cancel: Bool = false) {
        guard let run = session, !run.stopRequested else { return }
        run.stopRequested = true; run.cancelled = cancel
        if cancel { run.pending.removeAll() }
        recording = false; hidePill(); state.volatile = ""; state.level = 0
        if status == "녹음 중" { status = cancel ? "대기 중" : "마지막 구절 처리 중" }
        run.stopAudio(); rebuildMenu(); logEvent("record stop cancelled=\(cancel)", app: true)
        Task {
            await run.setup?.value
            if self.session === run { await self.finish(run) }
        }
    }
    func finish(_ run: Recording) async {
        run.stopAudio()
        if let analyzer = run.analyzer {
            if run.cancelled || run.reader == nil { await analyzer.cancelAndFinishNow() }
            else {
                do { try await analyzer.finalizeAndFinishThroughEndOfInput() }
                catch { logEvent("finalize success=false", app: true); await analyzer.cancelAndFinishNow() }
            }
        }
        // 정상 종료에서는 reader를 취소하지 않는다. 스트림 끝의 마지막 확정 구절까지 기다린다.
        await run.reader?.value
        logEvent("transcript volatile=\(run.volatileCount) finals=\(run.pending.count)", app: true) // 개수만, 글자 없음
        if !run.cancelled {
            let text = Inserter.join(run.pending)
            if !text.isEmpty { await inserter.paste(text) }
        }
        if session === run {
            session = nil; busy = false; recording = false; hidePill()
            if status == "마지막 구절 처리 중" || status == "녹음 중" { status = "대기 중" }
            rebuildMenu(); logEvent("record cleanup", app: true)
        }
        run.reader = nil; run.setup = nil; run.feed = nil; run.analyzer = nil; run.continuation = nil
        if !terminating && prepared == nil { prewarm() }
    }
    func showPill() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        pillGeneration += 1
        let generation = pillGeneration
        pillShown = true; pillTransitioning = true
        let top = min(screen.visibleFrame.maxY, screen.frame.maxY - screen.safeAreaInsets.top)
        pillTop = top - 4
        panel.contentView?.layoutSubtreeIfNeeded()
        let h = max(76, panel.contentView?.fittingSize.height ?? 76)
        let frame = NSRect(x: screen.frame.midX - 280, y: pillTop - h, width: 560, height: h)
        panel.setFrame(frame.offsetBy(dx: 0, dy: 8), display: true)
        panel.alphaValue = 0; panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18; context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(frame, display: true)
            panel.animator().alphaValue = 1
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.pillGeneration == generation else { return }
                self.pillTransitioning = false; self.fitPillNow(nil)
            }
        }
    }
    func hidePill() {
        guard pillShown else { return }
        pillShown = false; pillTransitioning = true; pillGeneration += 1
        let generation = pillGeneration
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15; context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().setFrame(panel.frame.offsetBy(dx: 0, dy: 8), display: true)
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.pillGeneration == generation else { return }
                self.panel.orderOut(nil); self.panel.alphaValue = 1; self.pillTransitioning = false
            }
        }
    }
    var pillTop: CGFloat = 0
    // 글자가 늘면 위쪽은 고정한 채 아래로 자란다
    func fitPill(_ screen: NSScreen? = nil) {
        // SwiftUI 가 바뀐 글자를 다음 틱에 그리므로 한 번 미뤄 잰다
        DispatchQueue.main.async { [weak self] in self?.fitPillNow(screen) }
    }
    func fitPillNow(_ screen: NSScreen?) {
        guard !pillTransitioning else { return } // 등장 완료 후 최신 크기를 한 번 반영한다.
        panel.contentView?.layoutSubtreeIfNeeded()
        guard let screen = screen ?? panel.screen ?? NSScreen.main, let view = panel.contentView else { return }
        let h = max(76, view.fittingSize.height)
        guard abs(panel.frame.height - h) > 0.5 || panel.frame.width != 560 else { return }
        let frame = NSRect(x: screen.frame.midX - 280, y: pillTop - h, width: 560, height: h)
        if panel.isVisible {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                panel.animator().setFrame(frame, display: true)
            }
        } else { panel.setFrame(frame, display: true) }
    }
    func menuWillOpen(_ menu: NSMenu) { rebuildMenu() }
    func rebuildMenu() {
        item.button?.image = NSImage(systemSymbolName: recording ? "mic.fill" : "mic", accessibilityDescription: "음성 입력")
        item.button?.image?.isTemplate = true
        item.button?.contentTintColor = recording ? .systemRed : nil
        let menu = item.menu ?? NSMenu(); menu.removeAllItems(); menu.delegate = self
        menu.autoenablesItems = false
        let permissions = NSMenuItem()
        let content = NSHostingView(rootView: PermissionMenuView(state: state,
            enable: { [weak self] i in self?.enablePermission(i) }, restart: { [weak self] in self?.restart() }))
        content.setFrameSize(content.fittingSize); permissions.view = content
        permissionItem = permissions; permissionSeparator = .separator()
        menu.addItem(permissions)
        if let separator = permissionSeparator { menu.addItem(separator) }
        updatePermissionMenu()
        menu.addItem(withTitle: "음성 입력 · \(status)", action: nil, keyEquivalent: "")
        menu.addItem(.separator()); menu.addItem(withTitle: "마이크", action: nil, keyEquivalent: "")
        let selected = UserDefaults.standard.string(forKey: "microphoneUID")
        let devices = InputDevice.all()
        state.devices = devices
        state.microphoneUID = selected ?? devices.first(where: { $0.id == InputDevice.defaultID })?.uid ?? ""
        for device in devices {
            let option = NSMenuItem(title: device.name, action: #selector(selectDevice(_:)), keyEquivalent: "")
            option.target = self; option.representedObject = device.uid
            option.state = (selected == device.uid || (selected == nil && device.id == InputDevice.defaultID)) ? .on : .off
            option.isEnabled = !busy && !long.active; menu.addItem(option)
        }
        if devices.isEmpty { menu.addItem(withTitle: "사용 가능한 마이크 없음", action: nil, keyEquivalent: "") }
        if let selected, !devices.contains(where: { $0.uid == selected }) {
            menu.addItem(withTitle: "선택한 마이크 연결 끊김 · 다시 선택해 주세요", action: nil, keyEquivalent: "")
        }
        menu.addItem(.separator())
        let longItem = NSMenuItem(title: long.active ? "장기 전사 종료" : "장기 전사 시작", action: #selector(toggleLong), keyEquivalent: "")
        longItem.target = self; longItem.isEnabled = !busy && !long.stopping
        menu.addItem(longItem)
        let keys = NSMenuItem(title: "단축키 설정…    \(keyName(key))", action: #selector(showSettings), keyEquivalent: "")
        keys.target = self; menu.addItem(keys)
        menu.addItem(.separator()); menu.addItem(withTitle: "종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
    }
    @objc func toggleLong() {
        if long.active { long.stop(); return }
        guard !busy, !terminating else { logEvent("long start blocked"); return }
        refreshPermissions()
        guard state.permissions[0] else { enablePermission(0); return }
        pressed = false; holdTimer?.invalidate(); otherKeys.removeAll(); recentTaps.removeAll()
        long.start(shortBusy: busy)
    }
    @objc func selectDevice(_ sender: NSMenuItem) {
        guard let uid = sender.representedObject as? String else { return }
        selectMicrophone(uid)
    }
    func selectMicrophone(_ uid: String) {
        guard !busy, !long.active else { return }
        UserDefaults.standard.set(uid, forKey: "microphoneUID"); rebuildMenu()
    }
    func window<V: View>(title: String, view: V) -> NSWindow {
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = title; window.isReleasedWhenClosed = false
        let content = NSHostingView(rootView: view); window.contentView = content
        window.setContentSize(content.fittingSize); window.center(); return window
    }
    @objc func showSettings() {
        if recording { stop(cancel: true) }
        pressed = false; holdTimer?.invalidate(); otherKeys.removeAll()
        state.draftKey = key; state.draftThreshold = threshold; state.draftToggle = toggle; state.capturing = true
        if settingsWindow == nil {
            settingsWindow = window(title: "단축키", view: KeySettingsView(state: state, save: { [weak self] in self?.saveSettings() }))
        }
        NSApp.activate(ignoringOtherApps: true); settingsWindow?.makeKeyAndOrderFront(nil)
    }
    func saveSettings() {
        key = state.draftKey; threshold = state.draftThreshold; toggle = state.draftToggle
        let defaults = UserDefaults.standard
        defaults.set(Int(key), forKey: "hotkey"); defaults.set(threshold, forKey: "threshold"); defaults.set(toggle, forKey: "toggle")
        settingsWindow?.close(); rebuildMenu()
    }
    func enablePermission(_ index: Int, fromSettings: Bool = false) {
        item.menu?.cancelTracking()
        switch index {
        case 0:
            let authorization = AVCaptureDevice.authorizationStatus(for: .audio)
            if authorization == .notDetermined {
                AVCaptureDevice.requestAccess(for: .audio) { _ in Task { @MainActor in self.refreshPermissions() } }
            } else if authorization == .denied { openPrivacy("Privacy_Microphone", permission: index) }
        case 1: _ = CGRequestListenEventAccess(); openPrivacy("Privacy_ListenEvent", permission: index)
        default:
            // C 헤더의 mutable 전역 대신 같은 공개 옵션 키의 문자열 값을 사용한다.
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            openPrivacy("Privacy_Accessibility", permission: index)
        }
    }
    func openPrivacy(_ pane: String, permission: Int) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { NSWorkspace.shared.open(url) }
        guard let screen = NSScreen.main else { return }
        if permissionHint == nil {
            let hint = QuietPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            hint.level = .floating; hint.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            hint.isOpaque = false; hint.backgroundColor = .clear; hint.hasShadow = true
            hint.hidesOnDeactivate = false; hint.ignoresMouseEvents = true
            let content = NSHostingView(rootView: PermissionHintView()); hint.contentView = content
            hint.setContentSize(content.fittingSize); permissionHint = hint
        }
        waitingPermission = permission
        permissionHint?.setFrameOrigin(NSPoint(x: screen.visibleFrame.minX + 20, y: screen.visibleFrame.minY + 20))
        permissionHint?.orderFrontRegardless()
        // 안내는 잠깐만. 권한 판정이 안 넘어가도 남아 있지 않게
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in self?.permissionHint?.orderOut(nil) }
    }
    func restart() {
        item.menu?.cancelTracking()
        // open -n 으로 바로 띄우면 새 인스턴스가 옛 것과 같이 사라졌다. 옛 것이 끝난 뒤 1초 기다렸다 연다
        let process = Process(); process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        do { try process.run(); NSApp.terminate(nil) }
        catch { logEvent("restart success=false") }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !terminating else { return .terminateLater }
        terminating = true
        if let tap = eventTap { CGEvent.tapEnable(tap: tap, enable: false) }
        timer?.invalidate(); holdTimer?.invalidate()
        if long.active {
            long.stop()
            Task {
                await long.task?.value
                sender.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
        if let run = session {
            releaseGate(); stop()
            Task {
                await run.setup?.value
                while self.busy { try? await Task.sleep(nanoseconds: 50_000_000) }
                sender.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
        return .terminateNow
    }
}
enum AppError: Error { case device, audioFormat }

@main struct SayMore {
    @MainActor static func main() {
        let application = NSApplication.shared
        let delegate = App()
        application.delegate = delegate
        application.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { application.run() }
    }
}
