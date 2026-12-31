# PocketDeck Host 自测

在 Linux 或 Mac 上跑，通过 ssh 连一台 Mac 上的测试实例。测试实例用独立数据目录和端口，record 注入，不发任何系统键鼠事件。

## 前提

- 跑测试的机器上有 Python 3 与 `websockets`（15.x）、`curl`、`openssl`。
- 到那台 Mac 的 ssh 免密可用。

## 步骤

```bash
# 同步并在 Mac 上打包（测试默认跑 build/PocketDeck.app 里的二进制，因为面板和键码表要从包里读）
# 在 Mac 的仓库里：
(cd host && ./build.sh && swift test)

# 跑全部端到端自测（每个脚本自己起停实例：PD_DATA_DIR=/tmp/pd-test PD_PORT=18470 PD_CERT_PORT=18469 PD_INJECTOR=record PD_NO_UI=1 PD_LAN=1）
export PD_MAC=<Mac 的 IP> PD_SSH=<ssh 别名> PD_BIN=<仓库绝对路径>/host/build/PocketDeck.app/Contents/MacOS/PocketDeck
cd host/selftest && python3 run_all.py
```

单独跑某一步：`python3 step2_session.py`。

| 脚本 | 覆盖 |
|---|---|
| `step1_transport.py` | 证书校验（curl --cacert、SAN）、首页与安全头、目录穿越、8469 安装服务、WebSocket 握手/分片/ping/close/超长/二进制/无掩码、Origin 与 Host 名单 |
| `step2_session.py` | hello 超时与首条校验、版本、字段类型、need_pair、配对码格式/一次性/作废/过期、待确认/允许/拒绝/超时、设备库文件、令牌鉴权、Origin、消息限流、撤销、局域网开关、鉴权失败限流、日志自查 |
| `step3_input.py` | 事件记录、租约获取/拒绝/释放/空闲、连击数、keystate、release_all、断开与 quit 补发 |
| `step4_actions_panels.py` | 动作与去重、权限、ref、快照/patch/resync、上下文切换、用户面板覆盖与校验、panels.reload、sys 订阅、去重时限 |

环境变量：`PD_MAC`、`PD_SSH`、`PD_BIN`（必填）、`PD_PORT`/`PD_CERT_PORT`/`PD_DATA_DIR`。

## 界面预览

`PocketDeck ui-preview <目录>` 把配对窗口与确认框按亮/暗两套外观离屏渲染成 PNG，不上屏。
