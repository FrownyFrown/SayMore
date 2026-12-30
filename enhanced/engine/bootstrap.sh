#!/bin/sh
set -eu
cd "$(dirname "$0")"
root="$1"
mkdir -p "$root"
export PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:$PATH"
export UV_PYTHON_INSTALL_DIR="$root/python" UV_CACHE_DIR="$root/cache" HF_HOME="$root/hf"
export PYTHONDONTWRITEBYTECODE=1 PYTHONNOUSERSITE=1 HF_HUB_OFFLINE=1 HF_HUB_DISABLE_TELEMETRY=1
unset PYTHONHOME PYTHONPATH VIRTUAL_ENV
hash=$(shasum -a 256 requirements.txt | cut -d ' ' -f 1)
env="$root/runtime-$hash"
if [ ! -x "$env/bin/python" ] || [ ! -f "$env/.ready" ]; then
    if ! command -v uv >/dev/null; then
        echo '{"error":"uv 설치 후 앱을 다시 실행하세요 (brew install uv)."}'
        exit 1
    fi
    echo '{"status":"Python 3.12 · MLX 설치 중…"}'
    uv --no-config venv --clear --managed-python -p 3.12 "$env" >&2
    uv --no-config pip install --python "$env/bin/python" --require-hashes --only-binary :all: -r requirements.txt >&2
    touch "$env/.ready"
fi
exec "$env/bin/python" -u worker.py "$root/models"
