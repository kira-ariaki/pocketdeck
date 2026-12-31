#!/bin/bash
# Mac 上跑：编译 Host 和下屏壳，组装 Thor 的 addon 内容到 thor/build/pack/（PocketDeck/、LaunchAgents/、SHA256SUMS）。
# 用固定证书签名（thor/pack/signing.sh），辅助功能授权认证书，换包不该作废（Thor 上还没验证）。
# 每次都在固定路径里从零编：产物里有跟路径有关的 UUID，路径不变，同一份源码的 CDHash 才不变。
set -euo pipefail
cd "$(dirname "$0")/.."
REPO=$PWD OUT=$PWD/thor/build/pack SRC=/private/tmp/pd-thor-pack-src
[ -e "${PD_SIGN_DIR:-$HOME/Library/Application Support/pocketdeck-signing}" ] || thor/pack/signing.sh init
rm -rf "$SRC" "$OUT"; mkdir -p "$SRC" "$OUT/PocketDeck" "$OUT/LaunchAgents"
trap 'rm -rf "$SRC"' EXIT
rsync -a --exclude .build --exclude build --exclude .git host apple thor protocol panels "$SRC/"
(cd "$SRC/host" && env -u PD_SIGN_ID ./build.sh)
(cd "$SRC/thor" && ./build.sh)
cp -R "$SRC/host/build/PocketDeck.app" "$SRC/thor/build/PocketDeckThor.app" "$OUT/PocketDeck/"
for a in PocketDeck:me.ariaki.pocketdeck PocketDeckThor:me.ariaki.pocketdeck.thor; do
  n=${a%%:*} app=$OUT/PocketDeck/${a%%:*}.app; b=$app/Contents/MacOS/$n
  # 编译机工具链的查找路径，Thor 上没有
  otool -l "$b" | sed -n 's/^ *path \(.*\) (offset .*/\1/p' | sort -u | while read -r r; do
    case $r in /usr/lib/swift|@loader_path) ;; *) install_name_tool -delete_rpath "$r" "$b" 2>/dev/null ;; esac; done
  strip -x "$b" 2>/dev/null
  "$REPO/thor/pack/signing.sh" sign "${a#*:}" "$app"
done
install -m 755 thor/pack/health.sh "$OUT/PocketDeck/health.sh"
# 监控页用到的第三方代码要求随包带上声明和许可证
install -m 644 NOTICE "$OUT/PocketDeck/NOTICE"
cp -R LICENSES "$OUT/PocketDeck/LICENSES"
install -m 644 thor/pack/*.plist "$OUT/LaunchAgents/"
find "$OUT" -type f ! -perm -100 -exec chmod 644 {} +
xattr -cr "$OUT"
(cd "$OUT" && find PocketDeck LaunchAgents -type f | LC_ALL=C sort | xargs shasum -a 256 > SHA256SUMS)
for n in PocketDeck PocketDeckThor; do echo "$n $(codesign -dvvv "$OUT/PocketDeck/$n.app" 2>&1 | grep '^CDHash=')"; done
echo "built $OUT"
