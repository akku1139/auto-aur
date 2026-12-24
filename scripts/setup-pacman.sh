#!/bin/bash
#
# 外側コンテナ（prepare / build ジョブ）の pacman をセットアップし、渡された
# パッケージをインストールする。prepare と build の両方がこれを使う。
#
# ★ このファイルが登録するリポジトリ集合は lock.json の依存辺を決める ★
# scripts/common.py の is_in_repositories() は pacman の sync DB にある
# パッケージ名 + provides を見て「リポジトリで満たされる依存」を落とす。
# なので prepare と build でリポジトリ集合が食い違うと lock.json の deps が変わる:
# chaotic-aur を登録しないと、chaotic 側が provides している名前
# （例: swift-language ← chaotic の swift-bin、nvidia-580xx-utils、trousers）が
# 「AUR 由来のビルド対象」に化けて、余分なビルドが増え、PKGBUILD 次第では
# 偽の循環依存になる（swift-language は makedepends に自分自身を書いている）。
# 以前 prepare から chaotic-aur を外して実際にこれで落ちた（run 51632488364）。
#
# 使い方: setup-pacman.sh <pacman -S に渡すパッケージ...>
set -euo pipefail

pacman-key --init
pacman-key --recv-key 3056513887B78AEB --keyserver keyserver.ubuntu.com
pacman-key --lsign-key 3056513887B78AEB
pacman --noconfirm -U "https://cdn-mirror.chaotic.cx/chaotic-aur/chaotic-keyring.pkg.tar.zst" \
                       "https://cdn-mirror.chaotic.cx/chaotic-aur/chaotic-mirrorlist.pkg.tar.zst"
echo -e "[chaotic-aur]\nInclude = /etc/pacman.d/chaotic-mirrorlist" >> /etc/pacman.conf

pacman-key --recv-key b465fd29d2ea44cc --keyserver keyserver.ubuntu.com
pacman-key --lsign-key b465fd29d2ea44cc

pacman -Syu --noconfirm "$@"

# chaotic-aur の sync DB が無いまま update_lock.py を走らせると依存辺が壊れるので、
# ここで気付けるようにしておく（上流に届かない場合は pacman 自体が失敗する）。
if [ "$#" -gt 0 ] && [ ! -f /var/lib/pacman/sync/chaotic-aur.db ]; then
  echo "Error: /var/lib/pacman/sync/chaotic-aur.db is missing." >&2
  echo "chaotic-aur が登録されていないと lock.json の依存解決が変わる（scripts/common.py の is_in_repositories）。" >&2
  exit 1
fi
