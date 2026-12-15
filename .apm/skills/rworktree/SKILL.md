---
name: rworktree
description: >
  Rex(ターミナルマルチプレクサ)の中で、ブランチ用の作業場所を用意するスキル。git wt でブランチと worktree を作り、
  いまの Rex のタブ名をブランチ名にして、エージェント自身が worktree に移る。
  明示的に呼ばれたときだけ使う — (1) /rworktree <ブランチ名> と打たれたとき、(2)「rworktree で」と名指しで頼まれたとき。
  ユーザーに「ブランチを切って」と頼まれたときや、エージェントが自分の判断でブランチを作るときには使わない(普段どおりにブランチを作る)。
---

# rworktree

Rex の中で新しいブランチの作業を始めるときに、作業場所を整える。やることは 3 つ。

1. `git wt <ブランチ名>` で、ブランチと worktree を作る
2. いまのタブの名前をブランチ名にする
3. エージェント自身の cwd を worktree に移す

Rex の CLI では、タブを **window** と呼ぶ(`rex window …`)。セッションはタブを束ねる単位で、このスキルはセッションを作ったり名前を変えたりしない。
新しいタブも作らない。

1 と 2 は同梱の `scripts/rworktree.sh`(この SKILL.md からの相対パス)がやる。3 はエージェントがやる。

## 前提を確かめる

- **いまのシェルが Rex 上で動いているか。** `rex whoami --json` を実行し、出力の `session_id` に値があれば Rex 上。
  `null`、または `rex` コマンドが無くて失敗したら Rex の外なので、タブ名は変えられないとユーザーに伝えて止まる。
  環境変数 `REX_BLOCK` があるだけでは判定しない。Rex のブロックを閉じたあとも、子プロセスには古いブロックの ID が残ることがあるため。
  スクリプトも最初に同じ判定をし、Rex の外なら何も作らずに止まる
- **ブランチ名。** 引数で渡される。無ければユーザーに聞く
- **起点。** ユーザーが起点を指示していなければ、引数を省く。スクリプトが origin を fetch して、origin の既定のブランチ(ふつうは `origin/main`)から作る。
  いまの HEAD やローカルの main からは作らない。ユーザーが起点を指示したとき(「いまのブランチから」「develop から」など)だけ、2 つ目の引数に渡す
- **未コミットの変更。** `git status --short` を見る。新しい worktree は起点のコミットから作られるので、いまの作業ツリーの未コミットの変更は
  worktree に持っていかれない(元の作業ツリーに残る)。起点が `origin/main` なら、push していないコミットも持っていかれない。続ける作業がその変更に依存しているなら、先にユーザーに聞く。勝手に stash したり消したりしない

## 手順

```bash
scripts/rworktree.sh <ブランチ名> [<起点>]
```

スクリプトは worktree を作り、いまエージェントが動いているタブの名前をブランチ名に変える。出力の最後の行が `worktree: <パス>`。

そのあと、**エージェント自身の cwd を worktree に変える。** スクリプトは呼び出し元の cwd を変えられないので、エージェントが自分で移る。

1. **Claude Code では、EnterWorktree ツールに `path: <worktree のパス>` を渡して移る。** Bash の `cd` では移ったことにならない。
   `cd` で変わるのは Bash のシェルの cwd だけで、セッションの作業ディレクトリ(読み込む CLAUDE.md やメモリ、ファイル操作の基準)は元のリポジトリのまま残る。
   EnterWorktree の `path` は、`git worktree list` に載っている worktree なら受け付ける(`git wt` で作ったものは載る)
2. EnterWorktree が無いエージェント(Claude Code 以外)では、Bash で `cd <worktree のパス>` を実行する。
   次の呼び出しで元のディレクトリに戻っていたら、以降のコマンドを `cd <パス> && …` や `git -C <パス>` で worktree に向けて実行する
3. **次の Bash の呼び出しで** `pwd` と `git branch --show-current` を実行し、worktree とブランチに居ることを確かめる

移ったことを確かめてから、ユーザーに「worktree に移った」と伝える。以降の作業は worktree の中でする。

## うまくいかないとき

- `git wt` が "already exists" で失敗する: そのパスにディレクトリはあるが worktree として登録されていない。中身を見ずに消さない。
  `git worktree list` と中身をユーザーに見せて、どうするか聞く
- EnterWorktree が path を受け付けない: すでに別の worktree の中にいるときは、同じリポジトリの `.claude/worktrees/` の下にある worktree にしか移れない。
  `git config --get wt.basedir` が `.claude/worktrees` か確かめ、違えばそのことをユーザーに伝えて、手順 2 のやり方で worktree に向けて作業する
- 既存のブランチ名を渡すと、`git wt` は新しく作らずに、そのブランチの worktree を使う(無ければ作る)。意図どおりかを確かめる
- worktree に何がコピーされるか(`.env` や `node_modules`)は `git config --get-regexp '^wt\.'` で分かる。依存が無ければ、作業を始める前に install が要る
