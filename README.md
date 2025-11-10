# README

（今回の学びを反映して、Railsデフォルトを極力いじらず、database.yml の production は primary だけにしています。）

1) 最終版 deploy.yml
```
service: security-vulnerability-kamal-pg
image: komochi/security_vulnerability_kamal_pg

servers:
  web:
    - 57.183.11.38

registry:
  username: komochi
  password:
    - KAMAL_REGISTRY_PASSWORD
```

# Postgres をアクセサリとして起動（新規 or 空ボリューム前提）
```
accessories:
  db:
    image: postgres:16
    host: 57.183.11.38
    env:
      secret:
        - SECURITY_VULNERABILITY_KAMAL_PG_DATABASE_PASSWORD  # ← .kamal/secrets から渡す
      clear:
        POSTGRES_USER: security_vulnerability_kamal_pg
        POSTGRES_PASSWORD: ${SECURITY_VULNERABILITY_KAMAL_PG_DATABASE_PASSWORD}
        POSTGRES_DB: security_vulnerability_kamal_pg_production
    volumes:
      - "postgres_data:/var/lib/postgresql/data"
    # （必要なら）公開ポート: - "5432:5432" だが、基本は同ネットワーク内通信に留めるのが安全

env:
  secret:
    - RAILS_MASTER_KEY
    - SECURITY_VULNERABILITY_KAMAL_PG_DATABASE_PASSWORD
  clear:
    RAILS_ENV: production
    RAILS_LOG_TO_STDOUT: "1"
    # Rails を UNIXソケットではなく TCP でDB接続させる
    PGHOST: security-vulnerability-kamal-pg-db
    PGPORT: "5432"
    # database.yml が参照するパスワード環境変数
    # （DATABASE_URL は渡さない：database.yml に任せる）

volumes:
  - "security_vulnerability_kamal_pg_storage:/rails/storage"

asset_path: /rails/public/assets

builder:
  arch: amd64

ssh:
  user: ec2-user
  keys:
    - ~/.ssh/for_educate.pem

aliases:
  console: app exec --interactive --reuse "bin/rails console"
  shell: app exec --interactive --reuse "bash"
  logs: app logs -f
  dbc: app exec --interactive --reuse "bin/rails dbconsole"
  seed: app exec --interactive --reuse "bin/rails db:seed"
  prep: app exec --interactive --reuse "bin/rails db:prepare"
```

ポイント

DATABASE_URL は渡さない（Railsの標準 database.yml を活かす）

PGHOST/PGPORT を clear で渡す（UNIX ソケットではなく TCP で確実に接続）

DBユーザー/DB名はアクセサリ側で初期作成（空の postgres_data を使う前提がラク）

2) 最終版 config/database.yml（production のみ抜粋）
```
default: &default
  adapter: postgresql
  encoding: unicode
  pool: <%= ENV.fetch("RAILS_MAX_THREADS", 5) %>
  variables:
    statement_timeout: 15s

production:
  primary:
    <<: *default
    database: security_vulnerability_kamal_pg_production
    username: security_vulnerability_kamal_pg
    password: <%= ENV["SECURITY_VULNERABILITY_KAMAL_PG_DATABASE_PASSWORD"] %>
    # host/port は PGHOST/PGPORT を使う（deploy.yml で渡しているのでここに直書き不要）
```

ポイント

副DB（cache/queue/cable）は削除（まずは最小構成で安定稼働）

パスワードは ENV参照（deploy.yml 側で注入）

3) .kamal/secrets（サンプル）
# Docker Hub のトークンは環境から
KAMAL_REGISTRY_PASSWORD=$KAMAL_REGISTRY_PASSWORD

# Rails の master key を安全に読込
RAILS_MASTER_KEY=$(cat config/master.key)

# DB パスワード（本番は十分強い値に）
SECURITY_VULNERABILITY_KAMAL_PG_DATABASE_PASSWORD=change-me-to-strong


ポイント

今回の肝はこの変数名が database.yml と 一致していること

後から DB パスワードを変えるなら、DBユーザーのパスワード更新も必要（ALTER ROLE ...）

4) 手順（新規ボリューム＝一番ラクなパス）

EC2 で Docker が動くことを確認（省略）

アクセサリ DB を起動（空ボリューム前提）

```
kamal accessory boot db
# 初回はイメージpull→ボリューム生成→環境変数に基づいて
#   ユーザー=security_vulnerability_kamal_pg
#   DB=security_vulnerability_kamal_pg_production
# を自動作成
```

DB 生存チェック
```
docker ps --format '{{.Names}}\t{{.Status}}' | grep security-vulnerability-kamal-pg-db
docker run --rm --network kamal postgres:16-alpine \
  pg_isready -h security-vulnerability-kamal-pg-db -p 5432 -U security_vulnerability_kamal_pg
```

アプリをデプロイ

kamal deploy


DB マイグレーション/シード

# マイグレーション・作成・ロードを一気に
kamal prep
# 必要なら seed
kamal seed


これで /up が 200 を返し、アプリも DB につながります。

5) 既存ボリューム（postgres だけの状態）からの“途中復帰”手順

既に postgres_data にデータがあって、postgres（スーパーユーザー）しかいない場合は、
一度だけ 次を実行して、アプリ用のユーザーとDBを作成します。

# ユーザー作成（存在しなければ）
```
docker exec -it security-vulnerability-kamal-pg-db \
  psql -U postgres -d postgres -v ON_ERROR_STOP=1 -c \
"DO \$\$ BEGIN
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'security_vulnerability_kamal_pg') THEN
    CREATE ROLE security_vulnerability_kamal_pg LOGIN PASSWORD 'change-me-to-strong';
  END IF;
END \$\$;"

# DB 作成（存在しなければ）
docker exec -it security-vulnerability-kamal-pg-db \
  psql -U postgres -d postgres -v ON_ERROR_STOP=1 -c \
"SELECT 1 FROM pg_database WHERE datname='security_vulnerability_kamal_pg_production' \G" \
|| docker exec -it security-vulnerability-kamal-pg-db \
  psql -U postgres -d postgres -c \
"CREATE DATABASE security_vulnerability_kamal_pg_production OWNER security_vulnerability_kamal_pg;"


その後に：

kamal deploy
kamal prep
kamal seed   # 必要なら
```

6) 動作確認コマンド（困ったときの最短チェック）
# web コンテナ起動直後に、環境が正しく入っているか
```
WEB=$(docker ps -a --filter label=service=security-vulnerability-kamal-pg --filter label=role=web -q | head -1)
docker inspect "$WEB" --format '{{json .Config.Env}}' | jq -r '.[]' | egrep 'PGHOST|PGPORT|RAILS_ENV|SECURITY_VULNERABILITY_KAMAL_PG_DATABASE_PASSWORD'
```

# DB へアプリユーザーでログインできるか
```
docker run --rm --network kamal -e PGPASSWORD='change-me-to-strong' postgres:16-alpine \
  psql -h security-vulnerability-kamal-pg-db -U security_vulnerability_kamal_pg \
  -d security_vulnerability_kamal_pg_production -c "\conninfo"
```

7) “よくあるつまずき”対策メモ

DATABASE_URL を残したままだと、database.yml より優先されて別の資格情報で接続してしまう → 外すのが安全。

PGHOST/PGPORT を渡していないと Rails が UNIX ソケットに行こうとする → /var/run/postgresql/.s.PGSQL.5432 エラーに。

既存ボリュームに postgres しかいないのに、いきなりアプリで db:prepare →
「権限がなくて DB 作れない」 → 先に ユーザー/DB作成が必要。

cache/queue/cable を別DBにすると、その DB 作成権限 が必要になる。最初は primary だけに。

必要なら、このテンプレートをstaging／productionで共通化しつつ、値は .kamal/secrets と GitHub Actions の Secrets で切り替える運用サンプルも用意できます。
まずはこの構成で固めて、次に自動 seed（hook か CI の後続ステップ）を整備していきましょう。