#!/bin/zsh
# One-time setup of the chart maker (drum separation + transcription), in its own Python environment.
#   scripts/install-transcriber.sh      → ~/.local/share/localdrum/transcriber   (about 1 GB; needs uv)
# The app ships a copy of this script and runs it from Settings › Charts › Set Up.
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"
REQ="$HERE/../transcriber/requirements.txt"
[[ -f "$REQ" ]] || REQ="$HERE/requirements.txt"
ENV="${LOCALDRUM_TRANSCRIBER_ENV:-$HOME/.local/share/localdrum/transcriber}"
UV="$(command -v uv || true)"
[[ -z "$UV" && -x /opt/homebrew/bin/uv ]] && UV=/opt/homebrew/bin/uv
[[ -z "$UV" && -x "$HOME/.local/bin/uv" ]] && UV="$HOME/.local/bin/uv"
[[ -n "$UV" ]] || { echo "needs uv (https://docs.astral.sh/uv/): brew install uv"; exit 1; }
echo "Setting up the chart maker in $ENV"
"$UV" venv --python 3.12 "$ENV" --allow-existing
"$UV" pip install --python "$ENV/bin/python" -r "$REQ"
# ADTOF: the best open drum transcription model for real music (Zehren et al. 2023, PyTorch port by X. Riley).
# Its model is licensed CC BY-NC-SA 4.0 — free for personal, non-commercial use only. Installed from its own
# repository, not shipped with localdrum. Skip with LOCALDRUM_NO_ADTOF=1 (the built-in NMF finder is used then).
if [[ -z "$LOCALDRUM_NO_ADTOF" ]]; then
  echo "Installing ADTOF (non-commercial licence: CC BY-NC-SA 4.0)"
  "$UV" pip install --python "$ENV/bin/python" --no-deps "git+https://github.com/xavriley/ADTOF-pytorch"
  "$UV" pip install --python "$ENV/bin/python" pretty_midi
fi
"$ENV/bin/python" -c "import demucs, torch, librosa; print('ready: demucs', demucs.__version__, '· torch', torch.__version__)"
# fetch the separation model now rather than during the first song
"$ENV/bin/python" -c "from demucs.pretrained import get_model; get_model('htdemucs'); print('model ready')"
