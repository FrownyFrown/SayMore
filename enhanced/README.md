# SayMore Enhanced

Apple Silicon 맥에서 한국어와 영어 용어가 섞인 말을 받아쓰고 회의를 기록하는 메뉴 막대 앱입니다. 번들 ID는 `com.saymore.enhanced`입니다.

| 대기 | 녹음 | 처리 중 |
| --- | --- | --- |
| ![밝은 배경 대기](docs/light-idle.png) | ![밝은 배경 녹음](docs/after/light-recording.png) | ![밝은 배경 처리 중](docs/light-processing.png) |
| ![어두운 배경 대기](docs/dark-idle.png) | ![어두운 배경 녹음](docs/after/dark-recording.png) | ![어두운 배경 처리 중](docs/dark-processing.png) |

[글자](docs/detail-recording.png) · [큰 글자](docs/type-recording.png) 위의 녹음 알약

## 먼저 확인할 것

- **기존 SayMore와 함께 켜면 단축키가 겹칩니다.** Enhanced의 기본 받아쓰기 키인 **오른쪽 ⌘ + 오른쪽 ⌥**는 기존 SayMore에서 설정 창을 여는 키입니다. 한쪽 앱을 종료하거나, [단축키 설정](#받아쓰기와-회의)에서 Enhanced의 키를 오른쪽 ⌥가 없는 조합으로 바꾸세요.
- **진단용 녹음 저장은 기본으로 켜져 있습니다.** 최근 단기 받아쓰기 10건의 음성과 글이 맥에 평문으로 남습니다. 끄는 방법은 [받아쓰기 진단](#받아쓰기-진단)에 있습니다.

**Before you start.** The default dictation shortcut, Right Command + Right Option, also opens the settings window in the original SayMore, so quit one app or change the shortcut. Diagnostic recording is **on by default** and keeps the last ten dictations (audio and text) in plaintext on your Mac. See Diagnostics below to turn it off.

ElevenLabs로 말하는 동안 음성을 전송해 실시간으로 인식합니다. 키가 없으면 로컬에서 처리하고, 연결이나 인식에 실패하면 녹음 전체를 Mac에서 다시 인식합니다. 글은 녹음이 끝난 뒤 한 번만 입력합니다. 문장 정돈은 로컬 인식과 별개로 작동하므로 글까지 Mac에만 두려면 **로컬**을 선택하고 **문장 정돈**을 끄세요.

## 시작하기

- Apple Silicon, macOS 15 이상이 필요합니다. macOS 26부터 Liquid Glass를 사용하며 투명도 줄이기 설정을 따릅니다.
- 빌드에는 macOS 26 이상 SDK가 포함된 Xcode와 Swift 도구가 필요합니다. 첫 실행 전에 [uv](https://docs.astral.sh/uv/)를 설치하세요. Homebrew를 쓴다면 `brew install uv`로 설치할 수 있습니다.
- **처음 열 때 경고가 뜨면** 파일 출처를 확인한 뒤 **시스템 설정 → 개인정보 보호 및 보안 → 그래도 열기**를 선택하세요.

### 소스에서 직접 빌드

저장소 루트에서 아래 명령을 실행하세요. 이후 시험 명령도 `enhanced/`에서 실행합니다.

```sh
cd enhanced
./scripts/build.sh
open "build/SayMore Enhanced.app"
```

처음 설치하면 앱이 uv로 전용 Python 3.12와 해시로 고정한 패키지를 준비합니다. Qwen3-ASR 0.6B MLX 8bit와 Silero VAD를 약 1 GB 내려받고 파일별 크기와 SHA-256을 확인합니다. 메뉴 막대와 설정 창에서 진행률을 볼 수 있습니다. 실패하면 연결과 여유 공간을 확인한 뒤 **설정 → 고급 설정 → 모델 다시 준비**를 누르세요. 모델은 저장소에 포함되지 않습니다.

- 실행 환경과 모델은 `~/Library/Application Support/SayMore Enhanced/` 아래에 있습니다. 모델 하위 폴더는 `models/`입니다.
- 첫 설치와 누락·손상된 파일을 다시 받을 때 인터넷이 필요합니다. 회의는 항상 로컬에서 전사하며, 받아쓰기 음성이 외부로 나가는 경우는 [받아쓰기 엔진](#받아쓰기-엔진)에 적었습니다. 문서 폴더 동기화나 클립보드 기록 앱을 사용하면 각 서비스 설정에 따라 별도로 복제될 수 있습니다.
- 시스템 설정 → 개인정보 보호 및 보안에서 **마이크**는 녹음에, **손쉬운 사용**은 입력 위치 확인과 붙여넣기에 필요합니다. 문서 폴더 접근도 허용하세요. 앱을 활성화하면 권한 상태를 다시 확인합니다.

**기존 공개판 사용자**는 번들 ID와 키체인 서비스 이름이 `com.saymore.enhanced`로 바뀌어 macOS 권한을 다시 허용하고 API 키를 다시 입력해야 할 수 있습니다.

## 받아쓰기와 회의

기본 단축키는 **오른쪽 ⌘ + 오른쪽 ⌥**입니다. 두 키를 누르는 순서는 자유입니다. 왼쪽 수식키나 다른 키가 섞이면 해당 입력을 무시합니다. 이미 저장된 ⌃⌥Space와 사용자 조합은 그대로 유지됩니다.

**단축키 변경**은 메뉴 막대의 **창 열기 → 설정 → 단축키**에서 합니다. 현재 단축키를 클릭한 뒤 입력 대기 화면에서 아래 방법 중 하나로 입력하세요.

- 수식키는 좌우를 구분합니다. ⌘, ⌥, ⌃, ⇧, Fn/🌐 중 하나만 지정하면 그 키만 눌렀다 뗄 때 녹음을 시작하거나 마칩니다. 여러 수식키를 함께 지정할 수도 있습니다. 입력 모니터링이 필요하면 설정 → 권한에서 해당 행의 **설정 열기**를 누르세요.
- F1~F20 단독과 일반 키 조합은 입력 모니터링 없이 쓸 수 있습니다. macOS가 기능키나 🌐 키를 먼저 처리하면 시스템 키보드 설정을 확인하세요.
- 일반 키 조합은 ⌃, ⌥, ⌘ 중 하나 이상과 글자·숫자·Space 등을 함께 누르세요. ⇧도 추가할 수 있습니다. 이 방식은 좌우를 구분하지 않습니다.
- Esc로 취소하고 **기본값으로**를 누르면 오른쪽 ⌘ + 오른쪽 ⌥로 돌아갑니다. 등록에 실패하면 기존 설정을 유지합니다. ⌃⌥Space가 macOS 입력 소스 전환과 겹치면 설정에 안내가 표시됩니다.

**앱 열기** 기본값은 **⌥S**입니다. 메인 창을 앞으로 가져오고, 이미 앞에 있으면 닫습니다. 설정에서 수식키 하나와 일반 키 또는 기능키 조합으로 변경할 수 있습니다. 다른 앱에서 이미 등록했거나 받아쓰기와 같은 조합이면 다른 키를 선택하세요.

1. 입력할 곳을 클릭하세요. 기본 조합을 **0.6초간 유지해 녹음 알약이 나타나면** 말하고, 두 키를 모두 떼면 종료됩니다. 녹음 도중 다른 키를 누르면 해당 홀드 녹음을 취소합니다. **짧게 눌렀다 떼면** 연속 녹음이 시작됩니다. 다시 짧게 누르거나 음량 막대를 클릭하면 완료됩니다. 녹음 중이거나 인식 중일 때 메뉴 막대의 **받아쓰기 취소**를 누르면 그 녹음은 지워집니다. 단축키가 막혀도 메뉴에서 **받아쓰기 시작**을 선택할 수 있습니다.
2. 녹음 시작과 끝의 앱과 입력 요소가 같을 때 결과를 클립보드에 넣고 ⌘V를 보냅니다. 손쉬운 사용 권한이 없거나 입력 위치가 달라지면 알약의 **결과 보기** 또는 **맥락·사전 → 사전**에서 복사하세요. 마이크, 입력 모니터링, 자동 입력의 상태는 **설정 → 권한**에서 확인하세요. 이 화면에서 마지막 결과를 수정하면 치환 후보를 확인하고 직접 추가할 수 있습니다.
3. **홈 → 이번 회의 맥락**에서 안건과 참석자를 붙여넣고 **회의 시작**을 누르세요. 구간별 전사와 일시정지, 이어서, 종료 버튼이 있는 회의 패널이 열립니다. 하단의 시간 표시로 접고 펼 수 있습니다. 회의 전사록은 커서에 자동 입력되지 않습니다. 녹음 중 **맥락 → 다음 발화부터 적용**으로 내용을 바꿀 수 있습니다.
4. 기본적으로 회의 패널에는 말이 끝날 때마다 확정된 문장만 표시됩니다. **설정 → 녹음 → 실시간 미리보기**를 켜면 말하는 동안 약 2초마다 임시 문장이 흐리게 표시됩니다. 이번 업데이트 때 한 번 꺼지고 이후 선택은 유지됩니다. 위로 스크롤하면 읽던 위치를 유지하고 맨 아래로 돌아오면 새 글을 따라갑니다. 패널을 접거나 설정을 끄면 미리보기 연산을 멈춥니다. 단기 받아쓰기는 종료 후 확정문만 입력합니다.
5. 회의는 `~/Documents/SayMore/녹음/<시간>/`에 16 kHz 모노 WAV와 확정 전사록으로 저장합니다. 종료 후 **홈 → 최근 회의**에서 날짜를 누르면 전사록이 열립니다. 붙여넣은 자료와 변경 이력은 세션에 보관합니다. **저장해 둔 맥락**에서 이전 세션을 불러오거나 **회의 맥락으로 저장**으로 재사용 문서를 만들 수 있습니다.

회의와 로컬 받아쓰기는 Qwen 모델 한 개를 공유합니다. 기본 **쓸 때만**은 녹음과 동시에 모델 로드를 시작하고 녹음한 버퍼부터 처리합니다. ElevenLabs로 받아쓸 때는 로컬로 전환될 때만 모델을 불러옵니다. 유휴 30분 후 엔진 프로세스를 종료합니다. **항상 켜두기**와 1~240분 유휴 시간을 선택할 수 있습니다. 로컬 인식은 Silero가 말을 감지하지 않으면 입력하지 않습니다. “감사합니다” 같은 단독 인사도 차단하므로 실제로 말한 인사가 생략될 수 있습니다.

맥에 내장 마이크가 있으면 이어폰을 연결해도 내장 마이크로 녹음합니다. macOS의 입력·출력 장치 설정은 바꾸지 않습니다. 내장 마이크가 없거나, 덮개를 닫았거나, 열지 못하거나, 소리를 받기 전에 오류가 나거나 1.5초 동안 소리가 들어오지 않으면 기본 입력 장치로 녹음합니다. 기본 입력 장치를 따르려면 **설정 → 녹음 → 항상 내장 마이크 사용**을 끄세요.

잠자기, 화면 잠금, 마이크 변경이 일어나면 녹음을 멈춥니다. 받아쓰기는 그때까지의 녹음을 메모리에 남겨 [다시 인식](#다시-인식)할 수 있습니다. 회의는 저장한 뒤 일시정지하므로 **이어서** 또는 **종료**를 선택하세요. 회의 녹음은 계속 디스크에 쓰며 30초마다, 전사 확정 시, 중단 시 저장 상태를 갱신합니다. 비정상 종료 후 **설정 → 고급 설정 → 미완 녹음 복구**에서 세션을 여세요. 저장 파일은 평문입니다.

## 받아쓰기 엔진

**설정 → 받아쓰기 엔진**에서 **ElevenLabs**와 **로컬** 중 하나를 고릅니다. 처음에는 ElevenLabs가 선택되어 있지만 API 키를 저장하기 전에는 로컬로 인식합니다. 회의 전사는 이 설정과 관계없이 항상 로컬에서 처리합니다.

녹음 중이거나 결과를 기다릴 때 설정을 바꾸면 이렇게 적용됩니다.

| 바꾼 설정 | 적용 시점 |
|---|---|
| **로컬** 선택, API 키 삭제 | 바로 적용. 전송을 멈추고 녹음 전체를 로컬에서 인식 |
| **ElevenLabs** 선택, API 키 저장 | 다음 녹음부터 |

이미 보낸 음성은 되돌릴 수 없습니다. 설정 파일을 읽지 못하면 기본 설정과 로컬 인식으로 시작하고, 원래 파일은 지원 폴더에 `preferences 손상 <시각>.json`으로 남깁니다. 저장 공간이 없어 새 설정을 쓰지 못하면 원래 파일을 그대로 두고, 다음에 켤 때도 로컬로 시작합니다.

### API 키 넣기

1. [ElevenLabs](https://elevenlabs.io/app/settings/api-keys)에서 API 키를 만듭니다.
2. **설정 → 받아쓰기 엔진**의 입력칸에 붙여넣고 **저장**을 누릅니다.
3. 저장이 끝나면 아래 상태가 **저장됨, 첫 받아쓰기 때 확인**으로 바뀌고 다음 녹음부터 ElevenLabs를 씁니다. 첫 받아쓰기가 성공하면 **사용 가능**으로 표시됩니다. 저장에 실패하면 같은 곳에 안내가 나오고 입력한 키가 남아 있으니 **저장**을 다시 누르세요.

키는 macOS 로그인 키체인에 저장하며 설정 파일과 진단 기록에는 남기지 않습니다. 저장한 키는 화면에 다시 표시되지 않습니다. 저장한 키를 읽지 못했다는 안내가 나오면 **다시 연결**을 누르세요. 새 키를 저장하면 교체되고, 이전 키로 진행하던 받아쓰기의 성공이나 거절은 새 키의 상태에 반영하지 않습니다. **삭제**를 누르면 키체인에서 지워집니다.

### 로컬 자동 전환

ElevenLabs에 접속하지 못하거나 도중에 끊기면 녹음 전체를 로컬에서 처음부터 다시 인식합니다. 응답이 늦거나 결과가 비어 있을 때도 같습니다. 글자는 인식이 끝난 뒤 한 번만 입력합니다.

| 원인 | 다음 받아쓰기 |
|---|---|
| 연결 문제, 응답 지연, 서버 오류 | ElevenLabs로 다시 시도 |
| 사용 한도 소진 | 1시간 동안 로컬로 인식한 뒤 다시 시도. **다시 연결**을 누르거나 키를 새로 저장하면 바로 시도 |
| 키, 권한, 약관, 연결 설정 문제 | 키를 새로 저장하거나 **다시 연결**을 누르거나 앱을 다시 켤 때까지 로컬로 인식 |

현재 상태는 **설정 → 받아쓰기 엔진**에 표시됩니다. 전환하려면 로컬 모델이 설치되어 있어야 합니다. 모델 로드를 **항상 켜두기**로 바꾸면 전환할 때 모델을 새로 불러오는 시간을 줄일 수 있습니다.

### 다시 인식

로컬 인식까지 실패하거나 잠자기, 화면 잠금, 마이크 변경으로 멈춘 받아쓰기는 녹음이 남습니다. 앱 창에 표시되는 버튼으로 처리하세요. 0.3초보다 짧은 녹음은 남기지 않습니다.

로컬 인식은 3분에 녹음 길이를 더한 시간까지 기다립니다. 엔진이 그동안 아무 응답도 하지 않으면 엔진을 종료하고 녹음을 남깁니다. 첫 설치가 끝나기 전에는 30분을 더 기다립니다. 기다리는 중에 직접 취소하면 녹음은 지워집니다. 회의에는 이 제한이 없습니다.

- **다시 인식**은 한 번에 한 건씩 로컬에서 인식합니다. 결과는 자동으로 입력하지 않으므로 **맥락·사전 → 사전**에서 복사하세요. 여러 건을 이어서 인식하면 결과가 차례로 이어 붙고, 새로 받아쓰면 새 결과로 바뀝니다. 실패하거나 결과가 비어 있으면 그 녹음은 순서만 맨 뒤로 바뀝니다.
- **버리기**는 확인을 거쳐 가장 오래된 녹음 한 건만 지웁니다. 지운 녹음은 되돌릴 수 없습니다.
- 녹음은 합계 60분까지 보관하고 한도를 넘으면 오래된 것부터 지웁니다. 방금 끝난 녹음은 60분을 넘어도 남깁니다.
- 메모리에만 있으므로 앱을 종료하면 사라집니다.

### 전송과 보관

- ElevenLabs를 쓰면 **받아쓰기 음성과 키워드가 미국 서버로 전송되고 보관됩니다.** 무료 계정은 보관을 끌 수 없습니다. 민감한 내용은 **로컬**을 선택한 뒤 말하세요.
- 전송한 음성이 모델 학습에 쓰이는 것은 ElevenLabs 계정 설정에서 거부할 수 있습니다.
- 회의 음성, 선택한 인물·회의 문서, 바꿔 쓰기 규칙은 ElevenLabs로 보내지 않습니다.
- 키워드가 하나라도 있으면 단어 힌트 요금이 **시간당 $0.05** 추가됩니다(2026년 12월 기준). 키워드가 비어 있으면 힌트 없이 접속하므로 붙지 않습니다.

## 문장 정돈

**설정 → 문장 정돈**에서 받아쓴 글을 다듬는 기능을 켜고 끌 수 있습니다. 키는 [Google AI Studio](https://aistudio.google.com/apikey)에서 발급받아 같은 화면에 입력하세요. 기본값은 꺼짐이며, Gemini API 키를 저장하면 켜집니다. 언제든 다시 끌 수 있고 재시작 후에도 유지됩니다.

- 정돈을 켜면 바꿔 쓰기를 적용한 글과 키워드 파일의 단어가 Google Gemini(`gemini-3.5-flash-lite`, 추론 최소 설정 `MINIMAL`)로 전송됩니다. **무료 등급은 보낸 글이 Google의 제품 개선에 쓰이거나 사람이 볼 수 있으니 민감한 내용은 끄고 사용하세요.**
- API 키는 macOS 로그인 키체인에 저장하며 요청 헤더(`x-goog-api-key`)로만 보냅니다. 설정 파일과 진단 기록에는 남기지 않습니다.
- 공백을 제외한 글자 수가 5자 이하인 짧은 글은 전송하지 않고 원문을 바로 입력합니다.
- 정돈을 기다리는 동안 알약에 **정돈 중**이 표시됩니다. 요청 제한 시간은 5초이며, 시간 초과·연결 오류·차단·길이 초과(`MAX_TOKENS` 포함)가 발생하면 원문을 그대로 입력합니다. 일일 한도를 다 썼다고 명시된 경우에만 태평양 현지 시각으로 자정까지 쉽니다. 그 밖의 429 응답은 서버가 알려 준 시간만큼 기다립니다. 대기 시간 안내가 없으면 30초부터 최대 5분까지 두 배씩 늘립니다. 402가 나오면 결제 상태를 확인한 뒤 **다시 연결**을 누르세요.
- 두 엔진 모두 정돈 전에 바꿔 쓰기를 한 번 적용합니다. Gemini가 표기를 바꾸면 정돈문을 그대로 입력합니다. 정돈을 기다리다 취소하면 자동 입력을 멈추고 바꿔 쓰기를 마친 원문을 **마지막 받아쓰기**에 남깁니다.
- 터미널에 자동으로 입력할 때는 줄바꿈을 공백으로 바꿉니다.
- 정돈이 적용된 뒤에는 **맥락·사전 → 사전**에서 **원문으로 되돌리기**와 **원문 복사**를 쓸 수 있습니다.

## 받아쓰기 진단

로컬 받아쓰기는 녹음 종료 후 한 번 인식합니다. 말 사이의 침묵은 유지하고 양끝의 무음과 떨어져 있는 짧은 잡음을 줄입니다.

**설정 → 고급 설정 → 진단용 최근 받아쓰기 녹음 저장**은 기본으로 켜져 있습니다. 최근 완료한 단기 받아쓰기 10건을 `~/Library/Application Support/SayMore Enhanced/diagnostics/`에 평문으로 보관합니다. 진단 파일은 이 Mac에만 저장하고 외부로 보내지 않습니다. 다만 ElevenLabs로 받아쓴 음성은 인식할 때 이미 전송된 상태입니다. 끄면 진행 중인 진단 기록과 기존 진단 파일을 즉시 삭제합니다. 회의 자료에는 영향을 주지 않습니다.

- `original.caf`는 입력 탭 원본이고 `mono16k.wav`는 인식에 쓴 16 kHz 모노 Int16입니다.
- `trace.json`에는 입력 장치와 포맷, 버퍼별 시작 시각(입력 샘플 단위)과 길이, 레벨, 클리핑 수, VAD 구간과 인식 범위(16 kHz 기준 시작 포함·끝 제외), 맥락 및 원시·최종 출력이 있습니다. 인식하지 않은 경우 범위와 출력은 비어 있습니다.
- 인식한 엔진은 `trace.json`의 `engine`에, 로컬로 전환한 이유는 `fallback`에 `temporary`, `quota`, `blocked`, `empty`, `user` 중 하나로 적습니다. `user`는 녹음 도중 로컬을 고르거나 키를 삭제한 경우입니다. ElevenLabs로 인식한 건은 VAD 구간, 인식 범위, 맥락이 비어 있습니다.
- 문장 정돈을 사용한 경우 `trace.json`에 정돈 여부(`polished`), 소요 시간(`polishMs`), 실패 이유 유형(`polishFailure`)을 기록합니다. API 키와 요청 헤더는 남기지 않습니다.

## 맥락과 사전

**맥락·사전 → 사전**에서 단어(키워드)와 바꿔 쓰기를 관리합니다.

| | 단어(키워드) | 바꿔 쓰기 |
|---|---|---|
| 역할 | 이름과 용어를 알아듣도록 인식 전에 주는 힌트 | 인식이 끝난 글에서 들리는 말을 쓸 표기로 교체 |
| 예 | `SayMore` | `유아이` → `UI` |
| 결과 | 힌트이므로 그대로 적히지 않을 수 있음 | 들리는 말과 일치하면 항상 교체 |
| ElevenLabs 전송 | 보냄 | 보내지 않음. 두 엔진 모두 Mac에서 적용 |

ElevenLabs에는 키워드 파일의 단어만 위에서부터 보냅니다. 앞의 100개, 합계 900자까지가 우선 단어이고 나머지는 추가 단어로 최대 10,000개를 보냅니다. 중요한 단어는 **맨 위로**를 눌러 올리세요. `Yahoo!`나 `Apple Inc.`처럼 마침표, 느낌표, 물음표로 끝나는 단어는 버튼으로 옮길 수 없으니 **기본 맥락 → 키워드** 문서에서 쉼표를 붙여 순서를 바꾸세요. 문장, 5어절이나 36자를 넘는 표현은 단어로 쓰지 않습니다. `<`, `>`, `{`, `}`, `[`, `]`, `\`가 들어간 단어는 ElevenLabs로 보내지 않습니다. 단어 목록이 거절되면 받아쓰기는 힌트 없이 계속되고 설정의 상태에 표시됩니다.

**맥락·사전 → 기본 맥락**에서 UTF-8 문서를 추가·편집하고 다음 녹음에 쓸 항목을 체크하세요.

- `~/Documents/SayMore/맥락/키워드.txt`는 받아쓰기에 항상 포함합니다. 회의에서는 선택할 수 있습니다.
- `인물/*.md`, `회의/*.md`는 같은 맥락 폴더 아래에 둡니다.
- 로컬 받아쓰기는 키워드와 선택한 자료의 이름·영어 용어를 우선하고, 여유가 있으면 키워드 파일의 짧은 첫 문장을 더해 최대 72토큰을 사용합니다. 키워드는 줄바꿈, 쉼표, 세미콜론으로 구분하세요. 회의는 최대 1,024토큰을 사용합니다. 바꿔 쓰기는 인식 후 긴 표현부터 한 번씩 적용합니다.

## English

SayMore Enhanced (`com.saymore.enhanced`) is a menu bar app for Korean dictation with English terminology and meeting transcripts. Dictation uses ElevenLabs once you save an API key, and a local model otherwise. Meetings are always transcribed locally. Local recognition uses one Qwen3-ASR 0.6B 8-bit MLX worker, with Silero VAD to select speech. The interface is in Korean.

**Requirements and build.** Use an Apple Silicon Mac with macOS 15+, Xcode with the macOS 26+ SDK and uv. To build from source, run `./scripts/build.sh` inside `enhanced/`, then `open "build/SayMore Enhanced.app"`. Run the test commands from this same directory.

**First launch.** Open SayMore Enhanced.app. If macOS shows a warning, verify the source, then choose **System Settings → Privacy & Security → Open Anyway**. A fresh installation provisions isolated Python 3.12 dependencies and verifies about 1 GB of model files under `~/Library/Application Support/SayMore Enhanced/models/` using SHA-256. Allow Microphone, Accessibility for focused paste, and Documents access.

**Upgrading from the public build.** The bundle ID and Keychain service have changed to `com.saymore.enhanced`. You may need to grant permissions again and re-enter your API keys.

**Dictation shortcut.** The default is **Right Command + Right Option**. Saved shortcuts, including Control–Option–Space, remain unchanged. In **창 열기 → 설정**, click the shortcut. Hold and release two or more modifiers to record their physical sides. Allow Input Monitoring if prompted. Alternatively, press a regular key with Control, Option or Command and optional Shift. Regular key combinations accept either side. Esc cancels. Failed registration preserves the previous setting. Click **기본값으로** to restore the new default.

**Usage.** Hold both right modifiers for 0.6 seconds, speak when the recording pill appears and release both to finish. Adding another key invalidates the gesture and cancels an active hold. Tap and release both keys to toggle hands-free recording. You can also start dictation from the menu bar and click the bars to finish. Cancel from the menu bar while recording or recognizing. This discards the recording. The app uses the clipboard and checks focus before paste. Edit the last result under 맥락·사전 → 사전 to propose replacements. Open 맥락·사전 → 이번 회의 to paste an agenda. Click the meeting timer to collapse or expand the live transcript and controls. Context updates apply from the next speech segment. The panel shows finalized sentences by default. Enable 실시간 미리보기 for gray drafts every two seconds while speaking. Scroll up to pause following and return to the bottom to resume. Collapse the panel or turn off 실시간 미리보기 under 설정 → 녹음 to save power. Only final text is saved. Dictation pastes once after recording ends. For local recognition, on-demand loading starts alongside recording and releases the worker after 30 idle minutes. Settings also offer always-on mode and an adjustable timeout.

**Microphone.** If the Mac has a built-in microphone, the app records with it even when earphones are connected. It does not change the macOS input or output device settings. It records with the default input device instead if there is no built-in microphone, the lid is closed, the microphone cannot be opened, an error occurs before any sound arrives, or no sound arrives for 1.5 seconds. To follow the default input device, turn off 항상 내장 마이크 사용 under 설정 → 녹음.

**Dictation engine.** Choose ElevenLabs or 로컬 (local) under 설정 → 받아쓰기 엔진. For real-time dictation, create a key in [ElevenLabs](https://elevenlabs.io/app/settings/api-keys), paste it there and click 저장. The key is stored in the macOS login keychain. The status below the field shows when saving has finished or failed, and the first dictation verifies the key. If saving fails, the key stays in the field so you can click 저장 again. Choosing 로컬 or deleting the key takes effect immediately, even while recording: sending stops and the whole recording is recognized locally. Choosing ElevenLabs or saving a key applies from the next recording. If ElevenLabs fails for any reason, the app recognizes the whole recording again locally and enters the text once. It retries ElevenLabs on the next dictation after a connection problem, and after one hour when the quota runs out, or sooner if you click 다시 연결. After a key, permission, terms or configuration error it stays local until you save a key again, click 다시 연결 or restart the app.

**Failed recordings.** A dictation recording is kept when local recognition also fails, or when sleep, screen lock or a microphone change stops it. Recordings shorter than 0.3 seconds are not kept. Local recognition is stopped, and the recording kept, if the engine gives no response for three minutes plus the length of the recording. Before the first installation finishes, the limit is 30 minutes longer. Meetings have no such limit. Click 다시 인식 to recognize one recording at a time locally, then copy the result under 맥락·사전 → 사전. Results of consecutive retries are appended until you dictate again. Click 버리기 and confirm to discard only the oldest one. Up to 60 minutes in total are kept, and the oldest are dropped first. The latest recording is always kept. Recordings are held only in memory and are lost when you quit.

**What is sent.** With ElevenLabs, dictation audio and keywords are sent to and retained on servers in the United States. Free accounts cannot turn retention off. Choose 로컬 for sensitive speech. Meeting audio, selected people and meeting documents, and replacement rules are not sent to ElevenLabs. Any keyword adds a keyterm fee of $0.05 per hour (as of December 2026). An empty keyword list adds none. If **문장 정돈** (dictation polishing) is enabled, the dictation text after replacements and the keywords are sent to Google Gemini (`gemini-3.5-flash-lite`). On the free tier, submitted text may be used to improve Google products and read by human reviewers; turn polishing off for sensitive content.

**Dictation polishing.** To keep text on your Mac, leave polishing off even when using local recognition. It is off by default. Create a key in [Google AI Studio](https://aistudio.google.com/apikey). Saving a Gemini API key under 설정 → 문장 정돈 stores it in the macOS login keychain and turns polishing on. You can turn it off at any time and the choice persists across restarts. Dictations of 5 or fewer non-whitespace characters skip the API call. Requests use `x-goog-api-key` with minimal thinking (`thinkingLevel: MINIMAL`), time out after 5 seconds, and fall back to the raw text on timeout, errors, safety blocks, or `MAX_TOKENS` truncation. Only explicit daily limits pause until midnight PT. Other 429 responses use the server delay or exponential backoff. After HTTP 402, check billing and reconnect. When polished, **원문으로 되돌리기** and **원문 복사** appear under 맥락·사전 → 사전. Diagnostics record `polished`, `polishMs`, and `polishFailure` without keys or headers.

**Keywords and replacements.** ElevenLabs receives hints only from `키워드.txt` and connects without hints if it is empty. Keywords (단어) are hints given before recognition and may not always take effect. Replacements (바꿔 쓰기) run on the Mac after recognition with either engine and always change matching text. 맨 위로 cannot move a word ending in a period, exclamation mark or question mark. Reorder those in the 키워드 document under 기본 맥락, followed by a comma.

**Diagnostics.** By default, the last ten completed dictations are stored locally in plaintext under `~/Library/Application Support/SayMore Enhanced/diagnostics/`. This includes original audio, 16 kHz audio, device and VAD data, context, raw and final text. Diagnostic files are not uploaded, but audio dictated with ElevenLabs has already been sent for recognition. VAD data and context are empty for those dictations. Turn off 진단용 최근 받아쓰기 녹음 저장 in 설정 → 고급 설정 to delete these recordings and logs immediately.

**Local files.** Edit UTF-8 files in `~/Documents/SayMore/맥락/` using the app or a text editor. Dictation always includes `키워드.txt`. Select optional `인물/*.md` and `회의/*.md` entries. Local dictation uses up to 72 tokens of keywords and topic context. Meetings use up to 1,024 tokens. Meeting audio, text and pasted context are stored in `~/Documents/SayMore/녹음/`. Sleep, lock or a microphone change stops dictation, keeps its recording in memory and pauses meetings. Open 설정 → 고급 설정 to resume an unfinished recording. Files are plaintext. Check Documents sync and clipboard history settings for sensitive material.

## 테스트 / Tests

인자 없이 `./scripts/test.sh`를 실행하면 모델이 필요 없는 묶음을 모두 검사합니다. 화면을 캡처하는 두 묶음은 나머지가 끝난 뒤 하나씩 실행합니다. ElevenLabs와 Gemini 연결은 가짜 서버로 시험하므로 API 키가 필요 없고 요금도 들지 않습니다. 일부만 검사하려면 `./scripts/test.sh migration shortcuts`처럼 묶음 이름을 적으세요. 묶음별 출력은 `build/test/`에 남습니다. 작업 폴더를 여러 개 쓸 때 `SAYMORE_MODULE_CACHE`에 절대 경로를 지정하면 약 250MB인 컴파일 캐시를 함께 씁니다. 지원 폴더와 WAV를 넘기면 같은 묶음에 실제 모델 시험을 더해 실행합니다. 모델 설치가 끝나면 16 kHz 16-bit mono PCM WAV로 통합 테스트를 실행할 수 있습니다. 벤치마크 데이터는 별도입니다.
Run `./scripts/test.sh` with no arguments for every check that needs no model. Both services use local test servers, so no API key is needed. Pass group names such as `migration shortcuts` to run only those. Set `SAYMORE_MODULE_CACHE` to an absolute path to share the 250 MB compiler cache between checkouts. For integration tests, run after setup with a local speech sample. The optional benchmark expects the external sttbench data folder.

```sh
./scripts/test.sh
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
