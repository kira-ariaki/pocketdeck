#!/usr/bin/env bash
# 在 Mac 上跑：编译三个包并跑单元测试。协议一致性、Host 自测和 Thor 包测试要另一台机器经 ssh 跑，见各自目录。
set -euo pipefail
cd "$(dirname "$0")/.."
for d in host apple thor; do echo "== $d"; (cd "$d"; [ ! -x build.sh ] || ./build.sh; swift test); done
echo "全部通过"
