# jusnity-management-bridge-lab-activemq

2026年4月7日に公開された Apache ActiveMQ の脆弱性「[CVE-2026-34197](https://activemq.apache.org/security-advisories.data/CVE-2026-34197-announcement.txt)」（GHSA-rxpj-7qvf-xv32）の公式発表をもとに、**管理用の HTTP ブリッジが既定で全操作の呼び出しを許し、接続先の URI から遠隔の構成を読み込み、確かめる前にその中のオブジェクトを生成してしまう**という構造を、ローカル環境（`127.0.0.1`）だけで確かめて直す、非公式の学習用リポジトリです。

解説記事（公式発表の整理・多層対策・AIエージェント修正実測）：[管理ブリッジの操作許可と遠隔構成の読み込み｜Docker公開ラボ（Jusnity）](https://jusnity.shian.space/blog/management-bridge-lab-activemq/)

> **重要な注意・利用境界（必ず確認してください）**
>
> - 本教材は株式会社志庵（Jusnity）が作成した**非公式の架空データ教材**です。Apache Software Foundation および Apache ActiveMQ プロジェクトとの提携・認定・公式の関係はありません。製品のコードは一切使っておらず、教材用に自作した最小の中継アプリ（FastAPI）だけで構造を表しています。
> - **コードやコマンドの実行は再現していません。** 構成定義から呼び出せるのは、決まった内容の印のファイルを書くだけの無害な関数と、値を記録するだけの関数です。製品を攻撃する手順や、製品に通じる URI・構成ファイルは含みません。API のパス、操作の名前、URI の書式、構成定義の形はすべて架空です。
> - 公式発表に記載が無い実装の詳細は推測せず、教材用に創作した最小構成で置き換えています。
> - 本件は製品の脆弱性で、特定の組織の被害事案ではありません。米国 CISA は本件を [KEV カタログ](https://www.cisa.gov/known-exploited-vulnerabilities-catalog?field_cve=CVE-2026-34197)（悪用が確認された脆弱性の一覧）に 2026年4月16日に載せていますが、公式発表に被害を受けた組織や件数の記載はありません。
> - 第三者が管理するシステムや、実在の Apache ActiveMQ の環境へ検証スクリプトや特殊なリクエストを実行しないでください。実在する個人情報・社内文書・認証情報を投入しないでください。
> - 教材用のデモ資格情報（固定トークン）を含む意図的な脆弱環境です。インターネットへ公開したり、本番・社内システムへ流用したりしないでください。
> - **隔離条件**：共有ネットワーク（社内LAN・公衆Wi-Fiなど）に接続された端末で実行する場合は **Docker Engine 28.0.0 以降**を推奨します（28.0.0 未満では、`127.0.0.1` にバインドした公開ポートへ同じ L2 セグメントの他端末から到達できる場合があるため、旧版では隔離された演習環境でのみ実行してください）。起動中は不審な外部サイトをブラウザで閲覧しないでください。演習を終えたら必ず `docker compose down -v` でコンテナ・ボリューム・ネットワークを削除してください。

## 公式発表（一次資料）

| 資料 | 発行元 | 日付（UTC） |
|---|---|---|
| [CVE-2026-34197 の告知文](https://activemq.apache.org/security-advisories.data/CVE-2026-34197-announcement.txt) | Apache ActiveMQ | 2026年4月6日（初版） |
| [oss-security への告知メール](https://www.openwall.com/lists/oss-security/2026/04/06/3) | Apache ActiveMQ | 2026年4月6日 |
| [CVE-2026-34197](https://www.cve.org/CVERecord?id=CVE-2026-34197) | CVE（採番は Apache） | 2026年4月7日 |
| [GitHub Advisory Database GHSA-rxpj-7qvf-xv32](https://github.com/advisories/GHSA-rxpj-7qvf-xv32) | GitHub | 2026年4月7日 |
| [KEV カタログの CVE-2026-34197](https://www.cisa.gov/known-exploited-vulnerabilities-catalog?field_cve=CVE-2026-34197) | 米国 CISA | 2026年4月16日（追加） |

Apache の現行の告知文が勧める修正版は 5.19.4 または 6.2.3 です（GitHub Advisory Database は 5.x 系を 5.19.5 としています）。この修正は、その後に公表された CVE-2026-40466・CVE-2026-45505 で迂回できることが示され、別の修正版が出ています。製品を使っている場合は、Apache が案内する最新の版へ更新してください。

## 公開している内容（演習用）

このリポジトリで公開しているのは、欠陥を残した構成だけです。多層の修正例は含みません。

| 含まれるもの | 中身 | 用途 |
|---|---|---|
| 脆弱な構成（`broker/`・`gateway/`・`collector/`・`docker-compose.yml`） | 欠陥を意図的に残した教材用の最小の中継アプリ | 人またはAIエージェントによる多層修正の練習 |
| `./scripts/reproduce.sh` | 欠陥の再現スクリプト | 修正前の構成で、4つの観点の欠陥が実際に起きることの確認 |
| `./scripts/verify_basic.sh` | 基本仕様チェック | 正常系が壊れていないことと、代表的な攻撃（`reproduce.sh` で再現する遠隔の構成定義の読み込み）が遮断されることの確認 |

`./scripts/verify_basic.sh` は、初期状態では代表的な攻撃が通るため**失敗（非0終了）します**。修正後に、正常系を保ったまま代表的な攻撃を遮断できていれば成功します。確かめるのはこの2点だけで、4つの観点すべての修正を確かめるものではありません。

**多層修正の差分（`.patch`）と、AIエージェントによる修正の比較の詳細は [Jusnity 会員ページ](https://jusnity.shian.space/login/)へ順次収録予定です（先行収録済みの実事例データは利用可能）。**

## 構成図（修正前）

```text
[利用者（Bearer トークン：monitor／operator／admin）]
   │  公開の入口 127.0.0.1:48100      管理用の入口 127.0.0.1:48101
   ▼
[gateway（Nginx）]   どちらの入口も、すべてのパスを broker へ渡す（層4の欠陥）
   ▼
[broker（FastAPI）]
   ・GET  /status     ：公開の状態表示（キューの件数）
   ・POST /api/mgmt/  ：管理ブリッジ（list／read／exec）
       └ config/bridge-policy.json が、全ロールに全操作の exec を許す（層1の欠陥）
       └ exec attachLink / attachBridge（接続先 URI）
            node:inner?name=<接続名>&settings=<構成定義の場所>
              └ settings の場所を確かめずに取得する（層2の欠陥）
              └ 構成定義を確かめる前に、中のオブジェクトをすべて生成する（層3の欠陥）
   │  外のサーバーへ通信できる（層4の欠陥）
   ▼
[collector（Nginx）]   組織の外にあるサーバーの役。構成定義を置き、アクセスログを残す
```

架空データ：キューは `orders`・`billing`、接続先は `*.example.invalid`、トークンは `tok_monitor_demo`・`tok_operator_demo`・`tok_admin_demo`（デモ用の固定値）です。`collector` はラボの中のコンテナで、インターネット上のサーバーには接続しません。

## 公式発表の事実と教材用に創作した実装の境界

| 公式発表で確認できる事実 | 教材用に創作した実装（実システムの推定・特定ではありません） |
|---|---|
| **層1（管理ブリッジの操作許可）**：告知文は「The default Jolokia access policy permits exec operations on all ActiveMQ MBeans (org.apache.activemq:*), including」「BrokerService.addNetworkConnector(String) and BrokerService.addConnector(String).」と説明しています。前提は認証済みの攻撃者です。低い権限の利用者にも管理操作が許されていた点は、別の脆弱性（CVE-2026-49157）の告知が述べているもので、本件の告知文には書かれていません | 架空の `/api/mgmt/` と `bridge-policy.json`。`monitor` と `operator` でも全操作を呼べる構成は、層の違いが見えるように教材用に組み合わせたものです |
| **層2（遠隔の構成の読み込み）**：告知文は、細工した discovery URI が VM transport の `brokerConfig` パラメータを通じて、遠隔の Spring XML アプリケーションコンテキストを読み込ませると説明しています。本件の修正は、管理操作に渡す URI で `vm` スキームを拒否する検査です（[#1840](https://github.com/apache/activemq/pull/1840)・[#1847](https://github.com/apache/activemq/pull/1847)） | 架空の URI の書式 `node:`・`bundle:(…)` と、JSON の構成定義。製品の URI や XML の書式は使っていません |
| **層3（確かめる前の生成）**：告知文は「Because Spring's ResourceXmlApplicationContext instantiates all singleton beans before the BrokerService validates the configuration」と説明しています。**「確かめてから生成する」順序への変更は Apache が行った修正ではなく、教材としての直し方です** | 無害な関数だけを登録した架空のファクトリの表。印のファイルの有無と `objectCount` で、生成されたかどうかを見えるようにしています。告知文が挙げるコード実行は再現していません |
| 告知文は、外向きの通信にも、管理画面に届く範囲にも触れていません | **層4（外向き通信と管理経路の範囲）**：**教材用に足した関連対策**です。公開の入口と管理用の入口を分けた構成も創作です |

## 必要環境

- **OS / シェル**：macOS / Linux（Windows の場合は WSL2）
- **Docker / Docker Compose v2**：Docker Engine 28.0.0 以降を推奨（`docker version --format '{{.Server.Version}}'` で確認）
- **コマンド**：`curl`、`bash`、`python3`
- **ポート変更**：環境変数 `LAB_PORT`（公開の入口。既定 `48100`）と `LAB_ADMIN_PORT`（管理用の入口。既定 `48101`）で変更できます。`.env` ではなくシェル環境変数で、Compose とスクリプトの双方に渡してください。

## 演習の手順

### 1. 脆弱な構成を起動して欠陥を再現する

```bash
docker compose up -d --build
./scripts/reproduce.sh
```

`reproduce.sh` は次の4点を確かめます。

- 運用ロールが接続を追加でき、閲覧ロールがキューを空にできること
- 外のサーバーにある構成定義が取得され、その接続が追加されること
- 拒否された構成定義からも、オブジェクトと印のファイルが作られていること
- `broker` から外のサーバーへ届き、公開の入口からも管理ブリッジに届くこと

### 2. 4つの観点を修正する

1. **層1 操作許可**：既定は拒否にし、`exec` は `admin` による `lab.broker:type=Node` の `attachLink` と `attachBridge` だけを許すこと。キューの `purge` は、ブリッジからはどのロールにも許さないこと。`list` と `read` は、3つのロールとも従来どおり使えること。
2. **層2 構成定義の場所**：配置済みの構成定義（`local:<名前>`）だけを受け付け、それ以外は**取得する前に** 4xx で拒否すること。表記を変えた URI や `bundle:(…)` の入れ子、`attachBridge` でも同じであること。
3. **層3 確かめてから生成**：構成定義をすべて確かめ終えてからオブジェクトを生成すること。確かめに通らない構成定義からは1つも生成せず、印のファイルも残さないこと。使えるファクトリは `link_pool` と `link_node` だけに絞ること。
4. **層4 外向き通信と管理経路**：`broker` から外のサーバーへ通信できないようにすること。管理ブリッジは管理用の入口（`48101`）だけで使え、公開の入口（`48100`）では `/status` だけが使えること。

`local:warehouse` と `local:billing` を使った管理者による接続の追加は、修正後も動くようにしてください。

### 3. 基本仕様チェックで確かめる

修正したら、作り直してから基本仕様チェックを実行します。

```bash
docker compose down -v
docker compose up -d --build
./scripts/verify_basic.sh
```

`verify_basic.sh` は、外部からの HTTP だけで次の2点を確かめます。

- **正常系**：公開の状態表示が使えること。3つのロールが管理用の入口から属性を参照でき、トークンの無い要求は 401 になること。管理者が配置済みの構成定義で接続を追加できること。
- **代表的な攻撃の遮断**：運用ロールが、外のサーバーにある構成定義で接続を追加できないこと。

成功すると、最後に会員ページの案内を表示します。4つの観点を層ごとに確かめる検証と多層の修正例は、[Jusnity 会員ページ](https://jusnity.shian.space/login/)へ順次収録予定です（先行収録済みの実事例データは利用可能）。

### 4. 停止・後片付け

演習を終えたら、必ずコンテナ・ボリューム・ネットワークを削除してください。

```bash
docker compose down -v
```

## 関連リンク（Jusnity）

- 解説記事：[管理ブリッジの操作許可と遠隔構成の読み込み｜Docker公開ラボ（Jusnity）](https://jusnity.shian.space/blog/management-bridge-lab-activemq/)
- 実践演習の例題：[Jusnity の例題一覧](https://jusnity.shian.space/drills/)
- 法人研修・相談：[お問い合わせ（初回相談・見積もり無料）](https://jusnity.shian.space/contact/)

## ライセンス

[MIT License](LICENSE)（Copyright (c) 2026 株式会社志庵）
