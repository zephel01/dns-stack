# dns-stack

自宅向け DNS 広告ブロック＋自動検出スタック。Docker Compose で構築する。

## 構成

| コンテナ | 役割 |
|----------|------|
| **Unbound** | ローカル DNS リゾルバ (DNSSEC 対応) |
| **Pi-hole** | DNS レベルで広告・トラッカーをブロック (Unbound を上流に使用) |
| **Squid** | HTTP/HTTPS プロキシ。CONNECT 先ドメインをログに記録し、deny リストでもブロック。DoH バイパス防止も担当 |

```
クライアント
  ├─ DNS → Pi-hole (port 53) → Unbound (port 5335) → 再帰解決
  └─ HTTP(S) → Squid (port 3128) → deny-domains / deny-url.regex / doh.txt でフィルタ
```

## セットアップ

```bash
git clone https://github.com/zephel01/dns-stack.git
cd dns-stack
docker compose up -d
```

Pi-hole の管理画面: `http://<host>/admin`（パスワードは `docker-compose.yml` の `WEBPASSWORD`）

### クライアント側

DNS を Pi-hole のホスト IP に向け、HTTP プロキシを `<host>:3128` に設定する。

## 自動ブロック

`scripts/autoblock.sh` が Squid ログを解析し、広告候補ドメインを自動で Pi-hole regex と Squid deny リストに反映する。

```bash
# 手動実行
bash scripts/autoblock.sh

# cron 例（毎日 4:00）
0 4 * * * cd /path/to/dns-stack && bash scripts/autoblock.sh >> logs/autoblock.log 2>&1
```

### 処理フロー

1. `tools/safe_block_suggest.py` が Squid ログから CONNECT ドメインを抽出しスコアリング
2. eTLD+1 推定 → 広告ヒント/リスクヒントでスコア付け → SAFE / RISKY に分類
3. SAFE 候補の regex を Pi-hole に投入 → `pihole reloaddns`
4. Squid の `deny-domains.txt` に差分追記 → `squid -k reconfigure`
5. `autogen_out/review.md` に判定レポートを出力

### 安全リスト

`conf/site-bases.local.txt`（gitignore 対象）または `autoblock.sh` 内の `SITE_BASES_DEFAULT` で "壊したくないサイト" を指定。`conf/site_allow.yml` でも管理可能。

## ファイル構成

```
dns-stack/
├── docker-compose.yml
├── unbound.conf              # Unbound 設定
├── block/
│   └── doh.txt               # DoH エンドポイントブロックリスト
├── squid/
│   ├── squid.conf            # Squid 設定
│   ├── deny-domains.txt      # ブロック対象ドメイン (自動追記)
│   ├── deny-url.regex        # URL パターンブロック
│   ├── deny-sni.regex        # SNI パターンブロック
│   ├── allow-domains.txt     # 許可ドメイン
│   └── quarantine_domains.txt # 隔離対象ドメイン
├── conf/
│   ├── autoblock.env         # autoblock パラメータ
│   └── site_allow.yml        # 安全リスト (YAML)
├── scripts/
│   ├── autoblock.sh          # 自動ブロック（メイン）
│   ├── apply_pihole.sh       # Pi-hole regex 反映
│   ├── apply_squid.sh        # Squid deny 反映
│   └── verify.sh             # 動作確認
└── tools/
    └── safe_block_suggest.py  # ログ解析・スコアリング・候補抽出
```

## 参考

- [note 記事: dns-stack 完全版](https://note.com/zephel01/n/n8cbef9e60264)
