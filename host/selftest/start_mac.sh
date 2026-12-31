#!/bin/bash
# 在 Mac 上起一个测试实例（record 注入、独立数据目录与端口、无 UI）。由 selftest/run_all.py 通过 ssh 调用。
# 用法：start_mac.sh [额外 env，如 PD_PAIR_CODE_SEC=3]
set -u
DATA=${PD_DATA_DIR:-/tmp/pd-test}
PORT=${PD_PORT:-18470}
CPORT=${PD_CERT_PORT:-18469}
BIN=${PD_BIN:?set PD_BIN to the PocketDeck binary}
FRESH=${PD_FRESH:-0}

# 停掉同一数据目录上的旧实例
if [ -S "$DATA/control.sock" ]; then
  PD_DATA_DIR=$DATA "$BIN" ctl '{"cmd":"quit"}' >/dev/null 2>&1
  sleep 1
fi
pkill -f "PD_TEST_TAG=$DATA " 2>/dev/null || true
[ "$FRESH" = 1 ] && rm -rf "$DATA"
# 目录穿越测试的靶子
echo secret > /tmp/pd-secret.txt

nohup env PD_TEST_TAG=$DATA PD_DATA_DIR=$DATA PD_PORT=$PORT PD_CERT_PORT=$CPORT PD_INJECTOR=record PD_NO_UI=1 \
  PD_LAN=${PD_LAN:-1} "$@" "$BIN" > "$DATA.out" 2>&1 < /dev/null &
for i in $(seq 1 50); do
  [ -S "$DATA/control.sock" ] && PD_DATA_DIR=$DATA "$BIN" ctl '{"cmd":"status"}' >/dev/null 2>&1 && { echo started; exit 0; }
  sleep 0.2
done
echo "failed to start"; tail -20 "$DATA.out"; exit 1
