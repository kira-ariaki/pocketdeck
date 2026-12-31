#!/bin/bash
# Mac 上跑。Thor 包的固定签名：自签证书放在独立钥匙串里，辅助功能授权认证书和 bundle id，不认程序哈希。
#   signing.sh init            第一次：生成证书和钥匙串。已有就拒绝，换证书等于授权作废
#   signing.sh sign ID APP     用证书签 APP，签完核对指纹。没有证书就报错，不退回 ad-hoc
# 私钥只在 $DIR（0700），不进仓库，不进包。自己备份好，丢了就只能换证书、重新授权。
# 每个人用自己的证书；thor/pack.sh 第一次运行时会自动 init。
set -euo pipefail
DIR=${PD_SIGN_DIR:-$HOME/Library/Application Support/pocketdeck-signing}
KC=$DIR/signing.keychain-db; PW=$DIR/keychain-password
fp() { /usr/bin/openssl x509 -in "$DIR/cert.pem" -noout -fingerprint -sha1 | cut -d= -f2 | tr -d : | tr A-F a-f; }

case ${1:-} in
init)
  [ ! -e "$DIR" ] || { echo "signing: $DIR already exists, not replaced" >&2; exit 1; }
  umask 077; mkdir -p "$DIR"
  /usr/bin/openssl rand -hex 24 > "$PW"
  cat > "$DIR/cert.cnf" <<'C'
[req]
distinguished_name=dn
x509_extensions=v3
prompt=no
[dn]
CN=PocketDeck Thor Signing
[v3]
basicConstraints=critical,CA:false
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
C
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 9000 -config "$DIR/cert.cnf" -keyout "$DIR/key.pem" -out "$DIR/cert.pem" 2>/dev/null
  /usr/bin/openssl pkcs12 -export -inkey "$DIR/key.pem" -in "$DIR/cert.pem" -out "$DIR/identity.p12" -passout "file:$PW" -name "PocketDeck Thor Signing"
  security create-keychain -p "$(cat "$PW")" "$KC"
  security set-keychain-settings "$KC"
  security unlock-keychain -p "$(cat "$PW")" "$KC"
  security import "$DIR/identity.p12" -k "$KC" -P "$(cat "$PW")" -T /usr/bin/codesign >/dev/null
  security set-key-partition-list -S apple-tool:,apple: -s -k "$(cat "$PW")" "$KC" >/dev/null 2>&1
  rm "$DIR/key.pem" "$DIR/cert.cnf"
  fp ;;
sign)
  id=$2 app=$3
  [ -e "$KC" ] || { echo "signing: no ${KC}. Restore it from a backup, or run $0 init; a new certificate needs a new Accessibility grant" >&2; exit 1; }
  want=$(fp)
  [ ${#want} = 40 ] || { echo "signing: cannot read the certificate fingerprint" >&2; exit 1; }
  # codesign 只在搜索列表里找证书，签名期间临时加进去，退出时还原
  old=(); while IFS= read -r l; do l=${l#*\"}; old+=("${l%\"*}"); done < <(security list-keychains -d user)
  trap 'security list-keychains -d user -s "${old[@]}"' EXIT
  security unlock-keychain -p "$(cat "$PW")" "$KC"
  security list-keychains -d user -s "${old[@]}" "$KC"
  codesign --force --sign "$want" --keychain "$KC" --timestamp=none --pagesize 4096 --identifier "$id" "$app"
  codesign --verify --strict -R="identifier \"$id\" and certificate leaf = H\"$want\"" "$app" ;;
*) echo "usage: $0 init | sign ID APP" >&2; exit 2 ;;
esac
