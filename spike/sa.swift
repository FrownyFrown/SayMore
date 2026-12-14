// SpeechAnalyzer(macOS 26) 한국어 지원·파일 전사·확정/미확정 결과 확인용 스파이크
import Foundation
import Speech
import AVFoundation

@main struct Spike {
    static func main() async throws {
        let ko = Locale(identifier: "ko_KR")
        let supported = await SpeechTranscriber.supportedLocales
        let installed = await SpeechTranscriber.installedLocales
        print("supported ko:", supported.contains { $0.identifier(.bcp47) == ko.identifier(.bcp47) })
        print("installed ko:", installed.contains { $0.identifier(.bcp47) == ko.identifier(.bcp47) })
        guard CommandLine.arguments.count > 1 else { return }

        let tr = SpeechTranscriber(locale: ko, transcriptionOptions: [], reportingOptions: [.volatileResults], attributeOptions: [])
        if let req = try await AssetInventory.assetInstallationRequest(supporting: [tr]) {
            print("downloading model…"); try await req.downloadAndInstall(); print("model ready")
        }
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: CommandLine.arguments[1]))
        let analyzer = SpeechAnalyzer(modules: [tr])
        let t0 = Date()
        let reader = Task {
            for try await r in tr.results {
                let dt = String(format: "%.2f", Date().timeIntervalSince(t0))
                print(r.isFinal ? "FINAL" : "volat", dt, String(r.text.characters))
            }
        }
        if let last = try await analyzer.analyzeSequence(from: file) {
            try await analyzer.finalizeAndFinish(through: last)
        } else { await analyzer.cancelAndFinishNow() }
        try await reader.value
        print("total", String(format: "%.2f", Date().timeIntervalSince(t0)))
    }
}
