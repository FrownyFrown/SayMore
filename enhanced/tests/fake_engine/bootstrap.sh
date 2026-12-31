#!/bin/sh
# 모델 없이 도는 시험용 엔진. scripts/test.sh가 build/fake/engine에 복사한다.
exec /usr/bin/python3 -u "$(dirname "$0")/worker.py" "$1"
