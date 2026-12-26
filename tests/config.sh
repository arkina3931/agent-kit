#!/usr/bin/env bash
# 在干净环境读取实际发布配置，检查两个随仓版本经过槽位解析后保持一致。
set -euo pipefail
cd "$(dirname "$0")/.."
export AGENT_KIT="$PWD"
unset AGENT_KIT_MODELS
. ./lib.sh
ak_load_models
for slot in $(ak_slot_names); do
  actual="$(bin/slot "$slot")"
  example="$(AGENT_KIT_MODELS="$PWD/models.env.example" bin/slot "$slot")"
  jq -e 'all(.agent,.model,.effort; type=="string" and length>0)' <<<"$actual" >/dev/null
  if [ "$example" != "$actual" ]; then
    printf '仓库发布值与示例档位不一致 %s\n' "$slot" >&2
    exit 1
  fi
done
# 本项目没有 Node setup 目标，也没有需要跨工作树写入的缓存。
if [ ! -s orca.yaml ] || grep -Eq '^[[:space:]]*(setup|setupAgentStartupPolicy|sharedDirectories):' orca.yaml; then
  echo 'kit 不应要求项目初始化或共享写目录' >&2
  exit 1
fi
echo "发布配置与示例均可用，启动无 setup 依赖。"
