# dns-stack 使い方（Unbound + Pi-hole + Squid）

`<HOST_IP>` は `.env` の `HOST_IP`（dns-stack を動かすマシンの LAN の IP）。
構築手順は [README](../README.md#セットアップ)。

```
端末 ──DNS──▶ Pi-hole（<HOST_IP>:53）──▶ Unbound（コンテナの中だけ）──▶ ルートサーバーから順に引く
               広告ならここで 0.0.0.0 を返す      DNSSEC を検証し、結果を覚えておく
```

**ふだん触るのは Pi-hole だけ**。Unbound は Pi-hole からだけ使われ、設定を変えるとき以外は触らなくてよい。

## 1. 端末に使わせる

どちらかの方法で、DNS サーバーを `<HOST_IP>` にする。

- **ルーターで家中まとめて設定する（おすすめ）**：ルーターの DHCP の設定で、配る DNS サーバーを `<HOST_IP>` にする。端末は Wi-Fi をつなぎ直すと切り替わる。
- **端末ごとに設定する**：OS のネットワーク設定で、DNS を手で `<HOST_IP>` にする。

> [!WARNING]
> **IPv6 に注意。** IPv4 の DNS だけ変えても、ルーターやプロバイダーが IPv6 の DNS を配っていると、端末はそちらも使い、Pi-hole を通らない。ルーターで IPv6 の DNS の配布を止めるか、端末で IPv6 の DNS を外す。

dns-stack を動かしているマシン自身は、ふつう `systemd-resolved` 経由で引いていて、Pi-hole は通らない（そのままでよい）。

## 2. 管理画面

- URL：`http://<HOST_IP>:8053/admin`（ポートは `.env` の `PIHOLE_WEB_PORT`）
- パスワード：`.env` の `PIHOLE_PASSWORD`

| メニュー | できること |
|---|---|
| Dashboard | 問い合わせの数、ブロックした割合、よく使われたドメイン |
| Query Log | どの端末がどのドメインを引いたか。ブロックされたものは赤で出て、その場で許可できる |
| Domains | 許可するドメインとブロックするドメインを、名前か正規表現で足す |
| Lists | ブロックリストの購読（標準は StevenBlack のリスト）。足したら Tools → Update Gravity を押す |
| Settings → DNS | 問い合わせ先が `172.31.53.2#53`（Unbound）だけになっていることを確かめられる。ほかにチェックを入れないこと |

## 3. コマンドで使う

リポジトリの直下で、docker を使えるユーザー（`docker` グループ）で実行する。

```bash
# 見えなくなったサイトを許可する／ドメインをブロックする
docker exec pihole pihole allow example.com
docker exec pihole pihole deny ads.example.com
docker exec pihole pihole --regex '(^|\.)tracker\.example$'   # 正規表現でブロック
docker exec pihole pihole allow -d example.com                  # 足したものを外す（-d）

# あるドメインがどのリストで止められているか
docker exec pihole pihole -q doubleclick.net

# 問い合わせをリアルタイムで見る（Ctrl+C で終わる）
docker exec -it pihole pihole -t

# ブロックリストを今すぐ更新する（自動でも週 1 回、日曜の早朝に更新される）
docker exec pihole pihole -g

# ブロックを一時的に止める（例：5 分）／戻す
docker exec pihole pihole disable 5m
docker exec pihole pihole enable

# パスワードを変える（.env の PIHOLE_PASSWORD も同じ値に変えておく）
docker exec -it pihole pihole setpassword
```

Squid の deny リストへの自動追加は [README の「自動ブロック」](../README.md#自動ブロック)。

## 3.5 ブロックリスト（広告・不正サイト）

`conf/adlists.txt` に書いたリストを、次のコマンドで Pi-hole に登録する（登録済みは飛ばし、最後に gravity を更新する）。

```bash
bash scripts/add_adlists.sh
```

| リスト | 中身 |
|---|---|
| StevenBlack Unified | 広告・マルウェア（Pi-hole の標準） |
| HaGeZi Pro | 広告・トラッカー・ポップアップ。ブロックの強さとサイトの壊れにくさのバランスがよい |
| HaGeZi Threat Intelligence Feeds (medium) | マルウェア・フィッシング・詐欺・クリプトジャックのドメイン |
| Phishing Army | フィッシングのドメイン |

- リストを足すときは `conf/adlists.txt` に 1 行足してスクリプトを流す。管理画面の Lists からでも足せる。
- もっと強く止めたいときは HaGeZi Pro を `pro.plus.txt` に替える（そのぶん、見られなくなるサイトが出やすい）。
- 見られなくなったサイトは、管理画面の Query Log で赤い行を探して許可する（`pihole allow <ドメイン>`）。
- リストは週 1 回（日曜の早朝）に自動で取り直される。

## 4. 動いているかの確かめ方

```bash
dig @<HOST_IP> example.com        # 普通に IP が返る
dig @<HOST_IP> doubleclick.net    # 0.0.0.0 が返る（ブロック）
dig @<HOST_IP> dnssec-failed.org  # SERVFAIL（Unbound の DNSSEC 検証が効いている）
docker compose ps                 # unbound と pihole が healthy
curl -x http://<HOST_IP>:3128 https://example.com -o /dev/null -w '%{http_code}\n'   # 200（Squid）
```

## 5. Unbound の設定を変えるとき

1. 設定は `unbound/dns-stack.conf` に書く。中身は、イメージの標準設定（再帰解決・DNSSEC・root.hints）に足す分だけ。
2. 変えたら、次のどちらかで読み込ませる。
   - `docker kill -s HUP unbound`：設定を読み直す。覚えている結果は消える。
   - `docker compose restart unbound`
3. ログは `docker logs unbound`。細かく見たいときは、設定に `verbosity: 2` を足す。

## 6. Squid

- 設定は `squid/squid.conf`、ブロックするドメインは `squid/deny-domains.txt`、URL の正規表現は `squid/deny-url.regex`、DoH のエンドポイントは `block/doh.txt`。
- 変えたら読み込ませる：`docker exec squid squid-gnutls -k reconfigure`（このイメージのコマンド名は `squid-gnutls`）。
- 設定の確認：`docker exec squid squid-gnutls -k parse`
- ログは `logs/squid/access-goaccess.log`。

## 7. 起動・停止・更新

```bash
docker compose up -d        # 起動。Unbound と Pi-hole はマシンを再起動しても自動で立ち上がる
docker compose up -d squid  # Squid は自動では立ち上がらない（restart: "no"）。使うときにこれで起動する
docker compose down         # 停止。Pi-hole の設定は pihole_data ボリュームに残る
docker compose logs -f pihole

# 更新：docker-compose.yml のタグ（2026.11.0 など）を新しい版に書き換えてから
docker compose pull && docker compose up -d
```

タグは版の番号で固定しているので、勝手に新しい版には変わらない。

### 見張り役（watchdog）

`scripts/watchdog.sh` が 1 分ごとに Unbound と Pi-hole を見て、止まっている・不調（unhealthy）・LAN の IP で名前が引けない、のどれかなら再起動する（Unbound → Pi-hole の順。Unbound が不調のあいだは Pi-hole に触らない）。Squid には触らない。

```bash
./scripts/install_watchdog.sh            # OS の systemd タイマーとして入れる（sudo を使う。動かすのは実行したユーザー、docker グループが要る）
./scripts/install_watchdog.sh --remove   # 外す
systemctl list-timers dns-watchdog.timer # 次に動く時刻
journalctl -u dns-watchdog               # 動いた記録
cat logs/watchdog.log                    # 直したときだけ書く
```

このマシン自身の DNS は Pi-hole に向けない（dns-stack が止まったときに、マシンから直せなくなるため）。

## 8. 困ったとき

| 症状 | 見るところ |
|---|---|
| `docker ps` が permission denied | `sudo usermod -aG docker $USER` のあと、ログインし直すか `newgrp docker` |
| `up` で 53 番が使用中 | `.env` の `HOST_IP` が `0.0.0.0` になっていないか（ホストの systemd-resolved とぶつかる） |
| 特定のサイトが表示されない | 管理画面の Query Log で赤い行を探し、許可する（`pihole allow`） |
| squid がすぐ止まる | `logs/squid` の持ち主が uid 584792 か（`sudo install -d -o 584792 -g 584792 logs/squid`）。`docker logs squid` |
| 名前が引けない | `docker compose ps` で unbound が healthy か。`docker logs unbound` |
| 再起動のあと unbound が "Address already in use" で起動しない | 別のコンテナが Unbound の IP（172.31.53.2）を取っている。Squid の IP 固定（`SQUID_IP`）より前の構成で起きた。見張り役がその相手を止めて Unbound を起動する |
| squid が終了コード 1 で起動をくり返す | 前回の PID ファイルが残っている：`docker exec squid rm -f /run/squid.pid` |
