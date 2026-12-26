#!/usr/bin/env python3
"""1:1 复刻芝士虎整 tiger_sentence.lua 的 build_lexicon_index 规则，
生成万象虎「官虎整」的两张 Rime 词典：

1. guanhuzheng.dict.yaml（整句主词典，严格仅含 2-4 码，1 码绝不参与组句）：
   - 严格按源码计算每个单字的主码 primary[char]（#code >= 2，优先 rank-1 最短码，其次最短码）。
   - 前 1500 高频字（rank <= 1500）若不在 full_code_whitelist.txt 中，
     仅保留 primary[char] 这唯一一个 2-4 码，其余非主码全部过滤。
   - 组句选重规则（auto_select_min_code_length = 3）：
     * 首选（rank == 1）：2-4 码直接写入裸码参与组句。
     * 非首选单字且码长 >= 3：保留裸码参与万象模型竞争，同时第 2/3 位派生 ; / ' 选重码。
     * 2 码非首选及所有非首选多字词：不写入裸码，仅按第 2 位 ; / 第 3 位 ' 显式选重。
2. guanhuzheng_1code.dict.yaml（仅 1 码表，配合 table_translator 且 enable_sentence: false）：
   - 仅在整串输入恰好为单个 1 码时列出全部名次（如 u -> 的/工作），绝不参与任何多字组句。
"""

from __future__ import annotations

from collections import defaultdict
from pathlib import Path
import sys


def load_char_ranks(path: Path) -> dict[str, int]:
    ranks: dict[str, int] = {}
    if not path.exists():
        return ranks
    rank = 0
    for line in path.read_text(encoding="utf-8").splitlines():
        s = line.strip()
        if not s or s.startswith("#"):
            continue
        rank += 1
        if s not in ranks:
            ranks[s] = rank
    return ranks


def load_whitelist(path: Path) -> set[str]:
    wl: set[str] = set()
    if not path.exists():
        return wl
    for line in path.read_text(encoding="utf-8").splitlines():
        s = line.strip()
        if not s or s.startswith("#"):
            continue
        for ch in s.split():
            wl.add(ch)
    return wl


def load_supplement(path: Path) -> dict[str, int]:
    sup: dict[str, int] = {}
    if not path.exists():
        return sup
    for line in path.read_text(encoding="utf-8").splitlines():
        s = line.strip()
        if not s or s.startswith("#"):
            continue
        parts = s.split()
        word = parts[0]
        bonus = int(parts[1]) if len(parts) > 1 and parts[1].isdigit() else 1000
        sup[word] = bonus
    return sup


def load_real_weights(path: Path) -> dict[str, int]:
    """从 tiger_dicts/8105.dict.yaml 读取万象虎真实语料字频权重。"""
    weights: dict[str, int] = {}
    if not path.exists():
        return weights
    in_body = False
    for line in path.read_text(encoding="utf-8").splitlines():
        s = line.strip()
        if s == "...":
            in_body = True
            continue
        if not in_body or not s or s.startswith("#"):
            continue
        parts = s.split("\t")
        if len(parts) >= 3 and parts[2].isdigit():
            w, wt = parts[0], int(parts[2])
            if wt > weights.get(w, 0):
                weights[w] = wt
    return weights


def base_weight(word: str, rank_in_code: int, ranks: dict[str, int], real_weights: dict[str, int], sup: dict[str, int]) -> int:
    # 使用真实自然语言字频（千万级到个位数，与万象语法模型量级匹配）
    if word in real_weights:
        w = real_weights[word]
    elif len(word) > 1:
        # 显式选重多字词（如 b; 如果、hh2 慢慢）给常规高频词权重
        w = 50000
    else:
        char_rank = ranks.get(word, 25000)
        w = max(1, int(5000000 / (char_rank ** 1.5)))
    if rank_in_code > 1 and len(word) == 1:
        # 同码非首选单字保留真实字频，略微衰减以便空上下文时首选优先
        w = max(1, int(w * 0.85))
    if word in sup:
        w += sup[word] * 100
    return max(1, w)


def build(src_dir: Path, out_main: Path, out_one: Path, high_freq_limit: int = 1500, freq_dict: Path | None = None) -> tuple[int, int, int]:
    codes_path = src_dir / "tiger_sentence.codes.txt"
    for suffix in ("codes", "char_ranks", "full_code_whitelist", "supplement"):
        source = src_dir / f"tiger_sentence.{suffix}.txt"
        if not source.is_file() or not source.stat().st_size:
            raise ValueError(f"缺少非空码表文件 {source}")
    ranks = load_char_ranks(src_dir / "tiger_sentence.char_ranks.txt")
    whitelist = load_whitelist(src_dir / "tiger_sentence.full_code_whitelist.txt")
    sup = load_supplement(src_dir / "tiger_sentence.supplement.txt")
    real_weights = load_real_weights(freq_dict or Path(__file__).resolve().parents[1] / "tiger_dicts/8105.dict.yaml")

    exact: dict[str, list[str]] = defaultdict(list)
    codes_by_char: dict[str, list[str]] = defaultdict(list)
    dict_first: dict[str, str] = {}
    seen_raw: set[tuple[str, str]] = set()

    for line in codes_path.read_text(encoding="utf-8").splitlines():
        s = line.strip()
        if not s or s.startswith("#") or "\t" not in s:
            continue
        word, code = s.split("\t", 1)
        if not word or not code or (word, code) in seen_raw:
            continue
        seen_raw.add((word, code))
        exact[code].append(word)
        if code not in dict_first:
            dict_first[code] = word
        if len(word) == 1:
            codes_by_char[word].append(code)

    common = {ch for ch, r in ranks.items() if r <= high_freq_limit}

    # 1:1 复刻 tiger_sentence.lua primary[character]：仅从 #code >= 2 中选主码
    primary: dict[str, str] = {}
    for ch, clist in codes_by_char.items():
        best_first = None
        best_any = None
        for c in clist:
            if len(c) >= 2:
                if best_any is None or len(c) < len(best_any):
                    best_any = c
                if dict_first.get(c) == ch:
                    if best_first is None or len(c) < len(best_first):
                        best_first = c
        chosen = best_first or best_any
        if chosen:
            primary[ch] = chosen

    main_entries: list[tuple[str, str, int]] = []
    main_seen: set[tuple[str, str]] = set()
    one_entries: list[tuple[str, str, int]] = []

    def add_main(word: str, code: str, weight: int) -> None:
        key = (word, code)
        if key not in main_seen:
            main_seen.add(key)
            main_entries.append((word, code, weight))

    select_suffix = {2: ";", 3: "'"}

    for code, texts in exact.items():
        code_len = len(code)
        if code_len == 1:
            # 裸 1 码绝不进入整句词典，仅放入独立单码表（单打完整匹配用）
            for idx, text in enumerate(texts, start=1):
                one_entries.append((text, code, max(10, 100000 - idx * 1000)))
                # 官方规则：1 码加显式选重（如 b; / b2 = 如果、o' / o3 = 知道）可参与组句
                if idx >= 2 and idx <= 9:
                    sel_w = base_weight(text, 1, ranks, real_weights, sup)
                    add_main(text, code + str(idx), sel_w)
                    if idx in select_suffix:
                        add_main(text, code + select_suffix[idx], sel_w)
            continue

        # 2-4 码：先按 tiger_sentence.lua 规则计算 dict_rank 并过滤高频非主码
        for dict_rank, text in enumerate(texts, start=1):
            is_single = len(text) == 1
            allow_non_primary = (
                not is_single
                or text not in common
                or text in whitelist
            )
            if not (allow_non_primary or primary.get(text) == code):
                continue

            w = base_weight(text, dict_rank, ranks, real_weights, sup)
            if dict_rank == 1:
                add_main(text, code, w)
            else:
                # auto_select_min_code_length = 3：3 码及以上非首选单字可裸码竞争
                if is_single and code_len >= 3:
                    add_main(text, code, w)
                # 第 2-9 名次派生数字句中选重（2-9），第 2/3 名次同时派生 ; / ' 选重
                if 2 <= dict_rank <= 9:
                    sel_w = base_weight(text, 1, ranks, real_weights, sup)
                    add_main(text, code + str(dict_rank), sel_w)
                    if dict_rank in select_suffix:
                        add_main(text, code + select_suffix[dict_rank], sel_w)

    main_header = """# Rime dictionary
# encoding: utf-8
# 官虎整整句词典：1:1 复刻芝士虎整 build_lexicon_index 规则。
# 严格仅含 2-4 码（1 码不参与组句）、前 1500 高频字主码过滤、3 码以上非首选单字竞争与 ; / ' 选重。
---
name: guanhuzheng
version: "1.1"
sort: by_weight
...
"""
    one_header = """# Rime dictionary
# encoding: utf-8
# 官虎整独立 1 码表：配合 table_translator（enable_sentence: false），仅单打 1 码时生效，不参与组句。
---
name: guanhuzheng_1code
version: "1.1"
sort: by_weight
...
"""
    out_main.write_text(
        main_header + "".join(f"{w}\t{c}\t{wt}\n" for w, c, wt in main_entries),
        encoding="utf-8",
    )
    out_one.write_text(
        one_header + "".join(f"{w}\t{c}\t{wt}\n" for w, c, wt in one_entries),
        encoding="utf-8",
    )
    return len(exact), len(main_entries), len(one_entries)


if __name__ == "__main__":
    src = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).resolve().with_name("ghz_src")
    out_main = Path(sys.argv[2]) if len(sys.argv) > 2 else Path("guanhuzheng.dict.yaml")
    out_one = Path(sys.argv[3]) if len(sys.argv) > 3 else Path("guanhuzheng_1code.dict.yaml")
    n_codes, n_main, n_one = build(src, out_main, out_one)
    print(f"Generated {out_main} ({n_main} entries, 2-4 codes only) and {out_one} ({n_one} 1-code entries) from {n_codes} source codes")
