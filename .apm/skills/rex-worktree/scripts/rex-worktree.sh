#!/bin/bash
# Rex 上で、ブランチ用の作業場所(git wt の worktree と、ブランチ名の Rex のタブ)を用意する。
# Rex の CLI では、タブを window と呼ぶ。
#
# usage:
#   rex-worktree.sh here <branch> [<start-point>]
#       worktree を作り、いま動いているタブの名前をブランチ名に変える(手動)
#   rex-worktree.sh new [--prompt-file FILE] [--agent CMD] <branch> [<start-point>]
#       worktree を作り、いまのセッションにブランチ名のタブを新しく作って、そこでエージェントを起動する(自動)
#       --prompt-file  エージェントに最初に渡す指示のファイル
#       --agent        起動するコマンド(既定 claude)。空文字ならシェルだけ用意する
#
# 出力の最後の行は「worktree: <path>」。
set -euo pipefail

die() { echo "rex-worktree: $*" >&2; exit 1; }

mode=${1:-}
[ "$mode" = here ] || [ "$mode" = new ] || die "1 つ目の引数は here か new にしてください"
shift

prompt_file=""
agent="claude"
while [ $# -gt 0 ]; do
  case "$1" in
    --prompt-file) prompt_file=$2; shift 2 ;;
    --agent) agent=$2; shift 2 ;;
    --) shift; break ;;
    -*) die "知らないオプション: $1" ;;
    *) break ;;
  esac
done
branch=${1:-}
start=${2:-}

[ -n "${branch}" ] || die "ブランチ名を渡してください"
command -v rex >/dev/null || die "rex コマンドが見つかりません"
command -v git-wt >/dev/null || die "git-wt コマンドが見つかりません"
git rev-parse --show-toplevel >/dev/null 2>&1 || die "git リポジトリの中で実行してください"

# Rex 上で動いているか。REX_BLOCK が Rex サーバ上で生きているブロックを指すときだけ、
# rex whoami が session_id を返す(閉じたブロックの ID が残っているだけなら null)。
# Rex 上なら、いまのタブ(Rex の CLI では window)が属するセッションの ID を出す
current_session() {
  rex whoami --json 2>/dev/null | python3 -c '
import json, sys
try:
    sid = json.load(sys.stdin).get("session_id")
except ValueError:
    sid = None
if not sid:
    sys.exit(1)
print(sid)
'
}

tab_exists() {
  rex window ls -s "$1" --json | python3 -c '
import json, sys
label = sys.argv[1]
sys.exit(0 if any(w.get("label") == label for w in json.load(sys.stdin)["windows"]) else 1)
' "$2"
}

make_worktree() {
  # git-wt は作った worktree のパスを標準出力の最後の行に出す(git と hook の出力は標準エラー)
  local out
  if [ -n "${start}" ]; then
    out=$(git wt --nocd "${branch}" "${start}")
  else
    out=$(git wt --nocd "${branch}")
  fi
  printf '%s\n' "${out}" | tail -1
}

sid=$(current_session) || die "Rex 上で動いていません(rex whoami が session_id を返しません)。何も作らずに止めます"

case "${mode}" in
  here)
    wt=$(make_worktree)
    [ -d "${wt}" ] || die "worktree のパスを読み取れませんでした: ${wt}"
    # WINDOW を省くと、REX_BLOCK を含むタブ(いまのタブ)の名前を変える
    rex window rename "${branch}" >/dev/null
    echo "tab: ${branch} (いまのタブの名前を変えました)"
    ;;
  new)
    if tab_exists "${sid}" "${branch}"; then
      die "いまのセッションに「${branch}」というタブがすでにあります。作り直さずに止めます"
    fi
    if [ -n "${prompt_file}" ] && [ ! -f "${prompt_file}" ]; then
      die "指示のファイルがありません: ${prompt_file}"
    fi
    wt=$(make_worktree)
    [ -d "${wt}" ] || die "worktree のパスを読み取れませんでした: ${wt}"
    # いまのセッションに、ブランチ名のタブを worktree の中で作る。新しいタブが表示中のタブになる
    wid=$(rex window new -s "${sid}" "${branch}" -c "${wt}" --json | python3 -c 'import json, sys; print(json.load(sys.stdin)["window_id"])')
    if [ -n "${agent}" ]; then
      # シェルに打ち込んで起動する。エージェントを終えても、そのタブにはシェルが残る
      if [ -n "${prompt_file}" ]; then
        cmd="${agent} \"\$(cat $(printf '%q' "${prompt_file}"))\""
      else
        cmd="${agent}"
      fi
      rex send -s "${sid}" -w "${wid}" "${cmd}"
      rex send-key -s "${sid}" -w "${wid}" enter
    fi
    echo "tab: ${branch} (${wid})"
    ;;
esac
echo "branch: ${branch}"
echo "worktree: ${wt}"
