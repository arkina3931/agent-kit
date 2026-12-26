#!/usr/bin/env bash
# 纯本地检查，不调用真实模型或安装用户级规则。
set -euo pipefail
cd "$(dirname "$0")/.."
export AGENT_KIT="$PWD"
unset AGENT_KIT_MODELS
if [ "$#" -gt 1 ]; then
  echo '用法: scripts/check.sh [--full]' >&2
  exit 2
fi
case "${1:-}" in
  ''|--full) ;;
  *) echo '用法: scripts/check.sh [--full]' >&2; exit 2 ;;
esac
for f in bin/* install.sh lib.sh scripts/*.sh tests/*.sh; do
  bash -n "$f"
done
bin/rules-lint
bash tests/config.sh
if [ "${1:-}" = --full ]; then
  bash tests/run-tests.sh
  python3 -I tests/round3.py "$PWD" --jobs 4
  for suite in tests/review-regression.py tests/worker-regression.py tests/install-regressions.py; do
    python3 -I "$suite"
  done
else
  python3 -I tests/round3.py "$PWD" --jobs 4 --only R01 R03 R08 R11 R14 R16 R17 R19 R21 R22 R23 R24
fi
