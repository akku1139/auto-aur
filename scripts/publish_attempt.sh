#!/bin/bash
#
# repo-data ブランチ更新の 1 回分の試行。
#
# 複数のビルドジョブ（シャード）が並列に publish すると git push が
# non-fast-forward で弾かれる。update_repo_data.py は mapping.json（現在の
# repo-data の状態）を読み書きするので、単に push を再試行するだけでは足りない:
# 他シャードが入れた mapping エントリを保持したまま自分の分を足す必要がある。
#
# そこで 1 回の試行を「origin/repo-data を取り直す → lock.json を prepare の版に
# 戻す → update_repo_data.py を再実行 → commit → push」にする。弾かれたら
# publish.sh が最初からやり直す。
#
# 注意: git reset --hard で repo-data/lock.json が古い版に戻るため、
# PREPARED_LOCK（prepare ジョブが生成した lock.json）を毎回適用し直す。
# これが無いと update_repo_data.py が mapping に古い version を書き、
# lock から消えたパッケージの掃除も誤判定する。
#
# このファイルは publish.sh から `bash -euo pipefail` の別プロセスとして
# 呼ばれる。bash の set -e は「if の条件や || の左辺のサブシェル/関数」では
# 無効になるため、失敗時に確実に止まるよう別プロセスにしている。
#
# 使い方: publish_attempt.sh <pkgbase> <release_dir> <release_tag>
# 環境変数（テスト用に上書き可能）:
#   REPO_DATA_DIR=repo-data
#   PREPARED_LOCK=prepared-lock.json
#   UPDATE_SCRIPT=scripts/update_repo_data.py
#   MISSING_PACKAGES=missing_packages.txt
#   REPO_DATA_TARGET_SHA=repo-data-target.txt  (push した repo-data コミットの SHA を書く)
# （どちらも呼び出し時のカレントディレクトリ = ワークスペースルート基準）
set -euo pipefail

pkgbase="${1:?pkgbase}"
release_dir="${2:?release_dir}"
release_tag="${3:?release_tag}"

repo_data="$(realpath "${REPO_DATA_DIR:-repo-data}")"
prepared_lock="$(realpath "${PREPARED_LOCK:-prepared-lock.json}")"
update_script="$(realpath "${UPDATE_SCRIPT:-scripts/update_repo_data.py}")"
missing_packages="$(realpath -m "${MISSING_PACKAGES:-missing_packages.txt}")"
target_sha_file="$(realpath -m "${REPO_DATA_TARGET_SHA:-repo-data-target.txt}")"
release_dir="$(realpath "$release_dir")"

cd "$repo_data"

git fetch --quiet origin repo-data
git reset --hard -q FETCH_HEAD

# reset で戻った lock.json を prepare の版に戻す（毎回必要）
cp "$prepared_lock" lock.json

python3 "$update_script" \
  --mapping mapping.json \
  --new-packages "$release_dir" \
  --release-tag "$release_tag" \
  --db-output repo/auto-aur/x86_64/auto-aur.db.tar.gz \
  --redirects _redirects \
  --gpg-key "${KEY_ID:-}" \
  --remove-packages "$missing_packages" \
  --pkgbase "$pkgbase"

cp ../scripts/index.html .
cp ../scripts/404.html .

ln -sf auto-aur.db.tar.gz.sig repo/auto-aur/x86_64/auto-aur.db.sig
ln -sf auto-aur.files.tar.gz.sig repo/auto-aur/x86_64/auto-aur.files.sig

git -c user.name="github-actions[bot]" \
    -c user.email="github-actions[bot]@users.noreply.github.com" \
    add -A
# 「変更なし」だけを許容する。commit の失敗（フック・エラー等）は握り潰さず失敗させる。
if ! git diff --cached --quiet; then
  git -c user.name="github-actions[bot]" \
      -c user.email="github-actions[bot]@users.noreply.github.com" \
      commit -m "Update repo-data for $pkgbase"
fi
git push --quiet origin HEAD:repo-data

# push したコミットの SHA。build.yml はこのコミットに release のタグを付ける
# （release が指す repo-data の状態と mapping.json の release_tag を一致させる）。
git rev-parse HEAD > "$target_sha_file"
