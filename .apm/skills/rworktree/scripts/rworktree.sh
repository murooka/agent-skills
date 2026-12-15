#!/bin/bash
# Rex 上で、ブランチ用の作業場所を用意する。git wt でブランチと worktree を作り、いま動いているタブの名前をブランチ名に変える。
# Rex の CLI では、タブを window と呼ぶ。
#
# usage: rworktree.sh <branch> [<start-point>]
#   <start-point> を省くと、origin を fetch して origin の既定のブランチ(ふつうは origin/main)から作る
#
# 出力の最後の行は「worktree: <path>」。
set -euo pipefail

die() { echo "rworktree: $*" >&2; exit 1; }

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

# 起点の指示が無く、ブランチもまだ無ければ、origin を fetch して origin の既定のブランチ(ふつうは origin/main)から作る。
# 起点に origin/… を渡されたときも、古い状態から作らないように先に fetch する。
# すでにあるブランチは、起点を渡すと git wt が止まるので、起点を足さずにそのまま使う
if [ -z "${start}" ] && git show-ref --verify --quiet "refs/heads/${branch}"; then
  :
else
  case "${start}" in
    ""|origin/*)
      git remote get-url origin >/dev/null 2>&1 || die "remote の origin がありません。起点を 2 つ目の引数に渡してください"
      git fetch --quiet origin || die "git fetch origin に失敗しました。起点を 2 つ目の引数に渡せば、fetch せずに作れます"
      ;;
  esac
  if [ -z "${start}" ]; then
    start=$(git symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null || echo origin/main)
  fi
  git rev-parse --verify --quiet "${start}^{commit}" >/dev/null || die "起点の ${start} が見つかりません"
fi
# git-wt は作った worktree のパスを標準出力の最後の行に出す(git と hook の出力は標準エラー)。
# origin/… から作ると git は新しいブランチの追跡先を origin/main にし、git push が main に向いてしまうので、追跡先を付けない
if [ -n "${start}" ]; then
  out=$(git -c branch.autoSetupMerge=false wt --nocd "${branch}" "${start}")
else
  out=$(git -c branch.autoSetupMerge=false wt --nocd "${branch}")
fi
wt=$(printf '%s\n' "${out}" | tail -1)
[ -d "${wt}" ] || die "worktree のパスを読み取れませんでした: ${wt}"

# WINDOW を省くと、REX_BLOCK を含むタブ(いまのタブ)の名前を変える
rex window rename "${branch}" >/dev/null
echo "tab: ${branch} (いまのタブの名前を変えました)"
echo "branch: ${branch}"
echo "worktree: ${wt}"
