#!/bin/bash
# Rex 上で、ブランチ用の作業場所を用意する。git wt でブランチと worktree を作り、いま動いているタブの名前をブランチ名に変える。
# Rex の CLI では、タブを window と呼ぶ。
#
# usage: rex-worktree.sh <branch> [<start-point>]
#
# 出力の最後の行は「worktree: <path>」。
set -euo pipefail

die() { echo "rex-worktree: $*" >&2; exit 1; }

branch=${1:-}
start=${2:-}

[ -n "${branch}" ] || die "ブランチ名を渡してください"
command -v rex >/dev/null || die "rex コマンドが見つかりません"
command -v git-wt >/dev/null || die "git-wt コマンドが見つかりません"
git rev-parse --show-toplevel >/dev/null 2>&1 || die "git リポジトリの中で実行してください"

# Rex 上で動いているか。REX_BLOCK が Rex サーバ上で生きているブロックを指すときだけ、
# rex whoami が session_id を返す(閉じたブロックの ID が残っているだけなら null)
rex whoami --json 2>/dev/null | python3 -c '
import json, sys
try:
    sid = json.load(sys.stdin).get("session_id")
except ValueError:
    sid = None
sys.exit(0 if sid else 1)
' || die "Rex 上で動いていません(rex whoami が session_id を返しません)。何も作らずに止めます"

# git-wt は作った worktree のパスを標準出力の最後の行に出す(git と hook の出力は標準エラー)
if [ -n "${start}" ]; then
  out=$(git wt --nocd "${branch}" "${start}")
else
  out=$(git wt --nocd "${branch}")
fi
wt=$(printf '%s\n' "${out}" | tail -1)
[ -d "${wt}" ] || die "worktree のパスを読み取れませんでした: ${wt}"

# WINDOW を省くと、REX_BLOCK を含むタブ(いまのタブ)の名前を変える
rex window rename "${branch}" >/dev/null
echo "tab: ${branch} (いまのタブの名前を変えました)"
echo "branch: ${branch}"
echo "worktree: ${wt}"
