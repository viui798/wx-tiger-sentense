"""Repair the original zuci tables in place. Run after overlaying the incremental package."""
import argparse
from itertools import islice
from collections import Counter, defaultdict
from pathlib import Path
import re
import tempfile

ROOT = Path(__file__).resolve().parents[1]
TABLES = ("ext", "moegirl", "jichu.pro", "lianxiang.pro", "duoyin.pro", "shici.pro", "diming.pro")


def entries(path):
    with path.open(encoding="utf-8-sig") as f:
        for line in f:
            if line.strip() == "...":
                break
        else:
            raise ValueError(f"No dictionary header: {path}")
        for line in f:
            if line.strip() and not line.startswith("#"):
                yield line.rstrip("\r\n").split("\t")


def pinyin_row(line, pinyin):
    """Keep upstream anomalies as comments so Rime does not re-encode them."""
    word = line.split("\t", 1)[0]
    if len(word) == 1 and word in pinyin:
        return "# Already in zi.pro: " + line
    if word == "青𮣲剑" and "𮣲" not in pinyin:
        return "# Missing pinyin for 𮣲: " + line
    return line


def build(source, output):
    codes = defaultdict(list)
    for word, code, weight in entries(ROOT / "tiger_dicts/8105.dict.yaml"):
        codes[word].append((code, float(weight)))
    for word, weight, code in entries(ROOT / "tiger_dicts/tigress_ci.dict.yaml"):
        codes[word].append((code, float(weight)))

    # Match EntryCollector::TranslateWord (5% threshold, sorted codes).
    lookup = {}
    for word, rows in codes.items():
        cutoff = sum(w for _, w in rows) * .05
        lookup[word] = sorted(code for code, w in rows if w >= cutoff)
    full = {}
    for row in entries(ROOT / "tigress.dict.yaml"):
        if len(row) >= 3 and len(row[0]) == 1 and re.fullmatch("[a-z]{2,4}", row[2]):
            if len(row[2]) > len(full.get(row[0], "")):
                full[row[0]] = row[2]

    def paths(word):
        # ScriptEncoder searches longest matching substrings first, up to 32 results.
        if not word:
            yield ()
            return
        for end in range(len(word), 0, -1):
            for code in lookup.get(word[:end], ()):
                for tail in paths(word[end:]):
                    yield (code,) + tail

    # Rime inserts explicit codes before generated ones. Keep tied completions
    # in source order within its three-syllable tail index.
    # Walk backwards so any earlier row sharing a promoted bucket and weight
    # is promoted too, including its other paths. Keep the forward source order.
    def bucket(path, weight):
        return (path[:3], len(path) > 3, weight or "0")

    forced, buckets = set(), set()
    for name in reversed(TABLES):
        rows = list(entries(source / (name + ".dict.yaml")))
        for index in reversed(range(len(rows))):
            word, weight = rows[index][:2]
            keys = [bucket(p, weight) for p in islice(paths(word), 32) if len(p) > 1]
            if word in lookup or not buckets.isdisjoint(keys):
                forced.add((name, index))
                buckets.update(keys)
        del rows

    stats = Counter()
    pinyin = defaultdict(list)
    for row in entries(source.parent / "dicts/zi.pro.dict.yaml"):
        pinyin[row[0]].append(row[1])

    codes_by_text = {w: [c for c, _ in rows] for w, rows in codes.items()}
    # Both engines read ext and moegirl. If an entry must move to a
    # scheme-specific table, move later ties with it in their original order.
    def groups(word, table, prefix=()):
        if not word or len(prefix) == 3:
            yield prefix, bool(word)
            return
        for end in range(len(word), 0, -1):
            for code in table.get(word[:end], ()):
                yield from groups(word[end:], table, prefix + (code,))

    blocked_py, blocked_hu = set(), set()
    py_only, hu_only = [], []
    rare = {}
    for name in TABLES:
        shared = name in ("ext", "moegirl")
        filename = name + ".dict.yaml"
        with (source / filename).open(encoding="utf-8-sig") as src, (output / filename).open("w", encoding="utf8") as dst:
            for line in src:
                if line.strip() == "...":
                    if not shared:
                        dst.write("  - code\n")
                    dst.write(line)
                    break
                dst.write(line)
            index = -1
            for line in src:
                if not line.strip() or line.startswith("#"):
                    dst.write(line)
                    continue
                index += 1
                word, weight = line.rstrip("\r\n").split("\t")[:2]
                explicit = (name, index) in forced
                missing = not explicit and not all(c in lookup for c in word) and not next(paths(word), None)
                if shared:
                    py = set(islice(groups(word, pinyin), 32))
                    hu = set(islice(groups(word, codes_by_text), 32))
                    if explicit or missing or not blocked_py.isdisjoint(py) or not blocked_hu.isdisjoint(hu):
                        py_only.append(pinyin_row(line, pinyin))
                        blocked_py.update(py)
                        if not explicit and not missing:
                            hu_only.append(line)
                            blocked_hu.update(hu)
                            continue
                if explicit:
                    for path in islice(paths(word), 32):
                        if len(path) == 1:
                            stats["duplicate"] += 1
                        else:
                            expanded = f"{word}\t{weight}\t{' '.join(path)}\n"
                            if shared:
                                hu_only.append(expanded)
                            else:
                                dst.write(expanded)
                elif missing:
                    if word == "肺І核初Н涂阳":
                        dst.write("# Unsupported source: " + line)
                    else:
                        rare[word] = "".join(full[ch] for ch in word)
                else:
                    dst.write(f"{word}\t{weight}\n")

    for name, rows, columns in (("tiger_only", hu_only, "text, weight, code"),
                                ("wanxiang_pro_only", py_only, "text, weight")):
        with (output / (name + ".dict.yaml")).open("w", encoding="utf8") as dst:
            dst.write(f"---\nname: {name}\nversion: '1.0'\nsort: by_weight\ncolumns: [{columns}]\n...\n")
            dst.writelines(rows)
    with (output / "tiger_rare.txt").open("w", encoding="utf8") as dst:
        for word, code in rare.items():
            dst.write(f"{word}\t{code}\t1\n")
    print(f"duplicates: {stats['duplicate']}, rare phrases: {len(rare)}")


def repair(root):
    source = root / "zuci"
    tables = [source / (name + ".dict.yaml") for name in TABLES]
    marked = []
    for path in tables:
        with path.open(encoding="utf-8-sig") as f:
            marked.append(f.readline().strip() == "# Tiger in-place repair v1")
    if all(marked) and all((source / f"{name}_only.dict.yaml").exists() for name in ("tiger", "wanxiang_pro")):
        # Update v1 installs without touching user-edited Tiger tables.
        path = source / "wanxiang_pro_only.dict.yaml"
        existing = path.read_text(encoding="utf8")
        pinyin = {r[0] for r in entries(root / "dicts/zi.pro.dict.yaml")}
        head, body = existing.split("...\n", 1)
        updated = head + "...\n" + "".join(
            pinyin_row(line, pinyin) for line in body.splitlines(keepends=True)
        )
        if existing != updated:
            with tempfile.TemporaryDirectory(dir=source) as tmp:
                staged = Path(tmp) / path.name
                staged.write_text(updated, encoding="utf8")
                staged.replace(path)
        print("Already repaired")
        return
    if any(marked):
        raise SystemExit("Mixed versions. Restore all seven original zuci inputs before rebuilding.")
    with tempfile.TemporaryDirectory(dir=root) as tmp:
        out = Path(tmp)
        build(source, out)
        for path in tables:
            target = out / path.name
            target.write_bytes(b"# Tiger in-place repair v1\n" + target.read_bytes())
        for item in out.iterdir():
            dest = root / "tiger_dicts" if item.name == "tiger_rare.txt" else source
            item.replace(dest / item.name)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path, help="full Rime user directory")
    repair(parser.parse_args().root)
