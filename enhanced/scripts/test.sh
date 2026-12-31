#!/bin/sh
# 한 번 컴파일하고 묶음마다 별도 프로세스와 임시 폴더로 동시에 실행한다. 화면을 캡처하는 묶음은 끝에 하나씩 실행한다.
# 컴파일 캐시를 여러 작업 폴더가 함께 쓰려면 SAYMORE_MODULE_CACHE에 절대 경로를 준다.
#   scripts/test.sh                모델이 필요 없는 묶음 전체
#   scripts/test.sh <묶음>...      고른 묶음만 (아래 light의 이름)
#   scripts/test.sh meter <WAV>    음량 막대
#   scripts/test.sh <지원 폴더> <WAV>  모델이 필요 없는 묶음 전체와 실제 모델 시험
set -eu
cd "$(dirname "$0")/.."
# Keep the public bundle and both Keychain accounts on the same service.
grep -Fqx 'BUNDLE_ID="com.saymore.enhanced"' scripts/build.sh &&
  grep -Fq 'kSecAttrService: "com.saymore.enhanced"' app/Cloud.swift &&
  grep -Fq 'com.saymore.enhanced' README.md || {
    echo "Unexpected public bundle ID or Keychain service" >&2
    exit 1
  }
light="migration shortcuts terms render screens
  cloud-disconnect cloud-delay cloud-reject cloud-duplicate cloud-transfer cloud-key
  recorder-disconnect recorder-reject recorder-cancel recorder-engine recorder-settings
  recorder-meeting recorder-key recorder-switch recorder-interrupt recorder-retry recorder-keychain recorder-mic polish offline"
root="" speech="" chosen=""
if [ $# -eq 0 ]; then
  chosen=$light
elif [ "$1" = meter ]; then
  chosen=meter speech=$2
elif [ -d "$1" ]; then
  chosen="$light model"
  root=$(cd "$1" && pwd) speech=$2
  env="$root/runtime-$(shasum -a 256 engine/requirements.txt | cut -d ' ' -f 1)"
  test -f "$env/.ready" || { echo "Run first-time setup before testing." >&2; exit 1; }
else
  for group; do
    case " $(echo $light) " in *" $group "*) ;; *) echo "모르는 묶음 또는 없는 폴더: $group" >&2; exit 2 ;; esac
  done
  chosen=$*
fi

out="$PWD/build/test"
mkdir -p build/tmp build/fake/engine "$out" docs
tmp=$(mktemp -d "$PWD/build/tmp/check.XXXXXX")
export TMPDIR="$tmp/" PYTHONDONTWRITEBYTECODE=1
cleanup() {
  # 작업마다 프로세스 그룹이 따로 있다. 아직 도는 것만 끝낸다.
  for job in $(jobs -pr); do kill -- "-$job" 2>/dev/null || :; done
  wait
  rm -rf "$tmp"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
set -m

bin=build/Checks
xcrun swiftc -j 4 -D TESTS -target arm64-apple-macos15 -module-cache-path "${SAYMORE_MODULE_CACHE:-build/module-cache}" app/[[:upper:]]*.swift tests/*.swift -o "$bin" &
wait $!  # 앞에서 실행하면 컴파일이 끝날 때까지 중단 신호를 처리하지 못한다
# 실행 파일 옆의 engine이 앱의 엔진이 된다. 받아쓰기 시험은 가짜 엔진 옆의 사본으로 실행한다.
ln -sfn ../engine build/engine
# 실행한 적 있는 파일을 제자리에서 덮어쓰면 macOS가 서명 불일치로 종료(SIGKILL)시킨다. 새 파일로 바꿔 넣는다.
cp "$bin" build/fake/Checks.new
mv -f build/fake/Checks.new build/fake/Checks
cp tests/fake_engine/bootstrap.sh tests/fake_engine/worker.py build/fake/engine/

isolated() { # 홈 폴더까지 임시 폴더로 바꿔 사용자 설정과 키체인에 닿지 않게 한다.
  mkdir "$TMPDIR/home"
  HOME="$TMPDIR/home" CFFIXED_USER_HOME="$TMPDIR/home" "$@"
}
safe_output() {
  [ -s "$1" ] || return 1
  if grep -qF -f "$1" "$2"; then return 1; else [ "$?" -eq 1 ]; fi
}
run() {
  case "$1" in
    render) "$bin" render "$PWD/docs" ;;
    screens) isolated build/fake/Checks screens "$PWD/docs" ;;
    meter) "$bin" meter "$speech" ;;
    cloud-*) isolated "$bin" cloud "${1#cloud-}" "$out/$1.key" ;;
    recorder-*) isolated build/fake/Checks recorder "${1#recorder-}" "$out/$1.key" ;;
    polish) isolated build/fake/Checks polish "$out/$1.key" ;;
    offline)
      printf '%s\n' marker-test >"$TMPDIR/pattern"
      printf '%s\n' "통과 marker-test" >"$TMPDIR/output"
      if safe_output "$TMPDIR/pattern" "$TMPDIR/output"; then return 1; fi
      grep -q '태평양 현지 시각' README.md || return 1
      ;;
    model) # 메모리와 GPU를 많이 쓰므로 둘을 차례로 실행한다. 앞이 실패해도 뒤를 실행한다.
      code=0
      "$env/bin/python" tests/test_engine.py "$root/models" -v || code=1
      mkdir "$TMPDIR/support"
      ln -s "$root/models" "$TMPDIR/support/models"
      ln -s "$env" "$TMPDIR/support/$(basename "$env")"
      "$bin" "$TMPDIR/support" "$speech" || code=1
      return $code ;;
    *) "$bin" "$1" ;;
  esac
}

start() {
  : >"$out/$1.key"
  mkdir "$tmp/$1"
  (
    export TMPDIR="$tmp/$1/"
    code=0
    run "$1" >"$out/$1.out" 2>&1 || code=$?
    echo "$code" >"$out/$1.code"
  ) &
}
captures=""
for group in $chosen; do
  case "$group" in render | screens) captures="$captures $group" ;; *) start "$group" ;; esac
done
wait
# 두 프로세스가 동시에 캡처하면 ScreenCaptureKit이 멈추거나 -3811로 실패한다.
for group in $captures; do
  start "$group"
  wait
done

failed=""
show=""
for group in $chosen; do
  code=$(cat "$out/$group.code")
  note=""
  visible=yes
  if grep -rqF '{"op": "problem"' --include=engine.jsonl "$tmp/$group"; then
    visible=no
    note=" 가짜 엔진이 받은 줄에 키 노출 또는 로그 1MB 초과"
  fi
  case "$group" in cloud-* | recorder-* | polish)
    # 키는 파일로 넘겨 grep의 인자에도 남기지 않는다. 빈 키 파일은 모든 줄과 일치하므로 먼저 거른다.
    if [ ! -s "$out/$group.key" ]; then
      visible=no
      note=" 키 파일 없음"
    elif ! safe_output "$out/$group.key" "$out/$group.out"; then
      visible=no
      note=" 출력에 키 노출"
    fi
    if grep -qF 'REVIEW_MARK' "$out/$group.out"; then
      visible=no
      note=" 미등록 서버 문자열 노출"
    fi
    grep -q '^통과' "$out/$group.out" || note="$note 통과한 항목 없음" ;;
  esac
  if [ "$code" -eq 0 ] && [ -z "$note" ]; then
    echo "통과 $group"
  else
    failed="$failed $group"
    if [ "$visible" = yes ]; then show="$show $group"; fi
    echo "실패 $group (종료 코드 $code)$note"
  fi
done
for group in $show; do
  echo "--- $group"
  cat "$out/$group.out"
done
[ -z "$failed" ]
