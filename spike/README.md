# S1 전사 엔진 스파이크

sa.swift: macOS 26 SpeechAnalyzer/SpeechTranscriber 로 한국어 지원 확인과 파일 전사(volatile/final 결과, 경과 초).
빌드 `swiftc -parse-as-library -O sa.swift -o sa`, 실행 `./sa` (지원 여부만) / `./sa <wav>` (전사).

Apple Silicon 결과 (macOS 26, 합성 음성 say Yuna 약 8초):
supported ko true, installed ko true. volatile 결과가 글자 단위로 오고 FINAL 0.35초. 「세 시」 -> 「3시」 로 숫자 표기됨.
