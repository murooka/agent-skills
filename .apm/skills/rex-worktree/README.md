# rex-worktree

Rex の中で、ブランチ用の作業場所を用意するスキル。`git wt <ブランチ名>` でブランチと worktree を作り、Rex のタブ名をブランチ名にする(Rex の CLI ではタブを window と呼ぶ)。

## 使い方

- **手動**: `/rex-worktree <ブランチ名> [<起点>]`。いまのタブの名前をブランチ名に変え、いまのエージェントがそのまま worktree で作業を続ける
- **自動**: Rex の中でエージェントがブランチを作るときは、常にこのスキルが使われる。いまのセッションに、ブランチ名の新しいタブを worktree の中で作り、
  そこで claude を起動して作業を引き継ぐ。元のタブのエージェントは手を離す

いまのシェルが Rex 上で動いているときだけ使う。判定は `rex whoami --json` が `session_id` を返すかどうか
(`REX_BLOCK` が残っていても、そのブロックが閉じられていれば Rex の外とみなす)。

## 必要なもの

- Rex の `rex` コマンド
- [git-wt](https://github.com/k1LoW/git-wt)。`wt.basedir` を `.claude/worktrees` にしておくと、Claude Code の EnterWorktree で worktree に移れる
- `python3`(スクリプトが Rex の JSON を読むのに使う)

## 同梱物

- `scripts/rex-worktree.sh` — `here`(手動)と `new`(自動)の 2 つのモード
