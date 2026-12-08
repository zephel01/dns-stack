# dns-stack

自宅向け DNS 広告ブロック＋自動検出スタック。Docker Compose で構築する。

## 構成

| コンテナ | 役割 |
|----------|------|
| コンテナ | イメージ | 役割 |
|----------|----------|------|
| **Unbound** | `klutchell/unbound:1.26.2` | ルートサーバーから自前で引く再帰リゾルバ（DNSSEC 検証）。ホストのポートには出さず、Pi-hole だけが使う |
| **Pi-hole** | `pihole/pihole:2026.11.0`（v6） | DNS レベルで広告・トラッカーをブロック（Unbound を上流に使用） |
| **Squid** | `ubuntu/squid:7.2-26.04_stable` | HTTP/HTTPS プロキシ。CONNECT 先ドメインをログに記録し、deny リストと DoH のリストでブロック |

```
クライアント
  ├─ DNS → Pi-hole (HOST_IP:53) → Unbound (内部ネットワーク 172.31.53.2:53) → 再帰解決
  └─ HTTP(S) → Squid (HOST_IP:3128) → deny-domains / deny-url.regex / doh.txt でフィルタ
```

### ポート

| ポート | 用途 | 変数（`.env`） |
|-------:|------|------|
| 53 | DNS（Pi-hole） | `DNS_PORT` |
| 8053 | Pi-hole の管理画面 | `PIHOLE_WEB_PORT` |
| 3128 | Squid | `SQUID_PORT` |

- どれも `.env` の `HOST_IP`（LAN の IP）でだけ待ち受ける。`0.0.0.0` にすると、53 番がホストの systemd-resolved（127.0.0.53）とぶつかる。
- 管理画面は 80 番を使わない。同じマシンで動かす LLM のサーバー（8080〜8099 など）とも重ならない番号にしてある。

## セットアップ

```bash
git clone https://github.com/zephel01/dns-stack.git
cd dns-stack
cp .env.example .env            # HOST_IP と PIHOLE_PASSWORD を書き換える
mkdir -p logs/pihole
sudo install -d -o 584792 -g 584792 logs/squid   # ubuntu/squid は uid 584792 で動く
docker compose up -d
```

Pi-hole の管理画面: `http://<HOST_IP>:8053/admin`（パスワードは `.env` の `PIHOLE_PASSWORD`）

動作確認:

```bash
dig @<HOST_IP> example.com          # 名前が引ける
dig @<HOST_IP> doubleclick.net      # 0.0.0.0（ブロック）
dig @<HOST_IP> dnssec-failed.org    # SERVFAIL（DNSSEC の検証が効いている）
curl -x http://<HOST_IP>:3128 https://example.com -o /dev/null -w '%{http_code}\n'   # 200
```

使い方（端末の設定、管理画面、許可・ブロック、更新）は [docs/MANUAL.md](docs/MANUAL.md)。

### 以前の構成（mvance/unbound・Pi-hole v5・sameersbn/squid）からの移行

- Pi-hole v6 では `WEBPASSWORD` / `PIHOLE_DNS_` / `DNSMASQ_LISTENING` は使えない。`.env` の `PIHOLE_PASSWORD` と compose の `FTLCONF_*` に置き換えた。
- Unbound は 1.1.1.1 / 8.8.8.8 への転送をやめ、再帰解決にした。設定は `unbound/dns-stack.conf`（既定設定への追加分だけ）。5335 番はもうホストに出さない。
- Squid のログは `logs/squid/` に移った。Squid 7 で無くなった `dns_v4_first` などは外した。コンテナ内のコマンドは `squid-gnutls`（例: `docker exec squid squid-gnutls -k reconfigure`）。

### クライアント側

DNS を Pi-hole のホスト IP に向け、HTTP プロキシを `<host>:3128` に設定する。

## 自動ブロック

`scripts/autoblock.sh` が Squid ログを解析し、広告候補ドメインを自動で Pi-hole regex と Squid deny リストに反映する。

```bash
# 手動実行
bash scripts/autoblock.sh

# cron 例（毎日 4:00）
0 4 * * * cd /path/to/dns-stack && bash scripts/autoblock.sh  # docker を使えるユーザーで >> logs/autoblock.log 2>&1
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
├── docs/
│   └── MANUAL.md             # 使い方
├── .env.example              # ポート・パスワード・IP（.env に写して使う）
├── unbound/
│   └── dns-stack.conf        # Unbound の追加設定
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
│   ├── adlists.txt           # Pi-hole のブロックリスト
│   ├── autoblock.env         # autoblock パラメータ
│   └── site_allow.yml        # 安全リスト (YAML)
├── scripts/
│   ├── autoblock.sh          # 自動ブロック（メイン）
│   ├── add_adlists.sh        # ブロックリストを Pi-hole に登録
│   ├── apply_pihole.sh       # Pi-hole regex 反映
│   ├── apply_squid.sh        # Squid deny 反映
│   └── verify.sh             # 動作確認
└── tools/
    └── safe_block_suggest.py  # ログ解析・スコアリング・候補抽出
```

## 参考

- [note 記事: dns-stack 完全版](https://note.com/zephel01/n/n8cbef9e60264)
