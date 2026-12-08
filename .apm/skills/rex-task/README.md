# rex-task

Rex の中で、実装のタスクをオーケストレーターとして回すスキル。`/rex-task <タスク>` を打った pane のエージェントは自分では実装せず、
同じタブに 2 つの pane を開いて役を分ける。

- 右: 実装役の claude。実装し、テストを走らせ、コミットする
- 右下: レビュー役の agy。差分を読んでレビューを書く。ファイルは書き換えない

オーケストレーターは、指摘ごとに採否を決め(仕様の判断が要るものだけ人に聞く)、採用したものを実装役に直させる。
レビューは 2 回まで。push できる状態(コミット済み、確認が通る、採用した指摘が直っている)になったら止まり、push はしない。

作業場所は、`git wt` で作る新しいブランチと worktree。いまのタブの名前はブランチ名に変わる。
エージェント同士のやりとりは、worktree の中の `.rex-task/` に置くファイルで行う(`.git/info/exclude` で git の対象から外す)。

## 必要なもの

- Rex の `rex` コマンド(いまのシェルが Rex 上で動いていること)
- `claude`(Claude Code)。permission mode が auto などで、確認なしで作業を進められること
- `agy`(Antigravity CLI)
- [git-wt](https://github.com/k1LoW/git-wt)
- `python3`

## 同梱物

- `scripts/rex-task.sh` — `setup`(worktree とタブ名)、`launch`(pane を開く)、`send`(指示を打ち込む)、`wait`(報告を待つ)、`peek`(pane の画面を見る)
- `references/requests.md` — 実装、レビュー、修正の指示と、採否の記録の書き方
