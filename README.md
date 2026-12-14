# SayMore

macOS 메뉴바 음성 입력 앱. 단축키를 누르고 말하면 지금 커서가 있는 입력창에 글자가 들어갑니다.
전사는 macOS 내장 SpeechAnalyzer(한국어)로 기기 안에서만 하고, 음성과 글자를 밖으로 보내지 않습니다.

## 요구 사항
- macOS 26 이상, Apple Silicon
- 시스템 설정 > 일반 > 언어 및 지역에서 한국어 음성 인식 자산이 받아져 있어야 합니다 (처음 실행 때 자동으로 받습니다)

## 설치
1. [Releases](../../releases) 에서 `SayMore-<버전>.zip` 을 받아 풀고 `SayMore.app` 을 `/Applications` 로 옮깁니다.
2. 개발자 인증서로 서명·공증하지 않은 앱이라 처음엔 열리지 않습니다. 앱을 우클릭 > 열기, 또는 터미널에서
   `xattr -dr com.apple.quarantine /Applications/SayMore.app` 후 실행합니다.
3. 설정 창이 뜨면 권한 세 가지를 켭니다.
   - 마이크: 말을 듣기 위해
   - 입력 모니터링: 단축키(오른쪽 Option)를 감지하기 위해
   - 손쉬운 사용: 커서 위치에 붙여넣기(Cmd+V)를 보내기 위해
   권한을 켠 뒤 설정 창의 다시 시작을 누릅니다.

## 쓰는 법
- 오른쪽 Option 을 1초 넘게 누른 채 말하면 홀드, 짧게 한 번 누르면 토글(다시 누르면 끝)
- 말하는 동안 화면 위쪽 알약에 실시간 글자가 보이고, 끝나면 전체를 커서 위치에 붙여넣습니다. 클립보드에도 남습니다.
- ESC 로 취소
- 오른쪽 Command + 오른쪽 Option 을 함께 누르면 설정 창 (권한, 마이크, 단축키, 장기 전사, 로그인 시 실행)
- 장기 전사: 설정 창에서 저장 폴더를 고르고 시작합니다. 확정된 구절마다 `[시각] 문장` 줄로 .txt 에 바로 기록하고, 고르면 같은 이름의 .m4a 음성도 저장합니다.

## 직접 빌드
Xcode 프로젝트 없이 Command Line Tools 만 있으면 됩니다.
```
sh app/build.sh                         # build/SayMore.app (ad-hoc 서명)
SIGN_IDENTITY="인증서 이름" sh app/build.sh  # 자기 인증서로 서명
```
ad-hoc 서명은 빌드할 때마다 코드 해시가 바뀌어 권한을 다시 켜야 할 수 있습니다. 자주 빌드한다면 자체 서명 코드 서명 인증서를 만들어 `SIGN_IDENTITY` 로 쓰면 권한이 유지됩니다.

## 개인정보
- 네트워크 전송 코드가 없습니다. 전사는 macOS 온디바이스 엔진이 합니다.
- 진단 로그(`~/Library/Logs/SayMore/app.log`)에는 상태와 글자 수만 남고 전사한 글자는 남지 않습니다.
- 음성 파일은 장기 전사에서 직접 켰을 때만 고른 폴더에 저장됩니다.

## 구성
- `app/SayMore.swift` 앱 전체 (Swift 6, SwiftUI + AppKit)
- `app/build.sh` 빌드 스크립트, `app/icon.swift` 아이콘 생성
- `spike/` SpeechAnalyzer 한국어 지원 확인용 작은 실험

## 라이선스
MIT
