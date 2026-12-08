#!/usr/bin/env python3
"""Claude Code auto-memory の棚卸しスキャナ。

機械で判定できること(フォーマット世代、索引と実体の食い違い、索引の予算消費、
行数超過、プロジェクト間の同名ファイル、更新の古さ)だけを扱う。中身が古いかどうか、
重複しているか、昇格すべきかの判断はしない(それはエージェントと人の仕事)。

usage:
  scan.py [scan] [--root PATH] [--project SLUG] [--json OUT]   棚卸しの材料を出す(既定)
  scan.py repair --project SLUG [--root PATH] [--dry-run]      索引の機械的な修復
  scan.py hook [--interval-days N] [--repair]                  SessionStart hook 用(stdin に hook の JSON)

repair が直すのは MEMORY.md の 2 種類の行だけ: 実体のないファイルを指す行と、
同じファイルを 2 回以上指す行(2 回目以降)。メモリファイル本体には触らない。
"""
import argparse
import json
import os
import re
import shutil
import sys
import tempfile
import time
from datetime import datetime, timezone
from pathlib import Path

INDEX_LINE_BUDGET = 200
INDEX_BYTE_BUDGET = 25 * 1024
ONE_FACT_SUSPECT_LINES = 40   # これを超えたら 1 ファイル 1 事実違反の疑い
OLD_DAYS_PROJECT = 30         # project 型(進行中の作業)はこれより古いと棚卸しの候補
OLD_DAYS_OTHER = 90           # それ以外の型の目安

# hook が棚卸しを勧める閾値
NUDGE_BUDGET_PCT = 70
NUDGE_OLD_COUNT = 5

LOCK_NAME = ".consolidate-lock"   # 本体の auto-dream が使うロック。読むだけで触らない
LOCK_LIVE_SECONDS = 3600

KEBAB_RE = re.compile(r"^[a-z0-9]+(-[a-z0-9]+)*\.md$")
INDEX_LINK_RE = re.compile(r"\]\((?:\./)?([^)/]+\.md)\)")


def default_root():
    base = os.environ.get("CLAUDE_CONFIG_DIR") or os.path.expanduser("~/.claude")
    return Path(base) / "projects"


def slug_for(cwd):
    """cwd からプロジェクトのスラグを作る(英数字以外を - に置き換える)。"""
    return re.sub(r"[^A-Za-z0-9]", "-", cwd)


# ---------------------------------------------------------------- 解析

def parse_frontmatter(text):
    """frontmatter を素朴にパースする。(fields, has_frontmatter) を返す。

    fields: name, description, type_top, type_meta, modified
    YAML パーサに頼らず、実地の世代 + 逸脱形をカバーする最小限の解析。
    """
    lines = text.splitlines()
    if not lines or lines[0].strip() != "---":
        return {}, False
    fields = {}
    in_metadata = False
    for line in lines[1:]:
        if line.strip() == "---":
            break
        if re.match(r"^metadata:\s*$", line):
            in_metadata = True
            continue
        m = re.match(r"^(\w[\w-]*):\s*(.*)$", line)
        if m:  # トップレベルキー
            in_metadata = False
            key, val = m.group(1), m.group(2).strip().strip('"')
            if key in ("name", "description", "type", "modified"):
                fields["type_top" if key == "type" else key] = val
            continue
        m = re.match(r"^\s+(\w[\w-]*):\s*(.*)$", line)
        if m and in_metadata:
            key, val = m.group(1), m.group(2).strip().strip('"')
            if key == "type":
                fields["type_meta"] = val
            elif key == "modified":
                fields["modified"] = val
    return fields, True


def updated_at(path, fields):
    """最終更新の日時(epoch 秒)。frontmatter の modified を優先し、なければ mtime。"""
    mod = fields.get("modified")
    if mod:
        try:
            return datetime.fromisoformat(mod.replace("Z", "+00:00")).timestamp()
        except ValueError:
            pass
    return path.stat().st_mtime


def read_index(mem_dir):
    index_path = mem_dir / "MEMORY.md"
    if not index_path.exists():
        return None, []
    text = index_path.read_text(encoding="utf-8", errors="replace")
    refs = []
    for line in text.splitlines():
        m = INDEX_LINK_RE.search(line)
        if m:
            refs.append(m.group(1))
    return text, refs


def scan_file(path, indexed, now):
    text = path.read_text(encoding="utf-8", errors="replace")
    fields, has_fm = parse_frontmatter(text)
    lines = text.count("\n") + 1
    mtype = fields.get("type_meta") or fields.get("type_top")
    upd = updated_at(path, fields)
    age_days = int((now - upd) / 86400)
    flags = []
    if not has_fm:
        flags.append("no-frontmatter")
    else:
        if "type_top" in fields and "type_meta" not in fields:
            flags.append("legacy-top-level-type")
        if mtype is None:
            flags.append("missing-type")
    if not KEBAB_RE.match(path.name):
        flags.append("legacy-filename")
    if lines > ONE_FACT_SUSPECT_LINES:
        flags.append(f"oversized({lines}L)")
    if not indexed:
        flags.append("not-indexed")
    old_limit = OLD_DAYS_PROJECT if mtype in ("project", None) else OLD_DAYS_OTHER
    if age_days > old_limit:
        flags.append(f"old({age_days}d)")
    return {
        "file": path.name,
        "type": mtype,
        "description": fields.get("description", ""),
        "lines": lines,
        "updated": time.strftime("%Y-%m-%d", time.localtime(upd)),
        "age_days": age_days,
        "flags": flags,
    }


def lock_state(mem_dir, now):
    """本体の auto-dream のロックを見る。live / idle / none を返す。"""
    lock = mem_dir / LOCK_NAME
    if not lock.exists():
        return "none"
    if now - lock.stat().st_mtime > LOCK_LIVE_SECONDS:
        return "idle"
    try:
        pid = int(lock.read_text().strip())
        os.kill(pid, 0)
    except (ValueError, ProcessLookupError):
        return "idle"
    except PermissionError:
        return "live"
    return "live"


def scan_project(mem_dir, now):
    index_text, refs = read_index(mem_dir)
    ref_set = set(refs)
    files = sorted(p for p in mem_dir.glob("*.md") if p.name != "MEMORY.md")
    file_reports = [scan_file(p, p.name in ref_set, now) for p in files]
    existing = {p.name for p in files}
    index_text = index_text or ""
    index_lines = index_text.count("\n") + (0 if index_text.endswith("\n") or not index_text else 1)
    index_bytes = len(index_text.encode("utf-8"))
    dup_refs = sorted({r for r in refs if refs.count(r) > 1})
    return {
        "slug": mem_dir.parent.name,
        "memory_dir": str(mem_dir),
        "auto_dream_lock": lock_state(mem_dir, now),
        "files": file_reports,
        "index": {
            "exists": (mem_dir / "MEMORY.md").exists(),
            "lines": index_lines,
            "bytes": index_bytes,
            "line_budget_pct": round(100 * index_lines / INDEX_LINE_BUDGET),
            "byte_budget_pct": round(100 * index_bytes / INDEX_BYTE_BUDGET),
            "missing_refs": sorted(ref_set - existing),
            "duplicate_refs": dup_refs,
        },
    }


def find_mem_dirs(root, project=None):
    mem_dirs = sorted(d for d in root.glob("*/memory") if d.is_dir())
    if project:
        mem_dirs = [d for d in mem_dirs if d.parent.name == project]
    return mem_dirs


# ---------------------------------------------------------------- scan

def cmd_scan(args):
    root = Path(os.path.expanduser(args.root))
    if not root.is_dir():
        sys.exit(f"root が存在しない: {root}")
    now = time.time()
    mem_dirs = find_mem_dirs(root, args.project)
    if args.project and not mem_dirs:
        sys.exit(f"memory ディレクトリが見つからない: {root}/{args.project}/memory")
    reports = [scan_project(d, now) for d in mem_dirs]

    by_name = {}
    for r in reports:
        for f in r["files"]:
            by_name.setdefault(f["file"], []).append(r["slug"])
    cross_dupes = {n: s for n, s in by_name.items() if len(s) > 1}

    for r in reports:
        idx = r["index"]
        print(f"## {r['slug']}")
        if r["auto_dream_lock"] == "live":
            print("  !! 本体の auto-dream が実行中(ロックが新しい)。終わるまで書き込まない")
        if not idx["exists"]:
            print("  !! MEMORY.md がない")
        else:
            print(f"  index: {idx['lines']} 行 ({idx['line_budget_pct']}%) / "
                  f"{idx['bytes']}B ({idx['byte_budget_pct']}%)  予算 {INDEX_LINE_BUDGET} 行 / 25KB")
        for ref in idx["missing_refs"]:
            print(f"  !! 索引にあるが実体がない: {ref}")
        for ref in idx["duplicate_refs"]:
            print(f"  !! 索引に 2 回以上ある: {ref}")
        for f in r["files"]:
            flag_str = " ".join(f["flags"]) if f["flags"] else "ok"
            print(f"  {f['file']:<40} type={f['type'] or 'NONE':<10} "
                  f"{f['lines']:>4}L  updated={f['updated']}  {flag_str}")
        print()

    if cross_dupes:
        print("## プロジェクト間の同名ファイル(重複・昇格の候補)")
        for name, slugs in sorted(cross_dupes.items()):
            print(f"  {name}: {', '.join(slugs)}")

    if args.json:
        Path(args.json).write_text(json.dumps(
            {"projects": reports, "cross_project_same_name": cross_dupes},
            ensure_ascii=False, indent=2), encoding="utf-8")
        print(f"\nJSON: {args.json}")


# ---------------------------------------------------------------- repair

def backup_root(root):
    """既定ルートなら ~/.claude/backups、差し替えたルートならその隣の backups。"""
    return root.parent / "backups"


def repair_index(mem_dir, root, dry_run=False):
    """実体のない索引行と重複した索引行を消す。(消した行のリスト, バックアップ先) を返す。"""
    index_path = mem_dir / "MEMORY.md"
    if not index_path.exists():
        return [], None
    text = index_path.read_text(encoding="utf-8", errors="replace")
    existing = {p.name for p in mem_dir.glob("*.md")}
    seen = set()
    kept, removed = [], []
    for line in text.splitlines(keepends=True):
        m = INDEX_LINK_RE.search(line)
        if m and line.lstrip().startswith("- "):
            target = m.group(1)
            if target not in existing:
                removed.append(("missing", line.rstrip("\n")))
                continue
            if target in seen:
                removed.append(("duplicate", line.rstrip("\n")))
                continue
            seen.add(target)
        kept.append(line)
    if not removed or dry_run:
        return removed, None
    stamp = time.strftime("%Y%m%d-%H%M%S")
    dest = backup_root(root) / f"memory-repair-{stamp}" / mem_dir.parent.name
    dest.mkdir(parents=True, exist_ok=True)
    shutil.copy2(index_path, dest / "MEMORY.md")
    # 一時ファイルに書いてから置き換える(書きかけの MEMORY.md を残さない)
    fd, tmp = tempfile.mkstemp(dir=mem_dir, prefix=".MEMORY.md.repair-")
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write("".join(kept))
    os.replace(tmp, index_path)
    return removed, dest


def cmd_repair(args):
    root = Path(os.path.expanduser(args.root))
    mem_dirs = find_mem_dirs(root, args.project)
    if not mem_dirs:
        sys.exit(f"memory ディレクトリが見つからない: {root}/{args.project}/memory")
    mem_dir = mem_dirs[0]
    if lock_state(mem_dir, time.time()) == "live":
        sys.exit("本体の auto-dream が実行中なので修復しない。終わってからやり直す")
    removed, dest = repair_index(mem_dir, root, dry_run=args.dry_run)
    if not removed:
        print("修復するものはない")
        return
    verb = "消す予定" if args.dry_run else "消した"
    for kind, line in removed:
        label = "実体なし" if kind == "missing" else "重複"
        print(f"  {verb}({label}): {line}")
    if dest:
        print(f"バックアップ: {dest}")


# ---------------------------------------------------------------- hook

def state_path():
    base = os.environ.get("CLAUDE_CONFIG_DIR") or os.path.expanduser("~/.claude")
    return Path(base) / "organize-memory" / "last-check.json"


def cmd_hook(args):
    """SessionStart hook。書き込むのは --repair を付けたときの索引の修復だけ。

    何があっても exit 0 で終え、セッションの開始を止めない。
    """
    try:
        payload = json.load(sys.stdin)
    except Exception:
        payload = {}
    cwd = payload.get("cwd") or os.getcwd()
    root = Path(os.path.expanduser(args.root))
    mem_dir = root / slug_for(cwd) / "memory"
    if not mem_dir.is_dir():
        return

    now = time.time()
    sp = state_path()
    try:
        state = json.loads(sp.read_text()) if sp.exists() else {}
    except ValueError:
        state = {}
    last = state.get(mem_dir.parent.name, 0)
    if now - last < args.interval_days * 86400:
        return
    state[mem_dir.parent.name] = now
    sp.parent.mkdir(parents=True, exist_ok=True)
    sp.write_text(json.dumps(state, indent=2))

    notes = []
    if args.repair and lock_state(mem_dir, now) != "live":
        removed, _ = repair_index(mem_dir, root)
        if removed:
            notes.append(f"索引の壊れた行を {len(removed)} 行直しました")

    r = scan_project(mem_dir, now)
    idx = r["index"]
    reasons = []
    budget = max(idx["line_budget_pct"], idx["byte_budget_pct"])
    if budget >= NUDGE_BUDGET_PCT:
        reasons.append(f"索引が予算の {budget}%")
    old = [f for f in r["files"] if any(fl.startswith("old(") for fl in f["flags"])]
    if len(old) >= NUDGE_OLD_COUNT:
        reasons.append(f"しばらく更新のないメモリが {len(old)} 件")
    broken = len(idx["missing_refs"]) + len(idx["duplicate_refs"])
    if broken:
        reasons.append(f"索引の壊れた行が {broken} 行")
    unindexed = [f for f in r["files"] if "not-indexed" in f["flags"]]
    if unindexed:
        reasons.append(f"索引にないメモリが {len(unindexed)} 件")
    legacy = [f for f in r["files"]
              if {"no-frontmatter", "legacy-top-level-type", "legacy-filename"} & set(f["flags"])]
    if legacy:
        reasons.append(f"古い書式のメモリが {len(legacy)} 件")

    if reasons:
        notes.append("メモリの棚卸しをおすすめします(" + "、".join(reasons)
                     + ")。「メモリを棚卸しして」で見直せます")
    if notes:
        print(json.dumps({"systemMessage": "organize-memory: " + " / ".join(notes)},
                         ensure_ascii=False))


# ---------------------------------------------------------------- main

def main():
    argv = sys.argv[1:]
    if not argv or argv[0] not in ("scan", "repair", "hook"):
        argv = ["scan"] + argv
    # スラグは "-Users-..." のように - で始まり、argparse がオプションと取り違えるので結合する
    for i, a in enumerate(argv[:-1]):
        if a == "--project" and argv[i + 1].startswith("-"):
            argv[i:i + 2] = [f"--project={argv[i + 1]}"]
            break
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)

    p = sub.add_parser("scan")
    p.add_argument("--root", default=str(default_root()))
    p.add_argument("--project", help="単一プロジェクトのスラグ(ディレクトリ名)")
    p.add_argument("--json", help="機械可読出力の保存先")

    p = sub.add_parser("repair")
    p.add_argument("--root", default=str(default_root()))
    p.add_argument("--project", required=True)
    p.add_argument("--dry-run", action="store_true")

    p = sub.add_parser("hook")
    p.add_argument("--root", default=str(default_root()))
    p.add_argument("--interval-days", type=float, default=7)
    p.add_argument("--repair", action="store_true",
                   help="索引の機械的な修復(実体のない行・重複行の削除)を自動で行う")

    args = ap.parse_args(argv)
    if args.cmd == "hook":
        try:
            cmd_hook(args)
        except Exception as e:  # hook の失敗でセッションを止めない
            print(f"organize-memory hook: {e}", file=sys.stderr)
        sys.exit(0)
    {"scan": cmd_scan, "repair": cmd_repair}[args.cmd](args)


if __name__ == "__main__":
    main()
