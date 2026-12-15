#!/bin/bash
# rtask のオーケストレーターが使う道具。Rex の同じタブに、実装役(claude)とレビュー役(agy)の pane を開き、
# 指示を渡し、報告のファイルができるのを待つ。Rex の CLI では、タブを window、pane を block と呼ぶ。
#
# usage:
#   rtask.sh setup <branch> [<start-point>]
#       git wt で worktree を作り、いまのタブの名前をブランチ名に変え、worktree に .rtask/ を用意する
#       <start-point> を省くと、origin を fetch して origin の既定のブランチ(ふつうは origin/main)から作る
#   rtask.sh launch <worktree> impl|review <request-file>
#       pane を開いてエージェントを起動し、指示のファイルを読むよう頼む
#       impl はオーケストレーターの右に claude を、review は impl の下に agy を開く
#   rtask.sh send <worktree> impl|review <request-file>
#       開いている pane のエージェントに、指示のファイルを読むよう頼む
#   rtask.sh wait <worktree> impl|review <report-file> [--timeout SEC]
#       報告のファイルができて書き終わるまで待つ
#       終了コード: 0 = できた、2 = pane が閉じた、124 = 時間切れ(既定 600 秒)
#   rtask.sh peek <worktree> impl|review [LINES]
#       pane の画面の末尾を表示する
#
# <request-file> と <report-file> は worktree からの相対パス(例: .rtask/impl-request-1.md)でも絶対パスでもよい。
set -euo pipefail

die() { echo "rtask: $*" >&2; exit 1; }

STATE=.rtask

# Rex 上で動いているか。REX_BLOCK が生きているブロックを指すときだけ、rex whoami が session_id を返す
require_rex() {
  command -v rex >/dev/null || die "rex コマンドが見つかりません"
  rex whoami --json 2>/dev/null | python3 -c '
import json, sys
try:
    sid = json.load(sys.stdin).get("session_id")
except ValueError:
    sid = None
sys.exit(0 if sid else 1)
' || die "Rex 上で動いていません(rex whoami が session_id を返さない)。何もせずに止めます"
}

abs_path() {
  local wt=$1 p=$2
  case "${p}" in
    /*) printf '%s\n' "${p}" ;;
    *) printf '%s/%s\n' "${wt}" "${p}" ;;
  esac
}

block_of() {
  local wt=$1 role=$2 f
  f="${wt}/${STATE}/${role}.block"
  [ -f "${f}" ] || die "${role} の pane はまだ開いていません(${f} がない)。launch を先に実行してください"
  cat "${f}"
}

block_alive() {
  rex block inspect "$1" >/dev/null 2>&1
}

check_role() {
  [ "$1" = impl ] || [ "$1" = review ] || die "役割は impl か review にしてください: $1"
}

pointer() {
  printf '%s を読んで、その指示に従ってください。' "$1"
}

cmd=${1:-}
[ -n "${cmd}" ] || die "サブコマンドを渡してください(setup / launch / send / wait / peek)"
shift

case "${cmd}" in
  setup)
    branch=${1:-}; start=${2:-}
    [ -n "${branch}" ] || die "ブランチ名を渡してください"
    require_rex
    command -v git-wt >/dev/null || die "git-wt コマンドが見つかりません"
    git rev-parse --show-toplevel >/dev/null 2>&1 || die "git リポジトリの中で実行してください"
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
    mkdir -p "${wt}/${STATE}"
    # .rtask/ をコミットの対象から外す。info/exclude はリポジトリの中だけの設定で、コミットされない
    exclude="$(git -C "${wt}" rev-parse --path-format=absolute --git-common-dir)/info/exclude"
    mkdir -p "$(dirname "${exclude}")"
    grep -qxF "${STATE}/" "${exclude}" 2>/dev/null || printf '%s/\n' "${STATE}" >> "${exclude}"
    base=$(git -C "${wt}" rev-parse HEAD)
    printf '%s\n' "${base}" > "${wt}/${STATE}/base"
    rex window rename "${branch}" >/dev/null
    echo "tab: ${branch} (いまのタブの名前を変えました)"
    echo "base: ${base}"
    echo "worktree: ${wt}"
    ;;

  launch)
    wt=${1:-}; role=${2:-}; req=${3:-}
    [ -n "${wt}" ] && [ -n "${role}" ] && [ -n "${req}" ] || die "usage: launch <worktree> impl|review <request-file>"
    check_role "${role}"
    require_rex
    req=$(abs_path "${wt}" "${req}")
    [ -f "${req}" ] || die "指示のファイルがありません: ${req}"
    if [ -f "${wt}/${STATE}/${role}.block" ] && block_alive "$(cat "${wt}/${STATE}/${role}.block")"; then
      die "${role} の pane はもう開いています。send を使ってください"
    fi
    # --interactive: pane でも ~/.zshrc などを読ませ、mise などで整えた PATH をユーザーの端末と揃える
    if [ "${role}" = impl ]; then
      [ -n "${REX_BLOCK:-}" ] || die "REX_BLOCK がありません"
      out=$(rex split -b "${REX_BLOCK}" --split=right --focus=false --interactive --label impl -c "${wt}" --json -- \
        claude "$(pointer "${req}")")
    else
      impl=$(block_of "${wt}" impl)
      # agy は信頼していないフォルダで確認画面を出して止まるので、worktree をこのセッションだけ信頼済みにする。
      # レビュー役が使う読み取りの git コマンドは、確認なしで通す
      settings=$(python3 -c '
import json, sys
print(json.dumps({
    "trustedWorkspaces": [sys.argv[1]],
    "permissions": {"allow": ["command(git diff)", "command(git log)", "command(git show)", "command(git status)"]},
}))' "${wt}")
      out=$(rex split -b "${impl}" --split=below --focus=false --interactive --label review -c "${wt}" --json -- \
        agy --settings "${settings}" -i "$(pointer "${req}")")
    fi
    block=$(printf '%s' "${out}" | python3 -c 'import json, sys; print(json.load(sys.stdin)["block_ids"][0])')
    printf '%s\n' "${block}" > "${wt}/${STATE}/${role}.block"
    echo "${role}: ${block}"
    ;;

  send)
    wt=${1:-}; role=${2:-}; req=${3:-}
    [ -n "${wt}" ] && [ -n "${role}" ] && [ -n "${req}" ] || die "usage: send <worktree> impl|review <request-file>"
    check_role "${role}"
    req=$(abs_path "${wt}" "${req}")
    [ -f "${req}" ] || die "指示のファイルがありません: ${req}"
    block=$(block_of "${wt}" "${role}")
    block_alive "${block}" || die "${role} の pane は閉じています(${block})"
    rex send -b "${block}" "$(pointer "${req}")"
    rex send-key -b "${block}" enter
    echo "sent to ${role}: ${req}"
    ;;

  wait)
    wt=${1:-}; role=${2:-}; report=${3:-}
    [ -n "${wt}" ] && [ -n "${role}" ] && [ -n "${report}" ] || die "usage: wait <worktree> impl|review <report-file> [--timeout SEC]"
    check_role "${role}"
    timeout=600
    if [ "${4:-}" = --timeout ]; then timeout=${5:?--timeout に秒数を渡してください}; fi
    report=$(abs_path "${wt}" "${report}")
    block=$(block_of "${wt}" "${role}")
    start_ts=$(date +%s)
    last=""
    while :; do
      if [ -f "${report}" ]; then
        # 書きかけを読まないよう、大きさと更新時刻が 5 秒変わらなくなるまで待つ
        now=$(stat -f '%z %m' "${report}" 2>/dev/null || stat -c '%s %Y' "${report}")
        if [ "${now}" = "${last}" ]; then
          echo "ready: ${report}"
          exit 0
        fi
        last=${now}
        sleep 5
        continue
      fi
      if ! block_alive "${block}"; then
        echo "${role} の pane が閉じました(${block})。報告のファイルはありません: ${report}" >&2
        exit 2
      fi
      if [ $(( $(date +%s) - start_ts )) -ge "${timeout}" ]; then
        echo "${timeout} 秒待ちましたが、報告のファイルができません: ${report}。peek で pane の様子を見てください" >&2
        exit 124
      fi
      sleep 5
    done
    ;;

  peek)
    wt=${1:-}; role=${2:-}; lines=${3:-40}
    [ -n "${wt}" ] && [ -n "${role}" ] || die "usage: peek <worktree> impl|review [LINES]"
    check_role "${role}"
    block=$(block_of "${wt}" "${role}")
    rex capture -b "${block}" --trim | grep -v '^[[:space:]]*$' | tail -n "${lines}"
    ;;

  *)
    die "知らないサブコマンド: ${cmd}"
    ;;
esac
