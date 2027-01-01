#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
for file in desktop/app/*.cjs desktop/app/*.js desktop/build.mjs; do node --check "$file"; done
node tests/test_audio.cjs
node tests/test_projects.cjs
node tests/test_passages.cjs
node tests/test_karaoke_web.cjs
python engine/cli.py --help > /dev/null
python tests/test_voices.py
python tests/test_render.py
python tests/test_cli.py
python tests/test_native.py
python tests/test_adapter.py
python tests/test_singing.py
python tests/test_melody.py
python tests/test_team.py
