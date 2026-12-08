#!/usr/bin/env python3
# -*- coding: utf-8 -*-

"""
Squid access log (CONNECT中心) から
- 壊しにくいブロック候補（第三者広告/トラッカーっぽいドメイン）
- 壊しやすい候補（ファーストパーティ寄り/本体と同一eTLD+1 等）
を自動仕分けして、Pi-hole Regex / Squid dstdomain の候補を生成する。

想定ログ（あなたの goaccess 用カスタムログ）例:
[15/Feb/2026:09:41:01 +0000] 192.168.4.48 TCP_TUNNEL/200 6596 CONNECT agooack.aliexpress.com:443

対応:
- CONNECT host:port を抽出
- host をドメイン化（末尾:443等を除去）
- eTLD+1 を簡易推定（完璧ではない。co.jp / com.au など一部補正あり）
"""

import argparse
import re
from collections import Counter, defaultdict
from dataclasses import dataclass

# ざっくり eTLD+1 推定の補正（必要なら増やす）
# 本当は publicsuffixlist を使いたいが、ここでは外部依存なしで動くこと優先
MULTI_TLDS = {
    "co.jp", "ne.jp", "or.jp", "ac.jp", "go.jp",
    "co.uk", "org.uk", "ac.uk",
    "com.au", "net.au", "org.au",
    "co.kr", "ne.kr",
    "com.br", "com.tw", "com.cn", "com.hk",
}

AD_HINTS = [
    # 広告/トラッカーっぽい単語（強）
    r"\bads?\b",
    r"\badserver\b",
    r"\bdoubleclick\b",
    r"\bgooglesyndication\b",
    r"\bgoogleadservices\b",
    r"\btaboola\b",
    r"\boutbrain\b",
    r"\btraffic\b",
    r"\bpromotions?\b",
    r"\bpromo\b",
    r"\baffiliate\b",
    r"\bclick\b",
    r"\btrack\b",
    r"\btracker\b",
    r"\banalytics\b",
    r"\bmetrics\b",
    r"\blogger?\b",
    r"\bbeacon\b",
    r"\bpixel\b",
    r"\bssp\b",
    r"\brtb\b",
    r"\bbid\b",
    r"\bexchange\b",
    r"\bcdn-ads\b",
    r"\bpush\b",
    r"\bpop\b",
    r"\binterstitial\b",
]

# ブロックすると壊れやすい可能性が高い “ありがち” 単語（弱いが注意）
RISK_HINTS = [
    r"\bapi\b",
    r"\bauth\b",
    r"\blogin\b",
    r"\bcdn\b",
    r"\bstatic\b",
    r"\bassets?\b",
    r"\bimg\b",
    r"\bimages?\b",
    r"\bmedia\b",
    r"\bvideo\b",
    r"\bplayer\b",
]

HOST_RE = re.compile(r"\sCONNECT\s+([A-Za-z0-9._-]+)(?::\d+)?\s*$")

@dataclass
class Candidate:
    host: str
    base: str
    hits: int
    score: float
    reasons: list[str]

def guess_etld1(host: str) -> str:
    h = host.strip(".").lower()
    parts = h.split(".")
    if len(parts) <= 2:
        return h
    last2 = ".".join(parts[-2:])
    last3 = ".".join(parts[-3:])
    if last2 in MULTI_TLDS and len(parts) >= 3:
        # e.g. x.co.jp => take last3 as eTLD+1-ish
        return ".".join(parts[-3:])
    if last3 in MULTI_TLDS and len(parts) >= 4:
        return ".".join(parts[-4:])
    return ".".join(parts[-2:])

def score_host(host: str) -> tuple[float, list[str]]:
    h = host.lower()
    reasons = []
    score = 0.0

    # ad hints
    for pat in AD_HINTS:
        if re.search(pat, h):
            score += 2.0
            reasons.append(f"ad_hint:{pat}")

    # risky hints (壊れやすい方向へ＝スコア下げ)
    for pat in RISK_HINTS:
        if re.search(pat, h):
            score -= 0.5
            reasons.append(f"risk_hint:{pat}")

    # very short host / weird
    if len(h) <= 8:
        score -= 0.5
        reasons.append("short_host")

    return score, reasons

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--log", default="./logs/squid/access-goaccess.log", help="Squid access log path")
    ap.add_argument("--min-hits", type=int, default=10, help="minimum hits to consider")
    ap.add_argument("--top", type=int, default=200, help="top N candidates to output")
    ap.add_argument("--outdir", default="./autogen_out", help="output directory")
    ap.add_argument("--site-base", action="append", default=[], help="optional: known site base domains (eTLD+1) to treat as first-party")
    args = ap.parse_args()

    # Parse log
    hits = Counter()
    base_hits = Counter()
    bases_per_host = {}
    skipped = 0

    with open(args.log, "r", encoding="utf-8", errors="ignore") as f:
        for line in f:
            m = HOST_RE.search(line.strip())
            if not m:
                continue
            host = m.group(1).lower().strip(".")
            if not host or host == "-":
                continue
            # ignore raw IP in CONNECT
            if re.fullmatch(r"\d+\.\d+\.\d+\.\d+", host):
                skipped += 1
                continue
            base = guess_etld1(host)
            hits[host] += 1
            base_hits[base] += 1
            bases_per_host[host] = base

    known_site_bases = set([b.lower().strip(".") for b in args.site_base if b])
    # 「頻出base」を “サイト本体候補” として推定（広告の共通基盤も混ざるので後でスコアで相殺）
    top_bases = [b for b, c in base_hits.most_common(30)]
    guessed_site_bases = set(top_bases[:10])  # 上位10をとりあえず “本体候補” 扱い
    site_bases = known_site_bases | guessed_site_bases

    # Build candidates
    candidates: list[Candidate] = []
    for host, c in hits.items():
        if c < args.min_hits:
            continue
        base = bases_per_host[host]
        s, reasons = score_host(host)

        # first-partyっぽいなら危険扱い（=スコアを下げる）
        if base in site_bases:
            s -= 2.0
            reasons.append("first_party_like(base_in_site_bases)")

        # 露骨な広告基盤なら少し加点（ベースが巨大でも）
        if re.search(r"(ssp|ads|adserver|doubleclick|exoclick|magsrv|trafficjunky|juicyads|popads|hilltopads)", host):
            s += 1.5
            reasons.append("strong_ad_in_host")

        candidates.append(Candidate(host=host, base=base, hits=c, score=s, reasons=reasons))

    # sort
    candidates.sort(key=lambda x: (x.score, x.hits), reverse=True)
    candidates = candidates[: args.top]

    # classify
    safe = []
    risky = []
    for c in candidates:
        # スコアが高い & first-party扱いじゃないものを “安全候補”
        if c.score >= 2.5 and "first_party_like(base_in_site_bases)" not in c.reasons:
            safe.append(c)
        else:
            risky.append(c)

    # outputs
    import os
    os.makedirs(args.outdir, exist_ok=True)

    # Pi-hole Regex: host を (^|\.)host$ にする（ドットはエスケープ）
    def to_pihole_regex(host: str) -> str:
        h = re.escape(host)
        return rf"(^|\.){h}$"

    # Squid dstdomain: 先頭にドットを付ける（サブドメイン含めてマッチ）
    def to_squid_domain(host: str) -> str:
        return "." + host

    with open(os.path.join(args.outdir, "pihole_regex.txt"), "w", encoding="utf-8") as f:
        for c in safe:
            f.write(to_pihole_regex(c.host) + "\n")

    with open(os.path.join(args.outdir, "squid_deny_domains.txt"), "w", encoding="utf-8") as f:
        for c in safe:
            f.write(to_squid_domain(c.host) + "\n")

    # review report
    with open(os.path.join(args.outdir, "review.md"), "w", encoding="utf-8") as f:
        f.write("# Auto block suggestion (from Squid CONNECT log)\n\n")
        f.write(f"- log: `{args.log}`\n")
        f.write(f"- min_hits: {args.min_hits}\n")
        f.write(f"- guessed_site_bases(top10): {sorted(list(guessed_site_bases))}\n")
        if known_site_bases:
            f.write(f"- user_site_bases: {sorted(list(known_site_bases))}\n")
        f.write(f"- skipped_ip_connect: {skipped}\n\n")

        f.write("## SAFE candidates (recommended to block)\n\n")
        f.write("|hits|score|host|base(eTLD+1)|reasons|\n|---:|---:|---|---|---|\n")
        for c in safe[:200]:
            f.write(f"|{c.hits}|{c.score:.1f}|`{c.host}`|`{c.base}`|`{', '.join(c.reasons[:6])}`|\n")

        f.write("\n## RISKY candidates (may break sites)\n\n")
        f.write("|hits|score|host|base(eTLD+1)|reasons|\n|---:|---:|---|---|---|\n")
        for c in risky[:200]:
            f.write(f"|{c.hits}|{c.score:.1f}|`{c.host}`|`{c.base}`|`{', '.join(c.reasons[:6])}`|\n")

    print(f"[OK] wrote: {args.outdir}/pihole_regex.txt")
    print(f"[OK] wrote: {args.outdir}/squid_deny_domains.txt")
    print(f"[OK] wrote: {args.outdir}/review.md")
    print("")
    print("Next:")
    print("  - Pi-hole: Group Management -> Domains -> Add (Regex) -> paste pihole_regex.txt")
    print("  - Squid: add to 'acl bad_domain dstdomain ...' OR include file and reconfigure")
    print("")
    print("Tip:")
    print("  If you know the site base domains that must NOT be broken, add:")
    print("    --site-base example.com --site-base example.co.jp")

if __name__ == "__main__":
    main()
