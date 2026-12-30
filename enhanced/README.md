# SayMore Enhanced

Apple Silicon 맥에서 한국어와 영어 용어가 섞인 말을 받아쓰고 회의를 기록하는 메뉴 막대 앱입니다. 번들 ID는 `com.seungmin.saymoreenhanced`입니다.

| 대기 | 녹음 | 처리 중 |
| --- | --- | --- |
| ![밝은 배경 대기](docs/light-idle.png) | ![밝은 배경 녹음](docs/after/light-recording.png) | ![밝은 배경 처리 중](docs/light-processing.png) |
| ![어두운 배경 대기](docs/dark-idle.png) | ![어두운 배경 녹음](docs/after/dark-recording.png) | ![어두운 배경 처리 중](docs/dark-processing.png) |

[글자](docs/detail-recording.png) · [큰 글자](docs/type-recording.png) 위의 녹음 알약

## 먼저 확인할 것

- **기존 SayMore와 함께 켜면 단축키가 겹칩니다.** Enhanced의 기본 받아쓰기 키인 **오른쪽 ⌘ + 오른쪽 ⌥**는 기존 SayMore에서 설정 창을 여는 키입니다. 한쪽 앱을 종료하거나, [단축키 설정](#받아쓰기와-회의)에서 Enhanced의 키를 오른쪽 ⌥가 없는 조합으로 바꾸세요.
- **진단용 녹음 저장은 기본으로 켜져 있습니다.** 최근 단기 받아쓰기 10건의 음성과 글이 맥에 평문으로 남습니다. 끄는 방법은 [받아쓰기 진단](#받아쓰기-진단)에 있습니다.

**Before you start.** The default dictation shortcut, Right Command + Right Option, also opens the settings window in the original SayMore, so quit one app or change the shortcut. Diagnostic recording is **on by default** and keeps the last ten dictations (audio and text) in plaintext on your Mac. See Diagnostics below to turn it off.

## 시작하기

- Apple Silicon, macOS 15 이상이 필요합니다. macOS 26부터 Liquid Glass를 사용하며 투명도 줄이기 설정을 따릅니다.
- 빌드에는 macOS 26 이상 SDK가 포함된 Xcode와 Swift 도구가 필요합니다. 첫 실행 전에 [uv](https://docs.astral.sh/uv/)를 설치하세요. Homebrew를 쓴다면 `brew install uv`로 설치할 수 있습니다.
- 저장소에는 완성된 앱이 없습니다. 아래 [빌드 순서](#소스에서-직접-빌드)대로 만든 뒤 **SayMore Enhanced.app**을 여세요.
- **처음 열 때 경고가 뜨면** 파일 출처를 확인한 뒤 **시스템 설정 → 개인정보 보호 및 보안 → 그래도 열기**를 선택하세요.

### 소스에서 직접 빌드

기여자는 ad-hoc 서명이 기본이며 고정 서명은 선택 사항입니다. `enhanced/` 폴더에서 다음 명령을 실행하세요. ZIP은 `dist/SayMore-Enhanced-arm64.zip`에 생성됩니다.

```sh
./scripts/build.sh
./scripts/package.sh
open "build/SayMore Enhanced.app"
```

처음 설치하면 앱이 uv로 전용 Python 3.12와 해시로 고정한 패키지를 준비합니다. Qwen3-ASR 0.6B MLX 8bit와 Silero VAD를 약 1 GB 내려받고 파일별 크기와 SHA-256을 확인합니다. 메뉴 막대와 설정 창에서 진행률을 볼 수 있습니다. 실패하면 연결과 여유 공간을 확인한 뒤 **설정 → 고급 설정 → 모델 다시 준비**를 누르세요. 모델은 저장소와 ZIP에 포함되지 않습니다.

- 실행 환경과 모델은 `~/Library/Application Support/SayMore Enhanced/` 아래에 있습니다. 모델 하위 폴더는 `models/`입니다.
- 첫 설치와 누락·손상된 파일을 다시 받을 때 인터넷이 필요합니다. 음성과 맥락은 로컬에서 처리합니다. 문서 폴더 동기화나 클립보드 기록 앱을 사용하면 각 서비스 설정에 따라 별도로 복제될 수 있습니다.
- 시스템 설정 → 개인정보 보호 및 보안에서 **마이크**는 녹음에, **손쉬운 사용**은 입력 위치 확인과 붙여넣기에 필요합니다. 문서 폴더 접근도 허용하세요. 앱을 활성화하면 권한 상태를 다시 확인합니다.

**기존 사용자**는 이전 앱을 종료한 뒤 새 앱을 여세요. 첫 실행 때 기존 지원 폴더의 모델과 설정을 새 위치로 옮기고, 이전 번들 ID의 환경설정과 키체인 항목을 한 번 이전합니다. 새 위치의 값이 우선하며 정상 모델은 다시 받지 않습니다. 녹음과 맥락은 기존 문서 폴더에 그대로 둡니다. macOS 권한은 다시 승인해야 할 수 있습니다.

## 받아쓰기와 회의

기본 단축키는 **오른쪽 ⌘ + 오른쪽 ⌥**입니다. 두 키를 누르는 순서는 자유입니다. 왼쪽 수식키나 다른 키가 섞이면 해당 입력을 무시합니다. 이미 저장된 ⌃⌥Space와 사용자 조합은 그대로 유지됩니다.

**단축키 변경**은 메뉴 막대의 **창 열기 → 설정 → 단축키**에서 합니다. 현재 단축키를 클릭한 뒤 입력 대기 상태에서 아래 방법 중 하나로 입력하세요.

- 수식키는 좌우를 구분합니다. ⌘, ⌥, ⌃, ⇧, Fn/🌐 중 하나만 지정하면 그 키만 눌렀다 뗄 때 녹음을 시작하거나 마칩니다. 여러 수식키를 함께 지정할 수도 있습니다. 입력 모니터링이 필요하면 **설정 → 권한**에서 해당 행의 **설정 열기**를 누르세요.
- F1~F20 단독과 일반 키 조합은 입력 모니터링 없이 쓸 수 있습니다. macOS가 기능키나 🌐 키를 먼저 처리하면 시스템 키보드 설정을 확인하세요.
- 일반 키 조합은 ⌃, ⌥, ⌘ 중 하나 이상과 글자·숫자·Space 등을 함께 누르세요. ⇧도 추가할 수 있습니다. 이 방식은 좌우를 구분하지 않습니다.
- Esc로 취소하고 **기본값으로**를 누르면 오른쪽 ⌘ + 오른쪽 ⌥로 돌아갑니다. 등록에 실패하면 기존 설정을 유지합니다. ⌃⌥Space가 macOS 입력 소스 전환과 겹치면 설정에 안내가 표시됩니다.

**앱 열기** 기본값은 **⌥S**입니다. 메인 창을 앞으로 가져오고, 이미 앞에 있으면 닫습니다. 설정에서 수식키 하나와 일반 키 또는 기능키 조합으로 변경할 수 있습니다. 다른 앱에서 이미 등록했거나 받아쓰기와 같은 조합이면 다른 키를 선택하세요.

1. 입력할 곳을 클릭하세요. 기본 조합을 **0.6초간 유지해 녹음 알약이 나타나면** 말하고, 두 키를 모두 떼면 종료됩니다. 녹음 도중 다른 키를 누르면 해당 홀드 녹음을 취소합니다. **짧게 눌렀다 떼면** 연속 녹음이 시작됩니다. 다시 짧게 누르거나 음량 막대를 클릭하면 완료됩니다. 취소는 메뉴 막대의 **받아쓰기 취소**를 사용하세요. 단축키가 막혀도 메뉴에서 **받아쓰기 시작**을 선택할 수 있습니다.
2. 녹음 시작과 끝의 앱과 입력 요소가 같을 때 결과를 클립보드에 넣고 ⌘V를 보냅니다. 손쉬운 사용 권한이 없거나 입력 위치가 달라지면 알약의 **결과 보기** 또는 **맥락·사전 → 사전**에서 복사하세요. 마이크, 입력 모니터링, 자동 입력의 상태는 **설정 → 권한**에서 확인하세요. 이 화면에서 마지막 결과를 수정하면 치환 후보를 확인하고 직접 추가할 수 있습니다.
3. **홈 → 이번 회의 맥락**에서 안건과 참석자를 붙여넣고 **회의 시작**을 누르세요. 구간별 전사와 일시정지, 이어서, 종료 버튼이 있는 회의 패널이 열립니다. 하단의 시간 표시로 접고 펼 수 있습니다. 회의 전사록은 커서에 자동 입력되지 않습니다. 녹음 중 **맥락 → 다음 발화부터 적용**으로 내용을 바꿀 수 있습니다.
4. 기본적으로 회의 패널에는 말이 끝날 때마다 확정된 문장만 표시됩니다. **설정 → 녹음 → 실시간 미리보기**를 켜면 말하는 동안 약 2초마다 임시 문장이 흐리게 표시됩니다. 이번 업데이트 때 한 번 꺼지고 이후 선택은 유지됩니다. 위로 스크롤하면 읽던 위치를 유지하고 맨 아래로 돌아오면 새 글을 따라갑니다. 패널을 접거나 설정을 끄면 미리보기 연산을 멈춥니다. 단기 받아쓰기는 종료 후 확정문만 입력합니다.
5. 회의는 `~/Documents/SayMore/녹음/<시간>/`에 16 kHz 모노 WAV와 확정 전사록으로 저장합니다. 종료 후 **홈 → 최근 회의**에서 날짜를 누르면 전사록이 열립니다. 붙여넣은 자료와 변경 이력은 세션에 보관합니다. **저장해 둔 맥락**에서 이전 세션을 불러오거나 **회의 맥락으로 저장**으로 재사용 문서를 만들 수 있습니다.

두 모드는 Qwen 모델 한 개를 공유합니다. 기본 **쓸 때만**은 녹음과 동시에 모델 로드를 시작하고 녹음한 버퍼부터 처리합니다. 유휴 30분 후 엔진 프로세스를 종료합니다. **항상 켜두기**와 1~240분 유휴 시간을 선택할 수 있습니다. Silero가 말을 감지하지 않으면 입력하지 않습니다. “감사합니다” 같은 단독 인사도 차단하므로 실제로 말한 인사가 생략될 수 있습니다.

잠자기·화면 잠금 시 받아쓰기를 취소하고 회의는 저장 후 일시정지합니다. 잠금을 해제하고 **이어서** 또는 **종료**를 선택하세요. 마이크가 바뀌면 안전하게 정지할 수 있습니다. 녹음은 계속 디스크에 쓰며 30초마다, 전사 확정 시, 중단 시 저장 상태를 갱신합니다. 비정상 종료 후 **설정 → 고급 설정 → 미완 녹음 복구**에서 세션을 여세요. 저장 파일은 평문입니다.

## 받아쓰기 진단

단기 모드는 녹음 종료 후 한 번 인식합니다. 말 사이의 침묵은 유지하고 양끝의 무음과 떨어져 있는 짧은 잡음을 줄입니다.

**설정 → 고급 설정 → 진단용 최근 받아쓰기 녹음 저장**은 기본으로 켜져 있습니다. 최근 완료한 단기 받아쓰기 10건을 `~/Library/Application Support/SayMore Enhanced/diagnostics/`에 평문으로 보관합니다. 외부로 전송하지 않습니다. 끄면 진행 중인 진단 기록과 기존 진단 파일을 즉시 삭제합니다. 회의 자료에는 영향을 주지 않습니다.

- `original.caf`는 입력 탭 원본이고 `mono16k.wav`는 엔진에 보낸 16 kHz 모노 Int16입니다.
- `trace.json`에는 입력 장치와 포맷, 버퍼별 시작 시각(입력 샘플 단위)과 길이, 레벨, 클리핑 수, VAD 구간과 인식 범위(16 kHz 기준 시작 포함·끝 제외), 맥락 및 원시·최종 출력이 있습니다. 인식하지 않은 경우 범위와 출력은 비어 있습니다.

## 맥락과 사전

맥락 편집 화면에서 UTF-8 문서를 추가·편집하고 다음 녹음에 쓸 항목을 체크하세요.

- `~/Documents/SayMore/맥락/키워드.txt`는 받아쓰기에 항상 포함합니다. 회의에서는 선택할 수 있습니다.
- `인물/*.md`, `회의/*.md`는 같은 맥락 폴더 아래에 둡니다.
- 받아쓰기는 키워드와 선택한 자료의 이름·영어 용어를 우선하고, 여유가 있으면 키워드 파일의 짧은 첫 문장을 더해 최대 72토큰을 사용합니다. 키워드는 줄바꿈이나 쉼표로 구분하세요. 회의는 최대 1,024토큰을 사용합니다. 치환 사전은 인식 후 긴 표현부터 한 번씩 적용합니다.

## English

SayMore Enhanced (`com.seungmin.saymoreenhanced`) is a local menu bar app for Korean dictation with English terminology and meeting transcripts. Both modes share one Qwen3-ASR 0.6B 8-bit MLX worker. Silero VAD selects speech. The interface is in Korean.

**Requirements and build.** Use an Apple Silicon Mac with macOS 15+, Xcode with the macOS 26+ SDK and uv. To build from source, run `./scripts/build.sh` in the `enhanced/` folder, then `open "build/SayMore Enhanced.app"`. Run `./scripts/package.sh` to create the ad-hoc signed distribution at `dist/SayMore-Enhanced-arm64.zip`.

**First launch.** Open the SayMore Enhanced.app that you built. If macOS shows a warning, verify the source, then choose **System Settings → Privacy & Security → Open Anyway**. A fresh installation provisions isolated Python 3.12 dependencies and verifies about 1 GB of model files under `~/Library/Application Support/SayMore Enhanced/models/` using SHA-256. Allow Microphone, Accessibility for focused paste, and Documents access.

**Upgrading.** Quit the previous app first. On first launch, the app moves the support folder, reuses verified models and imports preferences and Keychain entries from the previous bundle ID. Existing destination values take priority. Recordings and context stay in Documents. macOS may ask you to grant permissions again.

**Dictation shortcut.** The default is **Right Command + Right Option**. Saved shortcuts, including Control–Option–Space, remain unchanged. In **창 열기 → 설정**, click the shortcut. Hold and release two or more modifiers to record their physical sides. Allow Input Monitoring if prompted. Alternatively, press a regular key with Control, Option or Command and optional Shift. Regular key combinations accept either side. Esc cancels. Failed registration preserves the previous setting. Click **기본값으로** to restore the new default.

**Usage.** Hold both right modifiers for 0.6 seconds, speak when the recording pill appears and release both to finish. Adding another key invalidates the gesture and cancels an active hold. Tap and release both keys to toggle hands-free recording. You can also start dictation from the menu bar and click the bars to finish. Cancel from the menu bar. The app uses the clipboard and checks focus before paste. Edit the last result under 맥락·사전 → 사전 to propose replacements. Open 맥락·사전 → 이번 회의 to paste an agenda. Click the meeting timer to collapse or expand the live transcript and controls. Context updates apply from the next speech segment. The panel shows finalized sentences by default. Enable 실시간 미리보기 for gray drafts every two seconds while speaking. Scroll up to pause following and return to the bottom to resume. Collapse the panel or turn off 실시간 미리보기 under 설정 → 녹음 to save power. Only final text is saved. Dictation pastes once after recording ends. On-demand loading starts alongside recording and releases the worker after 30 idle minutes. Settings also offer always-on mode and an adjustable timeout.

**Diagnostics.** By default, the last ten completed dictations are stored locally in plaintext under `~/Library/Application Support/SayMore Enhanced/diagnostics/`. This includes original audio, 16 kHz audio, device and VAD data, context, raw and final text. Nothing is uploaded. Turn off 진단용 최근 받아쓰기 녹음 저장 in 설정 → 고급 설정 to delete these recordings and logs immediately.

**Local files.** Edit UTF-8 files in `~/Documents/SayMore/맥락/` using the app or a text editor. Dictation always includes `키워드.txt`. Select optional `인물/*.md` and `회의/*.md` entries. Dictation uses up to 72 tokens of keywords and topic context. Meetings use up to 1,024 tokens. Meeting audio, text and pasted context are stored in `~/Documents/SayMore/녹음/`. Sleep or lock cancels dictation and pauses meetings. Open 설정 → 고급 설정 to resume an unfinished recording. Files are plaintext. Check Documents sync and clipboard history settings for sensitive material.

## 테스트 / Tests

이전 동작만 검사하려면 `./scripts/test.sh migration`을, 단축키만 검사하려면 `./scripts/test.sh shortcuts`를 실행하세요. 모델 설치가 끝나면 16 kHz 16-bit mono PCM WAV로 통합 테스트를 실행할 수 있습니다. 벤치마크 데이터는 별도입니다.
Run `./scripts/test.sh migration` to check the upgrade in isolation. For integration tests, run after setup with a local speech sample. The optional benchmark expects the external sttbench data folder.

```sh
ROOT="$HOME/Library/Application Support/SayMore Enhanced"
./scripts/test.sh "$ROOT" "$SPEECH_WAV"
./scripts/test.sh meter "$SPEECH_WAV"
./scripts/test.sh render
PY="$ROOT/runtime-$(shasum -a 256 engine/requirements.txt | cut -d ' ' -f 1)/bin/python"
"$PY" tests/bench.py "$STTBENCH_DATA" "$ROOT/models" --preview
"$PY" tests/preview_bench.py "$STTBENCH_DATA" "$ROOT/models"
SAYMORE_MEETING_TEST="$STTBENCH_DATA" SAYMORE_CAPTURE="$PWD/build/meeting-live.png" \
  ./scripts/test.sh "$ROOT" "$STTBENCH_DATA/normal/s01.wav"
```

서명된 실행 파일에서도 입력 장치만 합성 음원으로 대체해 단기와 회의를 검사할 수 있습니다. 60초 이하의 발화 파일과 준비된 테스트 런타임을 사용하세요. 임시 문서 폴더에서 실행하며 입력 파일의 전사 결과를 터미널에 표시합니다. 선택 인자 `--chimes`를 마지막에 붙이면 효과음이 켜진 설정에서 시작·종료음을 한 번씩 재생합니다.

```sh
"build/SayMore Enhanced.app/Contents/MacOS/SayMore Enhanced" --check-audio "$TEST_RUNTIME_ROOT" "$SPEECH_WAV"
```

5문장 회귀 기준은 `tests/dictation_case.json`입니다. 같은 다섯 문장을 한 번에 읽은 진단 건에 한해 아래 명령으로 예시 출력과 새 원시·최종 출력의 문자 오류율을 비교합니다. 공백과 구두점을 빼고 영문 대소문자를 통일합니다.

```sh
python3 tests/metrics.py "$CASE_DIR/trace.json"
```

## 라이선스 / License

[SayMore](https://github.com/FrownyFrown/SayMore)와 변경분은 [MIT](LICENSE)입니다. Qwen3-ASR는 Apache-2.0, Silero VAD와 MLX는 MIT입니다.
See [NOTICE](NOTICE) for upstream sources and third-party licenses. Model weights are downloaded separately.
