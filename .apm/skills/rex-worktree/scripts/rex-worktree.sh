#!/bin/bash
# Rex 上で、ブランチ用の作業場所(git wt の worktree と、ブランチ名の Rex セッション)を用意する。
#
# usage:
#   rex-worktree.sh here <branch> [<start-point>]
#       worktree を作り、いま動いている Rex セッションの名前をブランチ名に変える(手動)
#   rex-worktree.sh new [--prompt-file FILE] [--agent CMD] <branch> [<start-point>]
#       worktree を作り、ブランチ名の Rex セッションを新しく作って、そこでエージェントを起動する(自動)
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
# rex whoami が session_id を返す(閉じたブロックの ID が残っているだけなら null)
in_rex() {
  rex whoami --json 2>/dev/null | python3 -c '
import json, sys
try:
    sys.exit(0 if json.load(sys.stdin).get("session_id") else 1)
except ValueError:
    sys.exit(1)
'
}

session_exists() {
  rex ls --json | python3 -c '
import json, sys
label = sys.argv[1]
sys.exit(0 if any(s.get("label") == label for s in json.load(sys.stdin)["sessions"]) else 1)
' "$1"
}

make_worktree() {
  # git-wt は作った worktree のパスを標準出力の最後の行に出す(git と hook の出力は標準エラー)
  local out
  if [ -n "$start" ]; then
    out=$(git wt --nocd "${branch}" "$start")
  else
    out=$(git wt --nocd "${branch}")
  fi
  printf '%s\n' "$out" | tail -1
}

in_rex || die "Rex 上で動いていません(rex whoami が session_id を返しません)。何も作らずに止めます"

case "$mode" in
  here)
    wt=$(make_worktree)
    [ -d "${wt}" ] || die "worktree のパスを読み取れませんでした: ${wt}"
    rex session rename "${branch}" >/dev/null
    echo "session: ${branch} (いまのセッションの名前を変えました)"
    ;;
  new)
    if session_exists "${branch}"; then
      die "Rex に「${branch}」というセッションがすでにあります。作り直さずに止めます"
    fi
    if [ -n "${prompt_file}" ] && [ ! -f "${prompt_file}" ]; then
      die "指示のファイルがありません: ${prompt_file}"
    fi
    wt=$(make_worktree)
    [ -d "${wt}" ] || die "worktree のパスを読み取れませんでした: ${wt}"
    sid=$(rex new "${branch}" -c "${wt}" --json | python3 -c 'import json, sys; print(json.load(sys.stdin)["session_id"])')
    if [ -n "$agent" ]; then
      # シェルに打ち込んで起動する。エージェントを終えても、そのセッションにはシェルが残る
      if [ -n "${prompt_file}" ]; then
        cmd="$agent \"\$(cat $(printf '%q' "${prompt_file}"))\""
      else
        cmd="$agent"
      fi
      rex send -s "${sid}" "$cmd"
      rex send-key -s "${sid}" enter
    fi
    echo "session: ${branch} (${sid})"
    ;;
esac
echo "branch: ${branch}"
echo "worktree: ${wt}"
