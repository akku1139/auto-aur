# shellcheck shell=bash
#
# repo-data ブランチへの publish を、他シャードと同時に走っても通るようにリトライする。
#
# 1 回の試行の中身は scripts/publish_attempt.sh（別プロセス。set -e を有効に保つため）。
# 失敗したら少し待ってやり直す。update_repo_data.py は毎回 origin/repo-data を
# 取り直してから再実行するので、他シャードの mapping エントリを消さずに自分の分を足せる。
#
# 使い方:
#   source scripts/publish.sh
#   publish_repo_data <pkgbase> <release_dir> <release_tag> [attempts]
#
# 成功すると、push した repo-data のコミット SHA が
# REPO_DATA_TARGET_SHA（既定 repo-data-target.txt）に書かれる。
#
# 上書き可能な環境変数（テスト用）:
#   PUBLISH_ATTEMPT_SCRIPT=scripts/publish_attempt.sh
#   PREPARED_LOCK=prepared-lock.json
#   REPO_DATA_TARGET_SHA=repo-data-target.txt

publish_repo_data() {
  local pkgbase="$1"
  local release_dir="$2"
  local release_tag="$3"
  local attempts="${4:-10}"
  local attempt_script="${PUBLISH_ATTEMPT_SCRIPT:-scripts/publish_attempt.sh}"
  local prepared_lock="${PREPARED_LOCK:-prepared-lock.json}"
  local target_sha="${REPO_DATA_TARGET_SHA:-repo-data-target.txt}"
  local attempt

  if [ ! -f "$prepared_lock" ]; then
    echo "publish_repo_data: prepared lock.json not found: $prepared_lock" >&2
    return 1
  fi
  if [ ! -f "$attempt_script" ]; then
    echo "publish_repo_data: $attempt_script not found" >&2
    return 1
  fi

  rm -f "$target_sha"

  for attempt in $(seq 1 "$attempts"); do
    if REPO_DATA_TARGET_SHA="$target_sha" bash -euo pipefail "$attempt_script" "$pkgbase" "$release_dir" "$release_tag"; then
      return 0
    fi
    echo "::warning::repo-data publish for $pkgbase failed (attempt $attempt/$attempts), retrying"
    sleep $(( attempt * 3 + RANDOM % 5 ))
  done

  echo "publish_repo_data: giving up on $pkgbase after $attempts attempts" >&2
  return 1
}
