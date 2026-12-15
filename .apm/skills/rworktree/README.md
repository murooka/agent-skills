# rworktree

Rex の中で、ブランチ用の作業場所を用意するスキル。`/rworktree <ブランチ名> [<起点>]` で呼ぶと、
`git wt <ブランチ名>` でブランチと worktree を作り(起点を省くと、origin を fetch して `origin/main` から作る)、いまの Rex のタブ名をブランチ名にして(Rex の CLI ではタブを window と呼ぶ)、
エージェント自身がそのまま worktree に移って作業を続ける。

明示的に呼んだときだけ動く。エージェントがブランチを作るたびに自動で使われることはない。

いまのシェルが Rex 上で動いているときだけ使える。判定は `rex whoami --json` が `session_id` を返すかどうか
(`REX_BLOCK` が残っていても、そのブロックが閉じられていれば Rex の外とみなす)。

## 必要なもの

- Rex の `rex` コマンド
- [git-wt](https://github.com/k1LoW/git-wt)。`wt.basedir` を `.claude/worktrees` にしておくと、worktree がリポジトリの中にでき、
  Claude Code の `cd` がそのまま残る
- `python3`(スクリプトが Rex の JSON を読むのに使う)

## 同梱物

- `scripts/rworktree.sh <ブランチ名> [<起点>]` — worktree を作り、いまのタブの名前をブランチ名に変える
