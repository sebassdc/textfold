#!/bin/bash
set -euo pipefail
cd "${SRCROOT}/.."
export PATH="/opt/homebrew/bin:/usr/local/bin:${HOME}/.local/bin:${PATH}"
output="${TARGET_BUILD_DIR}/${UNLOCALIZED_RESOURCES_FOLDER_PATH}/Reader"
if [[ ! -f tools/ios-reader-assets.py ]]; then
  echo "error: tools/ios-reader-assets.py is missing from the TextFold checkout." >&2
  exit 1
fi
if ! command -v uv >/dev/null; then
  echo "error: Install uv to bundle the TextFold reader." >&2
  exit 1
fi
mkdir -p "${output}"
uv run --no-project --with-requirements requirements.txt python tools/ios-reader-assets.py "${output}"
test -s "${output}/example.html"
