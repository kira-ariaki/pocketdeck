# PocketDeck 协议 v1

Host（macOS）与客户端（iPhone 原生 App、Thor 下屏的 macOS 壳）之间的唯一契约。实现与测试都以本文为准；本文没写清的地方，实现方在回报里列出自己的取舍，不自行扩展线上格式。

## 1. 端口与传输

- HTTPS 与 WSS 共用 8470。路径 `/` 返回一页连接说明，`/ws` 升级为 WebSocket，其余返回 404。
- 局域网接入关闭时 8470 只绑 `127.0.0.1`；打开后绑 `0.0.0.0`。8469 只在局域网接入打开时监听，HTTP 明文，只提供证书安装页（§9）。运行中关闭局域网接入时：先向所有已鉴权连接发 `host.status`（`lan:false`），再关闭所有来源不是回环地址的连接（关闭码 1001，按断开处理，§5.4 释放照常），然后改绑。
- WebSocket 只用文本帧，一帧一条 JSON，UTF-8。单条上限 64 KiB，超出关闭连接（1009）。唯一例外是 Host 发给客户端的 Touch Bar 画面（§12），走二进制帧；客户端发给 Host 的二进制帧仍按 1003 关闭。每个连接在任意 1000 ms 滑动窗口内最多 600 条（hello 之后的全部消息都计数），超出的丢弃并回 `error rate_limited`（同一连接每 2 秒最多回一次）。
- HTTP 响应头：`Content-Security-Policy: default-src 'self'; connect-src 'self' wss:; img-src 'self' data:; style-src 'self'; script-src 'self'; base-uri 'none'; frame-ancestors 'none'`，`X-Content-Type-Options: nosniff`，`Referrer-Policy: no-referrer`，`Cache-Control: no-store`。

### 1.1 Origin

升级请求带 `Origin` 时，必须等于 `https://<请求的 Host 头>`，且 Host 头里的主机名属于本机名单（所有本机 IPv4、`localhost`、`127.0.0.1`、`<LocalHostName>.local`），否则返回 HTTP 403，不升级。不带 `Origin` 的请求（非浏览器客户端）允许升级，照常走鉴权。

### 1.2 关闭码

- 4000 协议错误（首条不是 hello、字段类型错）
- 4001 版本不支持
- 4003 鉴权失败、配对被拒、配对码无效、设备已撤销
- 4008 配对确认超时

关闭前先发一条 `error`，`code` 见各节。

## 2. 消息通用字段

每条消息都有 `type`。客户端发出的输入与动作消息带 `seq`（本连接内从 1 递增的整数）和 `ts`（客户端毫秒时间戳，Host 不校验，只用于测延迟）。

`error`：`{"type":"error","code":"<代码>","message":"<给人看的说明>","ref_seq":<可选>}`

## 3. 握手

连接建立后客户端第一条必须是 `hello`，5 秒内没收到就关闭（4000）。

```json
{"type":"hello","proto":1,
 "client":{"name":"我的 iPhone","platform":"ios","ua":"<navigator.userAgent>"},
 "screen":{"w":390,"h":844,"dpr":3,"orientation":"portrait","max_touch":5},
 "device_id":"<配对后拿到的>","token":"<配对后拿到的>",
 "pair_code":"<首次配对时用>"}
```

- `proto` 不是 1：`error proto_unsupported`（附 `"supported":[1]`），关闭 4001。
- 带 `token`：与 `device_id` 对应的已存令牌比对（常量时间）。不匹配或设备不存在：`error auth_failed`，关闭 4003。匹配：发 `welcome`，接着发 `panel.snapshot`。
- 不带 `token`、带 `pair_code`：走 §4 配对。
- 两者都没有：`error need_pair`，关闭 4003。

```json
{"type":"welcome","device_id":"d_…","scopes":["input","shortcut","launch","system"],
 "host":{"name":"<电脑名>","os":"macOS 26.7.2","version":"0.1.0","ax":true,"lan":true},
 "lease":{"held":false,"by_other":false}}
```

`host.ax` 是辅助功能授权状态。为 false 时，键鼠注入会被系统丢弃；Host 仍然接受输入消息并按正常流程处理，客户端负责提示用户。

## 4. 配对

1. Host 生成配对码：16 字节随机数，base32 小写无填充（26 字符）。有效期 120 秒，只能用一次，同一时刻最多 1 个有效码（新码作废旧码）。
2. 配对链接有两种：
   - App 链接（配对窗口的二维码用这个）：`pocketdeck://pair?h=<局域网 IP>:<端口>&c=<配对码>&fp=<根证书指纹>`。`fp` 是 Host 根证书（`tls/ca.crt`）DER 字节的 SHA-256，64 位小写十六进制。用自备证书（§9 `custom.p12`）时不带 `fp`，`h` 用该证书的第一个 DNS SAN，App 按系统信任校验。iPhone 相机扫到后由系统交给 App。
   - 网页链接（停用，只给测试与旧客户端）：`https://<局域网 IP>:8470/#pair=<配对码>`。配对码放在 URL 片段里，不会出现在 HTTP 请求和服务端日志中。
   两种链接里的配对码是同一个。
3. 客户端发带 `pair_code` 的 `hello`。码无效、过期或已用：`error pair_code_invalid`，关闭 4003。码在这一刻即作废，不论后续结果。
4. Host 回 `{"type":"pair.pending"}`，并在 Mac 上弹出确认框，显示设备名与将授予的权限。
5. 用户点允许：Host 生成 `device_id`（`d_` + 12 位随机）与令牌（32 字节随机，base64url），只存令牌的 SHA-256。回 `{"type":"pair.ok","device_id":"…","token":"…","scopes":[…]}`，然后照 §3 发 `welcome` 和 `panel.snapshot`，这条连接直接进入已鉴权状态。
6. 用户点拒绝：`error pair_denied`，关闭 4003。60 秒没有操作：`error pair_timeout`，关闭 4008，确认框收起。

配对默认授予的权限：`input`、`shortcut`、`launch`、`system`。权限含义见 §7。

令牌与配对码不得写入任何日志、文件名或 URL 查询串。设备库存在 `~/Library/Application Support/PocketDeck/devices.json`（权限 0600），内容是一个 JSON 数组，每个元素：`device_id`、`name`、`token_sha256`（令牌 UTF-8 字节的 SHA-256，小写十六进制）、`scopes`（数组）、`created`、`last_seen`（毫秒时间戳）。Host 启动时读取；文件不存在视为空。

同一来源 IP 在 60 秒内鉴权失败（`auth_failed`、`pair_code_invalid`）累计 10 次后，之后 60 秒内来自该 IP 的 `hello` 一律回 `error rate_limited` 并关闭 4003，不再比对令牌。

撤销设备：从设备库删除，并立即关闭它的所有连接（`error revoked`，4003），释放它的键鼠状态。

## 5. 输入

### 5.1 指针（需要 `input` 权限与指针租约）

```json
{"type":"input.pointer","seq":12,"ts":1734160000000,"ev":"move","dx":3.5,"dy":-1.0}
{"type":"input.pointer","seq":13,"ts":…,"ev":"button","button":"left","down":true,"fresh":false}
{"type":"input.pointer","seq":14,"ts":…,"ev":"scroll","dx":0,"dy":-24,"phase":"c"}
{"type":"input.pointer","seq":15,"ts":…,"ev":"gesture","g":"mag","phase":"c","v":0.04}
```

- `move`：相对位移，单位为 Mac 逻辑点，加速曲线由客户端算好。Host 把光标限制在所有屏幕的并集内。按住左键或右键时发拖动事件。
- `button`：`button` 为 `left` 或 `right`。Host 自己按位置和时间计算连击数，写入 click state：同一个键的这次按下距上次按下不超过 0.4 秒、其间光标累计移动不超过 6 点，连击数加 1，否则为 1。抬起事件的连击数与对应的按下相同。`fresh: true` 表示这次按下不与上一次合成双击（「点一下再按住拖」用）。
- `scroll`：像素滚动，`dy` 正值表示内容向下移动（手指向下拖）。`phase` 取 `b`/`c`/`e`（手指在滚）、`mb`/`mc`/`me`（松手惯性），或 `null`（普通滚轮）。带 phase 的按连续触控板滚动发送。
- `gesture`：`g` 为 `mag`（捏合，`v` 为本帧缩放增量）、`rot`（旋转，`v` 为本帧角度，逆时针为正）、`smart`（智能缩放，无 `v`）。`phase` 为 `b`/`c`/`e`。

移动事件在 Host 侧可以合并；按下、抬起、滚动、手势不可丢弃，按收到的顺序执行。

### 5.2 租约

相对指针同一时刻只归一台设备。

- 没人持有时，第一条 `input.pointer` 自动取得租约。
- 被别的设备持有时，`input.pointer` 被拒绝，回 `error lease_held`（附 `ref_seq`，每 2 秒最多一次），不执行。
- 持有者断开、发 `{"type":"lease.release"}`、或连续 5 秒没有指针消息且没有按住的鼠标键时，租约释放。
- 租约变化时，Host 向每个已鉴权连接发 `{"type":"lease","held":<本设备是否持有>,"by_other":<是否被别的设备持有>}`。

键盘、文字、动作不受租约限制。

### 5.3 键盘（需要 `input` 权限）

```json
{"type":"input.key","seq":20,"ts":…,"code":0,"down":true,"mods":["cmd"],"rep":false}
{"type":"input.text","seq":21,"ts":…,"s":"你好 world\n"}
```

- `code`：macOS 虚拟键码（ANSI 布局，如 a=0、return=36、tab=48、space=49、delete=51、escape=53、左右下上=123/124/125/126）。
- `mods`：`cmd`、`shift`、`opt`、`ctrl`、`fn`，作为这一条事件的修饰标志。修饰键本身作为按键发送时用它们的键码（cmd=55、shift=56、opt=58、ctrl=59）。
- `rep: true` 标为自动重复。
- `input.text`：整串按 Unicode 直接打到当前焦点，不经过输入法与键盘布局。`\n` 发回车键，`\t` 发 Tab 键。单条最多 2000 字符，超出 `error too_long`。

### 5.4 释放

Host 按设备记录按下未抬起的键和鼠标键，以及没收尾的滚动、手势相位。以下任一情况发生时，对该设备补发全部抬起与收尾事件：

- 该设备的连接断开（含异常断开、撤销）；
- 客户端发 `{"type":"input.release_all"}`（切换面板、页面隐藏时发）；
- Mac 将要睡眠、Host 退出。

## 6. 动作

```json
{"type":"action.invoke","seq":30,"ts":…,"request_id":"r_8f…","action":{…}}
{"type":"action.result","request_id":"r_8f…","ok":true}
{"type":"action.result","request_id":"r_8f…","ok":false,"error":"forbidden"}
```

动作类型：

| type | 字段 | 权限 | 行为 |
|---|---|---|---|
| `shortcut` | `keys`：如 `["cmd","shift","p"]` | `shortcut` | 按下修饰键与主键再全部抬起 |
| `launch` | `bundle_id` | `launch` | 打开应用；已在运行则切到前台 |
| `activate` | `bundle_id` 或 `pid` | `launch` | 把运行中的应用切到前台 |
| `system` | `op` | `system` | 见下表 |
| `ref` | `id` | 取决于被引用动作 | 执行当前面板里 `id` 对应条目的动作 |

`system.op`：`volume_up`、`volume_down`、`mute`、`brightness_up`、`brightness_down`、`play_pause`、`next_track`、`prev_track`、`mission_control`、`app_expose`、`show_desktop`、`launchpad`、`lock_screen`。

`keys` 里的主键名：`a`–`z`、`0`–`9`、`f1`–`f12`、`esc`、`tab`、`enter`、`space`、`delete`、`forward_delete`、`left`、`right`、`up`、`down`、`home`、`end`、`pageup`、`pagedown`、`` ` ``、`-`、`=`、`[`、`]`、`\`、`;`、`'`、`,`、`.`、`/`。未知键名：`ok:false, error:"bad_action"`。

- 同一设备 60 秒内重复的 `request_id` 不再执行，原样返回上次结果，并加 `"dedup":true`。
- 没有对应权限：`ok:false, error:"forbidden"`，不执行。
- `ref` 找不到：`ok:false, error:"unknown_ref"`。

## 7. 权限

| scope | 允许 |
|---|---|
| `input` | `input.pointer`、`input.key`、`input.text` |
| `shortcut` | `action shortcut` |
| `launch` | `action launch`、`action activate` |
| `system` | `action system` |
| `read` | 接收面板与系统读数（所有已鉴权设备都有，不单列） |

`input.*` 缺权限：`error forbidden`（附 `ref_seq`）。MVP 不实现命令执行与 Agent 审批，相应动作类型一律 `bad_action`。

## 8. 面板

### 8.1 快照与增量

鉴权后 Host 立即发完整快照，之后只发增量。

```json
{"type":"panel.snapshot","rev":7,
 "context":{"bundle_id":"com.apple.Terminal","name":"终端"},
 "strip":[{"id":"t.esc","label":"Esc","icon":null,"action":{"type":"shortcut","keys":["esc"]}}],
 "deck":{"id":"terminal","title":"终端","cols":3,"rows":3,"items":[…]},
 "apps":{"favorites":[{"bundle_id":"com.apple.Safari","name":"Safari","icon":"data:image/png;base64,…","running":true,"active":false}],
         "running":[{"bundle_id":"…","name":"…","icon":"…","pid":123,"active":true}]}}
{"type":"panel.patch","rev":8,"base_rev":7,"set":{"context":{…},"strip":[…],"deck":{…}}}
```

- `panel.patch` 的 `set` 整体替换列出的顶层键。客户端的 `rev` 不等于 `base_rev` 时，发 `{"type":"panel.resync"}`，Host 回完整快照。
- 前台应用变化时，Host 按 §8.2 重新选面板，发一次 patch（`context`、`strip`、`deck`）。运行中的应用列表变化时，发 patch（`apps`）。
- 条目：`id`（面板内唯一）、`label`、`icon`（Lucide 图标名或 null）、`action`（§6 的动作对象）。应用图标为 96×96 PNG 的 data URL，同一 bundle 只编码一次并缓存。

### 8.2 面板定义文件

面板是 JSON 文件，内置的放在应用包 `Resources/panels/`，用户自己的放在 `~/Library/Application Support/PocketDeck/panels/`，同 `id` 时用户的覆盖内置的。

```json
{"id":"vscode","title":"VS Code","match":{"bundle_ids":["com.microsoft.VSCode"]},
 "strip":[…条目…],
 "deck":{"cols":3,"rows":3,"items":[…条目…]}}
```

- `id` 为 `default` 的面板在没有匹配时使用。
- 加载时逐个校验：字段齐全、类型对、`strip` 不超过 8 项、`cols`×`rows` 不小于条目数且 `cols`、`rows` 都在 1–4 之间、动作类型属于 §6（不含 `ref`）、快捷键键名有效（见 `protocol/keycodes.json`）、`system.op` 属于 §6 列表、条目 `id` 在本面板内不重复。校验不过的文件整份丢弃并记日志，其余照常；`default` 不合法时退回内置的 `default`。
- 面板文件不能包含命令执行类动作。

## 9. 证书

- Host 首次启动时在 `~/Library/Application Support/PocketDeck/tls/` 生成本地根证书（10 年）与服务器证书（397 天，从签发前 1 天起算，SAN 含全部本机 IPv4、`localhost`、`<LocalHostName>.local`）。TLS 握手时发送服务器证书和根证书两张（根证书放在链的第二张），App 据此按 `fp` 找到根证书并校验服务器证书由它签发。启动时发现本机 IP 变化、剩余不足 30 天或按现在的钟无效，就重签服务器证书，根证书不变；运行中每 2 秒比一次时钟，时间跳出有效期就当场重签并重新监听，已有连接不断。`PD_NO_RTC=1` 时根证书有效期固定为 1970-01-01 到 2049-12-31，不受首次启动时的钟影响。私钥文件 0600。文件名固定：`ca.crt`（PEM）、`ca.key`、`server.crt`（PEM）、`server.key`、`server.p12`（Host 自己加载用，口令为 `server.pass` 里的随机串；证书与私钥都用 3DES 加密导出（`-certpbe PBE-SHA1-3DES -keypbe PBE-SHA1-3DES`），系统自带的 LibreSSL 默认用 RC2 加密证书，新版 macOS 的 SecPKCS12Import 不一定认；以 SecPKCS12Import 带 `kSecImportToMemoryOnly` 导入成功为准）。服务器证书必须带 `extendedKeyUsage=serverAuth`、`basicConstraints=CA:FALSE`，RSA 2048 起，SHA-256 签名（iOS 信任自定义根证书的硬要求）。
- 该目录下若存在 `custom.p12`（用户自备、浏览器已信任的证书；口令写在同目录 `custom.pass`，没有该文件按空口令），优先使用它；此时二维码与安装页里的地址改用该证书的第一个 DNS SAN，而不是局域网 IP。
- 8469 端口提供：`/` 安装说明页，`/PocketDeck-CA.mobileconfig`（iOS 描述文件，内含根证书），`/PocketDeck-CA.crt`（DER，Android 与其他系统用）。
- 二维码与配对链接里的 IP 取 `en0` 的 IPv4，没有时取第一个非回环 IPv4。

## 9.1 设置

`~/Library/Application Support/PocketDeck/settings.json`（0600）：`{"lan":false,"favorites":[<bundle_id>…]}`。局域网接入默认关闭，用户打开后记住，Host 重启后保持。`favorites` 缺省为 `com.apple.finder`、`com.apple.Safari`、`com.apple.Terminal`、`com.google.Chrome`、`com.microsoft.VSCode`、`com.apple.Notes`、`com.apple.Music`、`com.apple.systempreferences`、`com.apple.ActivityMonitor`，发给客户端前去掉本机没装的。

## 10. 其他消息

- `{"type":"ping","ts":…}` → `{"type":"pong","ts":<原样>,"host_ts":<Host 毫秒时间戳>}`。已鉴权的客户端至少每 2 秒发一次 ping。
- 静默断线：已鉴权连接连续 6 秒（`PD_IDLE_SEC`）没有收到任何消息（含 WebSocket 控制帧），Host 按断开处理：关闭连接（1001）并照 §5.4 补发释放。这是手机切后台、离开 WiFi 时没有 TCP FIN 的情况；不加这一条，按住的键会一直卡到 TCP 超时（几分钟）。
- `{"type":"sys.subscribe","on":true}` 之后 Host 每 2 秒发一次 `sys`，`on:false` 停止：
  `{"type":"sys","cpu":0.18,"mem_used":6.2e9,"mem_total":6.4e10,"battery":{"pct":82,"charging":false},"temp":null,"ts":…}`
  读不到的值为 `null`，客户端显示 N/A，不填估计值。
- `{"type":"host.status","ax":true,"lan":true}`：辅助功能授权或局域网接入状态变化时发给所有已鉴权连接。

## 11. 本地控制口

`~/Library/Application Support/PocketDeck/control.sock`，权限 0600，只供本机同一用户使用。每行一条 JSON 请求，Host 回一行 JSON。`PocketDeck ctl '<json>'` 是它的命令行包装。

| cmd | 参数 | 返回 |
|---|---|---|
| `status` | | `ax`、`lan`、`port`、`devices` 数、`connections`、`local_connected`（本机壳是否连着）、`lease`、`injector` |
| `lan` | `on` | 新状态 |
| `pair.new` | | `url`（网页链接）、`app_url`（App 链接，§4）、`expires`（配对码只出现在 `url` 片段和 `app_url` 里） |
| `pair.approve` / `pair.deny` | | 处理当前待确认的配对，等同于点确认框按钮 |
| `pair.local` | `name`（必填，非空，截到 64 字符） | 给本机壳（Thor 下屏）直接发一份凭据：`host`（`127.0.0.1:<port>`）、`fp`（根证书指纹，自备证书时为 null）、`device_id`、`token`，权限同普通配对。记录带 `"local":true`；再次调用先撤销上一条带这个标记的记录（它的连接收到 `revoked`），不动别的设备和待确认的配对。令牌不进日志 |
| `devices` | | 设备列表（不含令牌）；本机壳那条多一个 `"local":true` |
| `revoke` | `device_id` | |
| `injector` | `mode`：`post` 或 `record` | `record` 模式下不向系统发任何事件，只记入内存环形缓冲（最多 5000 条） |
| `ax.request` | | 弹系统的辅助功能提示并打开那一页设置，由用户自己勾。返回 `ax`、`asked`；已授权或 `record` 模式不弹，`asked` 为 false |
| `pointer.exclude` | `display`（可选）：显示器 UUID 或 CGDirectDisplayID 字符串，`null` 取消；不带就只查询 | 指针不进这块屏（Thor 下屏）：移动停在其余屏幕边上；光标已被触摸带进去时，下一次移动、点击、滚动、手势从外面最后的位置继续。只剩这一块屏或找不到它时不限制。只放内存。返回 `display`、`active`（现在是否起作用）、`displays`（`id`、`uuid`、`main`、`bounds` = `[x,y,w,h]`） |
| `ayn` | `press`（可选）：`short` 或 `long` | 不带 `press` 只查询，带了当作按了一次（没开 `PD_AYN_KEY` 时回 `off`）。返回 `on`、`status`（注册热键的系统返回值，0 = 成功，没注册为 null）、`shorts`、`longs` |
| `events` | `since`（序号，可选） | 记录的事件列表：`n`、`t`、`kind`、字段 |
| `keystate` | | 每个设备当前按下的键、鼠标键、未收尾的相位 |
| `context` | `bundle_id`、`name` | 当作该应用切到了前台处理（测试用，效果与真实前台切换相同） |
| `panels.reload` | | 重新读取面板目录，返回 `loaded`（id 列表）与 `rejected`（文件名与原因） |
| `touchbar` | | `{"ok":true,"state":"off"|"starting"|"live"|"failed","frames":<已收到帧数>,"last_bytes":<最后一帧 PNG 字节数或 null>,"lit":<最后一帧亮像素数或 null>,"subscribers":<订阅连接数>,"error":<失败原因或 null>}` |

`record` 模式供测试使用。正常运行默认 `post`。另有 `quit`：释放全部设备的按键状态后退出进程。

### 11.0 测试用环境变量

Host 启动时读取，只供测试与并行实例使用，正常运行不设：

| 变量 | 默认 | 含义 |
|---|---|---|
| `PD_DATA_DIR` | `~/Library/Application Support/PocketDeck` | 设备库、设置、证书、控制口都放这里 |
| `PD_PORT` / `PD_CERT_PORT` | 8470 / 8469 | |
| `PD_INJECTOR` | `post` | 启动时的注入模式 |
| `PD_POINTER_EXCLUDE` | 不设 | 启动时的 `pointer.exclude`；不设就不限制 |
| `PD_NO_RTC` | `0` | `1`：机器没有实时时钟，根证书有效期写死（§9）。Thor 上设 |
| `PD_AYN_KEY` | `0` | `1`：接 Thor 的 AYN 键（§15） |
| `PD_PAIRING` | `0` | `1`：菜单里显示局域网接入、配对新设备、已配对设备。手机 App 公开前默认不显示，也不读设置里存的局域网接入 |
| `PD_LAN` | 读设置 | `1`/`0` 覆盖局域网接入 |
| `PD_PAIR_CODE_SEC` / `PD_PAIR_CONFIRM_SEC` / `PD_LEASE_IDLE_SEC` / `PD_DEDUP_SEC` / `PD_IDLE_SEC` | 120 / 60 / 5 / 60 / 6 | 时限 |
| `PD_NO_UI` | `0` | `1` 时不建菜单栏与窗口，配对确认只能走控制口 |
| `PD_TB_FAKE` | `0` | `1` 时不建 Touch Bar 模拟器，有订阅时每 500 ms 生成一张测试画面（§12），走同一条发送路径 |

`PocketDeck ctl` 的退出码：Host 回 `{"ok":true,…}` 时为 0，`{"ok":false,"error":…}` 时为 1，连不上控制口时为 2。

### 11.1 事件记录格式

`events` 返回 `{"ok":true,"events":[…],"next":<下一个序号>}`。每条事件都有 `n`（从 1 递增）、`t`（Host 毫秒时间戳）、`device`、`kind`。`post` 模式下同样记录，内容与 `record` 模式一致，区别只在是否真正发给系统。

| kind | 字段 | 来源 |
|---|---|---|
| `move` | `dx`、`dy`（收到的值，未裁剪）、`drag`（`null`/`left`/`right`） | `input.pointer move` |
| `button` | `button`、`down`、`clicks`（Host 算出的连击数） | `input.pointer button` |
| `scroll` | `dx`、`dy`、`phase`（`null` 或 b/c/e/mb/mc/me） | `input.pointer scroll` |
| `gesture` | `g`、`phase`、`v`（`smart` 时为 null） | `input.pointer gesture` |
| `key` | `code`、`down`、`mods`（按字母序排列的数组）、`rep` | `input.key`，以及 `shortcut` 展开 |
| `text` | `s` | `input.text` |
| `launch` | `bundle_id` | `action launch` |
| `activate` | `bundle_id` 或 `pid` | `action activate` |
| `system` | `op` | `action system` |
| `touchbar` | `x`、`y`（2170×60 像素坐标，Host 已夹到范围内）、`down` | `touchbar.touch` |

- `shortcut` 记为两条 `key`：主键按下、主键抬起，`mods` 为 `keys` 里的修饰键（同样排序）。
- §5.4 释放补发的事件多一个字段 `"release":true`：按下未抬起的键补 `key down:false`（`mods` 为空），鼠标键补 `button down:false`，未收尾的手指滚动补 `scroll phase:"e"`、惯性补 `phase:"me"`，未收尾的手势补 `gesture phase:"e"`。没有需要补的就不记。
- 被拒绝的消息（缺权限、租约被占、限流）不产生事件。

### 11.2 keystate 格式

`{"ok":true,"devices":{"d_…":{"keys":[<按下的键码，升序>],"buttons":[<"left"/"right">],"scroll":null|"finger"|"momentum","gestures":[<进行中的 g，字母序>]}}}`。没有任何按下状态的设备不列出。

### 11.3 status 格式

`{"ok":true,"ax":<bool>,"lan":<bool>,"port":8470,"devices":<已配对数>,"connections":<已鉴权连接数>,"local_connected":<bool>,"lease":null|"d_…","injector":"post"|"record","pending_pair":<bool>}`

## 12. Touch Bar

Host 用 DFRFoundation 私有接口建一条虚拟 Touch Bar（2170×60 像素，BGRA），把画面转给客户端，把客户端的点按回注。做法、函数签名和坑见 skill `macos-dfr-touchbar`，参考实现是 duo-app `mac/DuoMirror/main.swift` 的 `startTouchBar` / `barPNG` / `barTouch`。

- 订阅：`{"type":"touchbar.subscribe","on":true}`。第一个订阅到来时 Host 才建模拟器，之后一直留着（只在内容变化时出帧，不耗电）。订阅成功后 Host 立刻补发最后一帧（没有帧就不发），以后每次变化发一帧。`on:false` 停发。断开等同 `on:false`。所有已鉴权设备都能订阅，不单列权限。
- 画面帧：WebSocket 二进制帧，内容是 4 字节 ASCII `TBF1` 加一张 PNG（2170×60）。同一时刻向每个订阅连接只发最新一帧：连接的发送缓冲里还有一帧没发完时，新帧替换旧帧，不排队。
- 点按：`{"type":"touchbar.touch","seq":…,"ts":…,"x":1666.0,"y":30.0,"down":true}`，`x`/`y` 是画面像素坐标（0…2170，0…60），Host 夹到范围内后乘 0.5 交给模拟器（模拟器收逻辑点）。手指按下发 `down:true`，滑动中继续发 `down:true` 带新坐标，抬起发 `down:false`。需要 `input` 权限，不受指针租约限制。
- 状态：建模拟器失败（符号缺失、模拟器为空）时向订阅连接发 `{"type":"touchbar.status","state":"failed","error":"<原因>"}`，正常出帧后发一次 `{"type":"touchbar.status","state":"live"}`。
- 释放：订阅连接断开、发 `input.release_all` 时，如果它最后一次点按是 `down:true`，Host 补发一次 `down:false`（坐标用最后一次的）。
- `record` 注入模式下不建模拟器，`touchbar.touch` 只记事件；测试用 `PD_TB_FAKE=1` 让 Host 每 500 ms 生成一张 2170×60 的测试画面（左半白、右半黑，每帧在左上角写递增序号），走同一条发送路径。
- 帧全黑（亮像素为 0）时 Host 照发，同时在日志里记一行 `touchbar: black frame`。macOS 上进程不是前台激活的 GUI 应用时帧会全黑（skill 坑 1）；但 DuoMirror 以 `.accessory` 运行仍出帧，以实测为准。

## 13. 硬件监视

2026-12-23 加，全是新消息类型，v1 的消息和字段不变。没订阅的客户端收不到任何新东西；新客户端连老 Host 时，`mon.subscribe` 得到 `error unknown_type`，忽略即可，继续用 `sys`。

`{"type":"mon.subscribe","on":true}` 之后 Host 每秒发一条 `mon`（第一条约 0.3 秒后），`on:false` 或断开停止。Thor 上的读数来自只读 sysctl `kern.thor_telemetry`，读它会让内核开始采样，所以没有任何连接订阅时 Host 一次都不读。

```json
{"type":"mon","platform":"thor","telemetry":"ok","ts":1766000000000,
 "cpu":0.28,"cores":[{"id":0,"cluster":0,"load":0.36,"reserved":false}],
 "clocks":[{"mhz":1555,"vote_mhz":2016}],
 "mem":{"total":1.7e10,"used":8e9,"compressed":9e8,"swap":0},
 "net":{"rx":3355443,"tx":157286,"ifs":["en0"]},
 "thermal":1,"throttle":1,"temps":[{"id":"cpu0-2","c":66.1}],
 "gpu":{"busy_est":0.42,"vote_mhz":475},
 "fan":{"rpm":4260,"duty":58.8,"never_started":false},
 "pace":{"top":{"hz":60,"still":false,"fps":59,"p50":16.7,"p90":17,"max":33.4,"window_s":2},"bottom":null},
 "battery":{"pct":76,"charging":false,"external":false,"mv":3912,"ma":-1610,"temp":31.25},
 "power":{"est_w":6.3,"basis":"battery"},"volume":{"level":0.5,"muted":false},
 "pending":[],"missing":["pace_bottom"]}
```

- 顶层键总是齐的。没有来源的值是 `null`，任何一层都一样；`0` 就是读到了 0。客户端不许把 `null` 画成 0。
- `platform`：`thor` 或 `mac`。`telemetry`：`ok`、`absent`（没有这个 sysctl）、`refused`（有，但 magic、版本或长度不认）。
- `cores`：Thor 上总是 8 项；macOS 只用 7 个核时 cpu6 为 `reserved:true`、`load:null`。`cluster`：0 = cpu0–2，1 = cpu3–6，2 = cpu7；普通 Mac 为 `null`。`clocks` 按簇排，`mhz` 是实际频率，`vote_mhz` 是请求的频率。
- `mem`、`net` 单位字节、字节每秒。`thermal` 是 `ProcessInfo.thermalState`（0–3），`throttle` 是内核的降频等级（0–4）。
- `temps` 的 `id`：`cpu0-2`、`cpu3-6`、`cpu7`、`cpuss`、`gpu`、`modem`，单位 °C。
- `gpu.busy_est` 是估计值，`gpu.vote_mhz` 是请求的频率，`power.est_w` 是估计值（`basis`：`battery` 按电池放电、`usb` 按 USB 输入、`null` 不知道）。界面要写「估计」「请求」。
- `pace`：毫秒。整项 `null` = 没有来源；`still:true` = 有来源但画面没动，其余为 `null`。`window_s` 是这组数描述的时长。`hz` 是显示器刷新率。
- `battery.ma` 充电为正。普通 Mac 的电池温度没有公开的单位说明，恒为 `null`。
- `volume`：默认输出设备的音量（0–1）。设备没有可调音量时为 `null`，客户端不显示滑块。
- `pending`：刚开始采样、还没攒够的项目。`missing`：Thor 上没有来源的项目，客户端列在「暂无数据源」；普通 Mac 恒为空。取值：`temps`、`fan`、`fan_rpm`、`fan_duty`、`throttle`、`cpu_clock`、`gpu_busy`、`gpu_clock`、`pace_top`、`pace_bottom`、`battery`、`bat_voltage`、`bat_current`、`bat_temp`、`power`。

`{"type":"volume.set","seq":…,"ts":…,"level":0.4}`：设音量，超出 0–1 的夹住。需要 `system` 权限，没有结果消息。事件记录 `kind:"volume"`，字段 `level`。

控制口 `monitor` 返回 `{"ok":true,"active":<正在采样>,"subscribers":<订阅连接数>,"reads":<读遥测的累计次数>}`。测试用环境变量 `PD_TELEMETRY_FILE`：从这个文件读结构体，代替 sysctl。

## 14. 键盘状态

2026-12-23 加，全是新消息类型。老 Host 对 `kbd.subscribe` 回 `error unknown_type`，客户端就不显示切换输入法的键。

`{"type":"kbd.subscribe","on":true,"focus":true}`：`focus` 可省，默认 `false`。之后 Host 在变化时发：

```json
{"type":"kbd","ime":{"id":"com.apple.inputmethod.SCIM.ITABC","name":"拼音 - 简体","short":"拼音","count":2},"editing":true}
```

- `ime`：当前输入法，`count` 是可切换的总数。还没读到时为 `null`。
- `editing`：前台应用的焦点是不是在文字框里。没要 `focus`、Host 没有辅助功能授权或还不知道时为 `null`，客户端不动。离开文字框要稳定 0.16 秒才报 `false`。Host 只读辅助功能属性，不改焦点。
- 没有连接订阅时 Host 不观察。

`{"type":"ime.next","seq":…,"ts":…}`：换到下一个输入法，需要 `input` 权限，没有结果消息；换成功后会收到新的 `kbd`。事件记录 `kind:"ime"`。

控制口 `focus`（`editing`: 布尔）：测试用，假装焦点变了。

## 15. AYN 键

2026-12-24 加，只在 Thor 上用，`PD_AYN_KEY=1` 才启用。内核 `thor-ayn=1` 把 AYN 键发成 Ctrl+Opt+Cmd+F13 的真实按下和抬起，Host 用 `RegisterEventHotKey` 接。

- 0.45 秒内松开是短按：向 Dock 发 `com.apple.launchpad.toggle`，开关应用总览。事件记录 `device:"ayn"`、`kind:"system"`、`op:"launchpad_toggle"`；客户端发不了这个 `op`。
- 按住满 0.45 秒是长按，不等松手：Host 只向本机壳（`"local":true`）发 `{"type":"deck.toggle"}`。壳收起或放出下屏面板，不激活自己。收起时取消 `pointer.exclude`，放出时重新设。老的壳忽略这条消息。

2026-12-30 起 Thor 包默认开。下屏的三指、四指滑动由 macOS 自己处理，本机壳（platform `macos`）不再为它们发 `action.invoke`；手机照旧发。

## 16. 手柄

2026-12-25 加，只在 Thor 上用，`PD_PAD=1` 才启用，要内核 `thor-pad=4`。Host 从 `kern.thor_pad` 读手柄，用 `kern.thor_pad_ctl` 告诉内核键位和模式。桌面模式下游戏看到的手柄是静止的；Host 每 0.5 秒续一次，停 2 秒内核就把手柄还给游戏。

Host 只向本机壳发，鉴权后和变化时：

```json
{"type":"pad","desktop":false,"layout":"label","refused":false}
```

- `desktop`：手柄是否在控制 Mac。`layout`：游戏里的键位，`label` 印着 A 的键当 A（默认，下 B、右 A、左 Y、上 X，与 Thor 210 版起的内核一致），`position` 下方的键当 A。桌面模式总是按印的字。
- `refused`：刚才要进桌面模式，因为没有辅助功能授权没进。
- `{"type":"pad.set","desktop":true,"layout":"position"}`：两个字段都可省，需要 `input` 权限。`layout` 存在 settings.json 的 `pad_position`，模式不存。
- `{"type":"deck.page","page":"keyboard"}`：手柄 Y 键，壳打开键盘页，已经在就回原来的页。
- 控制口 `pad`：`desktop`、`layout` 可选。返回 `on`、`present`、`desktop`、`layout`、`buttons`、`frames`。

事件记录的 `device` 是 `pad`。

## 17. 性能档

2026-12-29 加，只在 Thor 上用，要内核有 `kern.thor_perf_mode`（0 平衡、1 安静、2 性能）。它只管 CPU、GPU 频率和风扇，不改亮度和 Wi-Fi，也不跟低电量模式走。

- Host 只向本机壳发，鉴权后和变化时：`{"type":"perf","mode":"balanced","failed":false}`。`mode`：`quiet`、`balanced`、`performance`，没有接口时为 null。`failed`：刚才没切成。
- `{"type":"perf.set","mode":"quiet"}`：需要 `system` 权限。选择存在 settings.json 的 `perf_mode`，Host 启动后写回内核。

## 18. 语言

2026-12-31 加。界面默认英文，壳和 Host 各有一份翻译表：`apple/Sources/DeckCore/Resources/locales/<代码>.json`、`host/locales/<代码>.json`。加一种语言就各加一个文件；没翻的显示英文。

- `{"type":"lang.set","lang":"zh-Hans"}`：壳改了语言后发，断线时改的等重连再发。Host 只认本机壳（`"local":true`）发来的，别的客户端发来不改。不认识的代码不改。选择存在 settings.json 的 `language`，默认 `en`。
- 改完 Host 用新语言发一条 `panel.patch`（`strip`、`deck`）。内置面板的名称跟着翻译，用户自己的面板照原文发。
- `error` 消息里的文字固定英文，客户端按 `code` 显示自己的提示。
