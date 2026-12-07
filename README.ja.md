# Redshift APEX Skills

[English](README.md) | **日本語**

**シニア SA が Redshift を診断するときのチェック項目と判断基準を、AI エージェントに持たせる Skill 集です。**

「このクラスタ、RA3 に移していいの？」「なんか遅いんだけど何が悪いの？」「コスト削れる？」に対して、**根拠付きで採点されたレポート**が返ってきます。Skill は環境に書き込まない設計ですが、それが保証されるかはアクセスの設定次第です（下記参照）。

> **適用範囲と成熟度について。** 非本番利用を前提としたサンプルコードです。Skill は設計上
> read-only で、describe/get/list 系 API の呼び出しとシステムビューへの `SELECT` だけを行います。
> この読み取り専用の動作が**保証されるのは**、診断に使う identity が
> [`misc/iam/README.md`](misc/iam/README.md) の IAM ポリシーを使い、
> [`diagnostic-role.md`](skills/redshift-recon/references/diagnostic-role.md) の非 superuser の
> 診断用 DB ロールで接続し、Redshift が既定で `PUBLIC` に与えている書き込み権限を同ファイルの
> 4a 節のとおり取り消している場合に限ります。DB の superuser や管理者ユーザーのシークレットなど、
> それより広い認証情報を使うと、書き込みを止める仕組みはありません。これらの権限の設定と確認、
> およびどの環境を診断するかの判断は、利用者の責任です。
>
> 出力は判断材料であり、確定的な結論ではありません。**スコア測定は未実施です。** eval の
> baseline はすべて `status: NOT_MEASURED` のまま出荷されています。指摘内容・数値・提示
> される修正コマンドは、実行前にご自身の基準で検証してください。組織のセキュリティ、規制、
> コンプライアンス要件への適合については、各社のセキュリティおよび法務部門にご確認ください。

---

## 何を解決するのか

Redshift の状態評価は属人的になりがちです。

| よくある状況 | 何が起きているか |
|---|---|
| 「レビューしてもらったけど、人によって指摘が違う」 | チェック項目が個人の頭の中にあり、標準化されていない |
| 「遅いのはわかるが原因が特定できない」 | どのシステムビューを見れば切り分けられるかを知らないと辿れない |
| 「RA3 に移せるか聞いたら『たぶん大丈夫』と言われた」 | 移行前提条件（パッチバージョン、ストレージ上限、機能差分）が網羅されていない |
| 「コスト削減しろと言われたが、どこから手を付けるか」 | 金額に落ちていないので優先順位が付けられない |
| 「レポートに書かれた数字の根拠がわからない」 | 算出過程が残っていない |

Redshift の診断が特に難しいのは、**デプロイ形態によって見えるシステムビューが違う**からです。Provisioned single-AZ、Provisioned Multi-AZ、Serverless で使えるビューが異なり、これを知らずにクエリを投げると存在しないビューを叩いて失敗します。逆に、形態を確認せずに「エラーが出なかったから問題なし」と判断すると誤った結論になります。

この Skill 集は、その判断を明文化したものです。

## 誰がどう使うのか

2 つの利用形態を想定しています。

**① 顧客が自分で回す** — リポジトリのチェックアウトから `node misc/installer/bin/cli.mjs kiro` でインストールし、自分の AWS プロファイルで read-only 診断を走らせる。レポートが手元に出る。

**② 顧客が回し、SA / TAM が画面共有で助言する** — お客様が自分の端末・認証情報・エージェントで実行し、SA / TAM は画面共有で助言するだけの形式です。SA / TAM は接続しません（SA / TAM 自身の端末・認証情報・エージェントでお客様の環境に接続することはありません）。お客様が実行します。上記のアクセス設定（IAM ポリシー、非 superuser の診断用ロール、`PUBLIC` の書き込み権限の取り消し）が済んでいれば、チェックは読み取りだけで完結するので、根拠が積み上がっていく過程をその場で一緒に確認できます。本番クラスタに対して流すかどうかは、お客様が判断します。

## 何ができるのか

8 つの Skill があります。**普通の日本語で聞けば、リクエストの内容から Skill が選ばれます。**

> 振り分け精度はまだ測定していません。`triggering.json` と `evals.json` は 8 Skill 分ありますが、baseline は全て `status: NOT_MEASURED` です。スコア付き eval ハーネスが未接続なので、TPR×TNR の実測とスコアカード公開は未完了です。現時点では「自動で正しく振り分けられる」ことを保証できません。意図した Skill が動かない場合は `/apex:redshift-recon` のように直接指定してください。

| こう聞くと | 動く Skill | 返ってくるもの |
|---|---|---|
| 「このクラスタ何が動いてるの？引き継いだんだけど」 | `redshift-recon` | 構成・テーブル設計・ワークロード・連携の**事実一覧**（評価はしない） |
| 「クエリ 4471829 が急に 6 分かかるようになった」 | `redshift-query-tuning` | 時間内訳（プランニング/コンパイル/キュー待ち/実行）とボトルネックの特定、改善策 |
| 「本番クラスタの運用レビューして」 | `redshift-operation-review` | 10 領域を GREEN/AMBER/RED で判定、優先度付き是正リスト |
| 「Redshift のコスト、どこが無駄？」 | `redshift-cost-intelligence` | 6 次元のコスト診断、**金額と算出式付き**の finding、0-100 スコア |
| 「この DC2 クラスタ、RA3 に移せる？」 | `redshift-migration-check` | 移行レディネス 0-100、**ブロッカーがあれば 59 で打ち止め**、移行計画 |
| 「PCI-DSS 監査があるので固めたい」 | `redshift-security` | 7 層のセキュリティ姿勢診断、30/60/90 日の是正ロードマップ |
| 「新しい DWH の分散キーどう決める？」 | `redshift-best-practices` | 設計判断のルールとトレードオフ（**稼働環境不要**） |
| 「うちの DWH の構成図を書いて」「Serverless を選んだ理由を ADR にして」 | `redshift-design` | アーキテクチャドキュメント、Mermaid 図、ADR — **顧客が持ち帰って編集する成果物**。評価は返さない |

**`redshift-design` だけ性質が違いますが、これは意図的です。** 他の Skill は診断結果を返しますが、これは成果物を返します。判別基準は「出力が顧客の手元に残るドキュメントか、環境に対する判定か」です。「これって良いの？」は絶対にこの Skill ではありません。

### 何がうれしいのか

**1. 数字に必ず根拠が付く**

「30% くらい安くなります」は出力されません。出るのはこうです。

```
2 x ra3.4xlarge、$3.26/ノード/時（us-east-1 オンデマンド、Pricing API、2026-08-19 取得）
  = 2 x $3.26 x 730 = $4,759/月
Reserved 1年 no-upfront $2.09/ノード/時
  = 2 x $2.09 x 730 = $3,051/月
差額 $1,708/月（1年コミット、返金不可）
```

算出できない数字は**出さずに「UNKNOWN」と書き、何を調べれば確定するか**を書きます。

**2. 「確認できなかった」と「問題なし」を区別する**

権限不足やビュー不在でチェックできなかった項目は `UNKNOWN` になり、**GREEN にはなりません**。分母からも除外されます。「エラーが出なかったので合格」という最も危険な誤りを構造的に防いでいます。

**3. 環境を壊さない**

Skill は書き込み系の操作を実行しません。DB 側でも書き込みが拒否されますが、それはアクセスを手順どおりに設定した場合に限ります。手順とは、IAM ポリシー、非 superuser の診断用ロール、そして全ユーザーが `PUBLIC` から受け継ぐ書き込み権限の取り消し（[`diagnostic-role.md`](skills/redshift-recon/references/diagnostic-role.md) の 4a 節）です。この設定はお客様の責任で行うもので、5d 節の書き込みプローブで確認します。`VACUUM FULL` や `ALTER DISTKEY` が必要な場合は、コマンドと影響範囲（ロックが掛かる、ダウンタイムが発生する）を提示するだけです。実行判断はお客様に残ります。

**4. スコアが監査可能**

スコアは `100 - 減点合計` で、finding ごとの減点内訳が Master Finding List として表に出ます。「なぜ 72 点なのか」を後から検算できます。

---

## 導入手順

所要時間は 15 分程度です。

### 手順 1: 前提の確認

| 必要なもの | 確認コマンド |
|---|---|
| AWS CLI v2 | `aws --version` |
| 対象アカウントへの認証（SSO または AssumeRole） | `aws sts get-caller-identity --profile <p>` |
| 対応ハーネス | Claude Code / Kiro CLI / Amazon Q Developer CLI のいずれか |
| Node 18+（インストーラ実行用） | `node --version` |
| Python 3.10+（MCP server 用、任意） | `python3 --version` |

Windows では `node` と `aws` が WSL の PATH にはあって PowerShell には無いことが多いです。`node --version` が実際に答えるシェルからインストーラを実行してください。

**長期アクセスキーは不要です。** 既存の認証情報チェーン（SSO / AssumeRole）を使います。

### 手順 2: IAM 権限を付与する

診断に必要なのは**読み取り専用の権限だけ**です。プレースホルダ（`111122223333`、`us-east-1`、`CLUSTER_ID`、`DATABASE`、`WORKGROUP_ID`）を診断対象の値に置き換えてから、診断に使うロールにアタッチしてください。置き換えとロール作成の手順は [`misc/iam/README.md`](misc/iam/README.md) にあります。

<details>
<summary><b>読み取り専用 IAM ポリシー（クリックで展開）</b></summary>

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "RedshiftProvisionedRead",
      "Effect": "Allow",
      "Action": [
        "redshift:DescribeClusters",
        "redshift:DescribeClusterParameters",
        "redshift:DescribeClusterParameterGroups",
        "redshift:DescribeClusterSnapshots",
        "redshift:DescribeClusterSubnetGroups",
        "redshift:DescribeClusterVersions",
        "redshift:DescribeLoggingStatus",
        "redshift:DescribeNodeConfigurationOptions",
        "redshift:DescribeOrderableClusterOptions",
        "redshift:DescribeReservedNodes",
        "redshift:DescribeReservedNodeOfferings",
        "redshift:DescribeUsageLimits",
        "redshift:DescribeScheduledActions",
        "redshift:DescribeSnapshotSchedules",
        "redshift:DescribeSnapshotCopyGrants",
        "redshift:DescribeEventSubscriptions",
        "redshift:DescribeInboundIntegrations",
        "redshift:DescribeEndpointAccess",
        "redshift:DescribeAccountAttributes",
        "redshift:DescribeTags"
      ],
      "Resource": "*"
    },
    {
      "Sid": "RedshiftServerlessRead",
      "Effect": "Allow",
      "Action": [
        "redshift-serverless:GetWorkgroup",
        "redshift-serverless:GetNamespace",
        "redshift-serverless:ListWorkgroups",
        "redshift-serverless:ListNamespaces",
        "redshift-serverless:ListSnapshots",
        "redshift-serverless:ListRecoveryPoints",
        "redshift-serverless:ListUsageLimits",
        "redshift-serverless:ListScheduledActions",
        "redshift-serverless:ListSnapshotCopyConfigurations",
        "redshift-serverless:ListTagsForResource"
      ],
      "Resource": "*"
    },
    {
      "Sid": "DataApiOnTargetOnly",
      "Effect": "Allow",
      "Action": [
        "redshift-data:ExecuteStatement",
        "redshift-data:ListDatabases",
        "redshift-data:ListSchemas",
        "redshift-data:ListTables",
        "redshift-data:DescribeTable"
      ],
      "Resource": [
        "arn:aws:redshift:us-east-1:111122223333:cluster:CLUSTER_ID",
        "arn:aws:redshift-serverless:us-east-1:111122223333:workgroup/WORKGROUP_ID"
      ]
    },
    {
      "Sid": "DataApiOwnStatementsOnly",
      "Effect": "Allow",
      "Action": [
        "redshift-data:DescribeStatement",
        "redshift-data:GetStatementResult",
        "redshift-data:ListStatements"
      ],
      "Resource": "*",
      "Condition": {
        "StringEquals": {
          "redshift-data:statement-owner-iam-userid": "${aws:userid}"
        }
      }
    },
    {
      "Sid": "ProvisionedDbAuthAsOwnIamIdentity",
      "Effect": "Allow",
      "Action": "redshift:GetClusterCredentialsWithIAM",
      "Resource": "arn:aws:redshift:us-east-1:111122223333:dbname:CLUSTER_ID/DATABASE"
    },
    {
      "Sid": "ServerlessDbAuthAsOwnIamIdentity",
      "Effect": "Allow",
      "Action": "redshift-serverless:GetCredentials",
      "Resource": "arn:aws:redshift-serverless:us-east-1:111122223333:workgroup/WORKGROUP_ID"
    },
    {
      "Sid": "SupportingReadOnly",
      "Effect": "Allow",
      "Action": [
        "cloudwatch:GetMetricStatistics",
        "cloudwatch:ListMetrics",
        "cloudwatch:DescribeAlarms",
        "cloudwatch:DescribeAlarmsForMetric",
        "logs:DescribeLogGroups",
        "ce:GetCostAndUsage",
        "cloudformation:DescribeStackResources",
        "cloudformation:DescribeStackResourceDrifts",
        "cloudtrail:DescribeTrails",
        "ec2:DescribeVpcs",
        "ec2:DescribeSubnets",
        "ec2:DescribeSecurityGroups",
        "ec2:DescribeVpcEndpoints",
        "kms:DescribeKey",
        "kms:GetKeyRotationStatus",
        "iam:GetRole",
        "iam:GetRolePolicy",
        "iam:ListAttachedRolePolicies",
        "iam:ListAccessKeys",
        "s3:GetBucketVersioning",
        "s3:GetBucketPolicy",
        "s3:GetEncryptionConfiguration",
        "s3:GetLifecycleConfiguration",
        "s3:GetBucketObjectLockConfiguration",
        "servicequotas:ListServiceQuotas",
        "sts:GetCallerIdentity"
      ],
      "Resource": "*"
    }
  ]
}
```

</details>

**注意点:**

- `redshift-data:ExecuteStatement` は書き込みを含む任意の SQL を実行できる API で、IAM では SQL の内容を制限できません。**DB への書き込みが防がれるのは、ロールが自分専用の非 superuser の DB identity**（`IAMR:<role-name>`）で接続し、その identity が [`diagnostic-role.md`](skills/redshift-recon/references/diagnostic-role.md) の診断用ロールだけを持ち、**かつ** `PUBLIC` に既定で付いている schema `public` への `CREATE` を取り消した場合（同ファイルの 4a 節）に限ります。Redshift はこの既定権限を全ユーザーに与えるため、取り消さないと診断用 identity でもテーブルを作成できます。結果は 5d 節の書き込みプローブで確認します。Skill 側のルール（[`rules/AGENTS.md`](rules/AGENTS.md)）と Redshift MCP server の READ ONLY モードは、その上に重ねる追加の層であり、代わりにはなりません。
- このポリシーは `secretsmanager:GetSecretValue` と `redshift:GetClusterCredentials` を付与しません。DB 認証は `GetClusterCredentialsWithIAM`（Provisioned）または `redshift-serverless:GetCredentials` で、どちらもロール自身の identity に対応付けられます。**管理者（master）ユーザーでの接続はサポート対象外です。** superuser は書き込みができるためです。
- Data API のステートメントの状態と結果は、そのステートメントを投入したロールだけが読めます（`redshift-data:statement-owner-iam-userid`）。
- `ce:GetCostAndUsage` はコスト診断のみで必要です。不要なら削ってください。
- 権限が足りないと Skill は該当領域を `UNKNOWN` として**停止または degrade** します。黙って部分的な結果を出すことはしません。

### 手順 3: `SYS:MONITOR` を付与する（重要）

**これを飛ばすと診断結果が誤ったものになります。**

デフォルトでは、DB の identity は `SYS_*` モニタリングビューで**自分自身のクエリしか見えません**。この状態でワークロードを分析すると、「クラスタ全体の傾向」ではなく「接続ユーザー 1 人の傾向」を測ってしまいます。しかも出力は完全に見えるので、間違いに気づけません。

```sql
-- 診断が接続する非 superuser の identity に付与する
GRANT ROLE sys:monitor TO "IAMR:<role-name>";

-- 付与されたか確認
SELECT user_name, role_name
FROM svv_user_grants
WHERE role_name = 'sys:monitor';
```

Skill はロールの不在を検出すると**そこで停止**します。付与は永続的な権限変更なので、Skill 自身は実行しません。

DB 側で書き込みを拒否させるには、全ユーザーが `PUBLIC` から受け継ぐ schema `public` への `CREATE` も管理者が取り消します。この変更は DB 内のすべての非 superuser に影響するため、実行前に [`diagnostic-role.md`](skills/redshift-recon/references/diagnostic-role.md) 4a 節の注意を読み、実行後は 5d 節の書き込みプローブで確認してください。

> Multi-AZ クラスタでは `svv_user_grants` も参照できません（後述）。その場合 Skill は「確認不能」として扱います。

### 手順 4: アクセス経路を用意する

**推奨: Amazon Redshift MCP server**

SQL を **READ ONLY モード**で実行し、provisioned クラスタと serverless ワークグループの両方を自動検出します。Data API の submit → poll → fetch を 1 コールに畳んでくれます。

```bash
# uv をインストール（初回のみ）
curl -LsSf https://astral.sh/uv/install.sh | sh          # macOS/Linux
# powershell -c "irm https://astral.sh/uv/install.ps1 | iex"   # Windows

uv python install 3.10
```

MCP 設定ファイルに追記します。

- Kiro: `~/.kiro/settings/mcp.json`
- Amazon Q Developer CLI: `~/.aws/amazonq/mcp.json`
- Claude Code: 対応する設定ファイル

```json
{
  "mcpServers": {
    "awslabs.redshift-mcp-server": {
      "command": "uvx",
      "args": ["awslabs.redshift-mcp-server@latest"],
      "env": {
        "AWS_PROFILE": "your-profile",
        "AWS_REGION": "ap-northeast-1",
        "FASTMCP_LOG_LEVEL": "ERROR"
      },
      "disabled": false,
      "autoApprove": []
    }
  }
}
```

**MCP server 無しでも動きます。** その場合は AWS CLI と Redshift Data API に直接フォールバックします。必要な設定はプロファイルとリージョンだけです。

### 手順 5: Skill を配置する

インストーラを使うのが簡単です。Node 18+ のみ必要、依存パッケージなし。

チェックアウトから同梱のインストーラを実行します。

```bash
git clone <this-repo> && cd redshift-apex-skills

node misc/installer/bin/cli.mjs kiro --dry-run   # 何が書かれるか表示するだけ
node misc/installer/bin/cli.mjs kiro             # ~/.kiro/skills + ~/.kiro/steering
node misc/installer/bin/cli.mjs claude-code      # ~/.claude/skills + ~/.claude/commands/apex
node misc/installer/bin/cli.mjs q                # ~/.aws/amazonq/skills

node misc/installer/bin/cli.mjs kiro --skills redshift-recon,redshift-migration-check
```

既存ファイルは上書きせず `<名前>.bak-<時刻>` に退避します（`--force` で無効化）。

手で置く場合:

```bash
git clone <this-repo> && cd redshift-apex-skills

# Kiro CLI
mkdir -p ~/.kiro/skills ~/.kiro/steering/workflows
cp -r skills/* ~/.kiro/skills/
cp steering/redshift.md steering/apex.md ~/.kiro/steering/
cp steering/workflows/assessment.md ~/.kiro/steering/workflows/

# Claude Code
mkdir -p ~/.claude/skills ~/.claude/commands
cp -r skills/* ~/.claude/skills/
ln -sfn "$(pwd)/steering/commands/apex" ~/.claude/commands/apex
```

**`steering/` を丸ごとコピーせず、名前を指定してコピーしてください。** `steering/workflows/new-skill.md`
はリポジトリ保守用なので利用者のハーネスに入るべきではなく、`steering/commands/` は Claude Code の
スラッシュコマンドなので、`.kiro/steering/` に置くと `redshift.md` と合わせてルーティング表が二重に
ロードされます。

### Windows と WSL: ファイルが実際どこに行ったかを確認する

WSL 上で動く Node は **Linux 側の**ホームを返すため、WSL のシェルから `node misc/installer/bin/cli.mjs kiro`
を実行すると `/home/<you>/.kiro/` に書き込まれます。**Windows の Kiro IDE が読むのは `C:\Users\<you>\.kiro\`**
なので、そこには何も見えません。エラーは一切出ません — インストールは成功と報告され、どの Skill も
発火しないままになります。

インストーラは WSL を検出して警告し、書き込み先パスを表示します。それを読んでください。

```bash
# Windows の Kiro IDE、または Claude Code デスクトップを WSL のシェルから設定する場合:
node misc/installer/bin/cli.mjs kiro --home /mnt/c/Users/<you>

# WSL 内で動く Kiro CLI 向けなら、デフォルトの Linux ホームが正しい。
node misc/installer/bin/cli.mjs kiro
```

実行後は、ハーネスが実際に読むパスで確認します。

```bash
ls ~/.kiro/skills                        # WSL のハーネス
ls /mnt/c/Users/<you>/.kiro/skills       # Windows のハーネス、WSL から見る場合
```

**`rules/AGENTS.md` はインストーラが配置しません。** プロジェクトレベルのガードレールは各自のワークフローに属するものなので、勝手に注入しない設計です。手順 7 を参照してください。

> 可搬性の注記: Skill は `allowed-tools` という frontmatter キーを持ちます。Claude Code は解釈しますが、Kiro は「非対応」と警告を出します。**警告だけでロードは成功します。**
>
> Claude Code では、`allowed-tools` に書いたツールは Skill の実行中に確認プロンプトなしで動きます。どの Skill も `Read`・`Grep`・`Glob` だけを書いています。`aws` コマンドはすべて（describe/get/list 系を含む）、`redshift-data` による SQL フォールバック、レポートの書き出し、HTML 変換スクリプトの実行も、実行前に確認を求めます。
>
> `aws` コマンドを事前承認しないのは意図した設計です。`Bash(aws redshift describe-clusters *)` のようなルールは、前方一致した後ろの引数を何でも許します。AWS CLI の `--endpoint-url`、`--no-sign-request`、`file://` によるパラメータ読み込みも含まれます。これらを組み合わせると、`~/.aws/credentials` などのローカルファイルの中身を、確認プロンプトなしで任意のホストに送れてしまいます。Claude Code のドキュメントも、引数を絞り込もうとする Bash パターンは壊れやすいと注意しています。また、`SKILL.md` の frontmatter には deny ルールを書けません。`aws` コマンドは確認を求められたときに、引数を確かめてから承認してください。

### 手順 6: 動作確認

配置が正しいかを、環境に触らずに確認できます。

```
稼働環境を見ずに答えられる質問で試す:
  「Redshift の分散キーはどう選ぶべき？ファクトテーブルが3つのディメンションと結合する」
```

`redshift-best-practices` が起動し、判断ルールとトレードオフが返ってくれば配置は成功です。

次に環境へのアクセスを確認します。

```
  「Redshift クラスタの一覧を見せて」
```

クラスタが列挙されれば IAM 権限も通っています。エラーになる場合は、返ってきたメッセージに不足している権限名が含まれています。

---

## 最初の 1 回：運用レビューを流してみる

```
「本番の Redshift クラスタ dwh-prod の運用レビューをして」
```

**エージェントが最初にやること（pre-flight）**

いきなりチェックを始めません。次の 4 点を確認し、1 つでも欠けていれば止まります。

1. デプロイ形態（Serverless / Provisioned Multi-AZ / Provisioned single-AZ）とシステムビューの利用可否
2. 対象クラスタの特定（複数あって指定がなければ**聞き返します**。勘で選びません）
3. クラスタのステータスが `available` であること（リサイズ中などは事実が不安定）
4. `SYS:MONITOR` の保持

**出てくるレポート（抜粋）**

```markdown
# Redshift Operational Review — dwh-prod

DRAFT — for review. 実行前に必ず自分の環境で検証してください。

| 項目 | 値 |
|---|---|
| デプロイ形態 | Provisioned, single-AZ |
| システムビュー tier | full |
| 観測期間 | 2026-07-20 〜 2026-08-19（30 日） |

## Blockers
なし

## Critical Actions

| # | 領域 | Finding | 判定 | 是正 |
|---|---|---|---|---|
| 1 | Availability | single-AZ かつ relocation 無効、最新の手動スナップショットが 9 日前（自動保持 1 日に対して） | RED | 手動スナップショットを今すぐ取得し、自動保持を 7 日に引き上げ |
| 2 | Table design | stats_off が 10% 超のテーブルが 12 件、これらがブロック総量の 31% を占める | RED | 該当 12 テーブルに ANALYZE（テーブル名は Evidence 参照） |
| 3 | Monitoring | 監査ログは有効だが enable_user_activity_logging が off | AMBER | パラメータを有効化（再起動が必要な場合あり） |

## Gaps
- Query performance: SYS:MONITOR 未保持のため UNKNOWN。付与後に再実行で確定します。
```

**ここで注目してほしい点:**

- Finding 2 は「12 / 240 テーブル」ではなく「**ブロック総量の 31%**」で重み付けされています。件数ではなくサイズで判定するルールです
- Finding 3 は「監査ログ有効」で終わらせず、**クエリ記録が実際には取れていない**ことを指摘しています。コンソール上は有効に見える最も多い落とし穴です
- Query performance は GREEN ではなく **UNKNOWN** です。測れなかったものを合格にしません

---

## デプロイ形態で読めるものが変わる

Skill が毎回最初に形態を確定させる理由です。

| 形態 | 利用できるシステムビュー | 認証情報 API |
|---|---|---|
| Provisioned, single-AZ | `SYS_*`、`SVV_*` 全部、加えて `STL_*` `STV_*` `SVL_*` `SVCS_*` | `redshift:GetClusterCredentialsWithIAM` |
| Provisioned, **Multi-AZ** | **`SYS_*` のみ** — `STL_/STV_/SVL_/SVCS_/SVV_` は全部無効 | `redshift:GetClusterCredentialsWithIAM` |
| Serverless | `SYS_*` と `SVV_*` の**サブセット** | `redshift-serverless:GetCredentials` |

**Multi-AZ は Serverless より厳しい**という点が直感に反します。`SVV_` も落ちます。
（[Multi-AZ の制限事項](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html)）

**Serverless 行の「サブセット」は、こちらとしても納得している書き方ではありません。** どの `SVV_` ビューが残るのかを AWS が列挙しておらず、その代わりになる一覧もここでは出せません。これはサービス側の制約として残っている未解決の穴です。Skill 側の扱いとしては、存在しなかったビューは理由付きで `UNKNOWN` として報告し、別のビューで黙って埋めることはしません。

実務上の影響:

- **Multi-AZ ではテーブル設計を診断できません。** `SVV_TABLE_INFO` が存在せず、diststyle・sortkey・skew・unsorted・stats_off を同時に返す `SYS_*` の代替がないためです。この場合 Skill は代替ビューで埋めるのではなく `UNKNOWN` を返します
- **お客様のツールが `STL_`/`SVL_`/`SVV_` を参照していると、Serverless や Multi-AZ への移行で壊れます。** しかもエラーは移行後に出ます。`redshift-migration-check` はクエリ履歴からこれを検出し、機能互換性の finding として扱います

---

## Skill 一覧

| Skill | 役割 | 使う場面 |
|-------|------|---------|
| [`redshift-recon`](skills/redshift-recon/) | discovery | 引き継ぎ直後、移行やレビューの前。構成・テーブル設計・ワークロード・連携の**事実**を出す。**採点も推奨もしない** |
| [`redshift-query-tuning`](skills/redshift-query-tuning/) | diagnosis | 特定のクエリが遅いとき。時間内訳と実行計画からボトルネックパターンに対応付ける |
| [`redshift-operation-review`](skills/redshift-operation-review/) | judgment | 定期レビュー、本番投入前。10 領域を GREEN/AMBER/RED で判定。**レポート規約の正典を所有** |
| [`redshift-cost-intelligence`](skills/redshift-cost-intelligence/) | judgment | FinOps レビュー、コスト削減の起点。6 次元、金額付き、0-100 |
| [`redshift-migration-check`](skills/redshift-migration-check/) | judgment | DC2/DS2 → RA3/RG、Provisioned → Serverless の可否判断。0-100 と hard blocker |
| [`redshift-security`](skills/redshift-security/) | advisory | 監査対応、ハードニング。7 層診断と 30/60/90 ロードマップ |
| [`redshift-best-practices`](skills/redshift-best-practices/) | advisory | 設計フェーズ。**稼働環境が無くても答えられる**判断 |
| [`redshift-design`](skills/redshift-design/) | artifact | 成果物が必要なとき。アーキテクチャドキュメント、Mermaid 図、ADR。**ドキュメントを作る。評価も採点もしない** |

### 役割分離が構造的に重要な理由

`redshift-recon` は事実だけを報告し、判定を一切下しません。judgment 系は discovery を再実装しません。

recon が「それは良いのか」にも答え始めた瞬間、他のすべての Skill はその判定を複製するか矛盾するかになります。**事実は Skill 間で安く共有できますが、判定はそうではありません。** 1 つの finding に対する判定は 1 つの Skill だけが下し、他は引用します。

### 複数の Skill をまたぐとき

「移行してコストを下げたい」のようなリクエストは順序が決まっています。

| リクエストの内容 | 順序 |
|---|---|
| 現状把握 + 評価 | `recon` を先に流し、その YAML を `operation-review` に渡す。**recon に採点させない** |
| 移行 + コスト | 主が `migration-check`（**移せるか**）、副が `cost-intelligence`（**移すべきか**）。**移行がブロックされていれば安くなりません** |
| 全体の姿勢 + 特定クエリ | 主が `operation-review`、その後 `query-tuning`。**1 本のクエリでクラスタを評価しない** |
| コスト + 性能 | トレードオフが発生します。黙って片方を最適化せず、トレードオフを明示します |
| 移行 + 設計書 | 主が `migration-check`（移行が可能か）、その後 `redshift-design` で目標構成のドキュメントを作成。**ブロックされている移行の設計書は作りません** |
| 設計ルール + 成果物 | ルールは `redshift-best-practices`、ドキュメント化は `redshift-design`。作るドキュメントが無いなら best-practices 単独 |

詳細は [`steering/workflows/assessment.md`](steering/workflows/assessment.md)（5 フェーズ、4 STOP ゲート）にあります。

---

## 他の Redshift Skill との関係

置き換えではなく、組み合わせて使います。

| Skill | 所有範囲 | APEX が委譲する場面 |
|---|---|---|
| `redshift-guide`（AWS 公式） | SQL 方言、DDL、`COPY`/`UNLOAD`、メタデータ探索、Data API の仕組み | 「このクエリはどう書く」「なぜ `SUBSTR` が失敗する」「COPY エラー」「PostgreSQL との差異」 |
| `querying-aws-redshift`（AWS 公式） | `SYS_*` ログを S3 Tables / Iceberg に publish してクラスタ外で参照 | 保持期間を超えた過去のシステムテーブル分析 |
| `migrating-to-amazon-redshift`（AWS 公式） | 他プラットフォーム（Teradata 等）から Redshift **への**移行 | ソース側のスキーマと SQL の変換 |
| **Redshift APEX**（本リポジトリ） | 環境診断、スコアリング、**Redshift の形態間**の移行レディネス、コスト効率、レポート | — |

APEX は環境を診断し、`redshift-guide` は正しい Redshift SQL を書きます。

---

## アクセスモデル（安全性）

すべての Skill は**お客様環境に対して読み取り専用で動くように設計**されています。右の列は Skill が行わない操作です。AWS と DB がこれらの操作を拒否するのは、冒頭の注記のとおりにアクセスを設定した場合に限ります。設定とは、IAM ポリシー、非 superuser の診断用ロール、[`diagnostic-role.md`](skills/redshift-recon/references/diagnostic-role.md) 4a 節の `PUBLIC` の権限の取り消しです。それより広い認証情報を使うと、書き込みを止める仕組みはありません。

| Skill が行うこと | Skill が行わないこと |
|---|---|
| 読み取り専用 AWS API（`Describe*`、`List*`、`Get*`） | クラスタ、ワークグループ、パラメータグループ、スナップショットの変更 |
| システムビューとカタログへの `SELECT` | あらゆる DDL / DML — `VACUUM`、`ANALYZE`、`ALTER TABLE` を含む |
| CloudWatch のメトリクス・アラーム読み取り | IAM ロール、DB ユーザー、DB ロールの作成・変更 |
| ワークスペース内でのレポート生成 | ワークスペース外への書き込み |

書き込みを伴う是正策（`ALTER TABLE ... ALTER DISTKEY`、`VACUUM FULL`、`GRANT`、リサイズ）は、**お客様が実行するコマンドとして影響範囲付きで提示**されます。`ALTER DISTKEY` と `VACUUM FULL` は本番テーブルにロックを取り、リサイズはダウンタイムを伴います。その判断はお客様に属します。

**IAM ユーザーや長期アクセスキーを作成する提案は行いません。** IAM ロールと短期認証情報、IAM Identity Center、Secrets Manager を使います。

**クエリテキストは出力しません。** `SYS_QUERY_TEXT` や `STL_QUERY` は `INSERT`/`UPDATE`/`DELETE` のリテラル値をそのまま保持しています。レポートには `query_id` を書き、必要なら正規化した形だけを載せます。

---

## トラブルシューティング

| 症状 | 原因と対処 |
|---|---|
| Skill が起動しない | `~/.kiro/skills/` または `~/.claude/skills/` に `SKILL.md` が配置されているか確認。ハーネスの再起動が必要な場合があります |
| Kiro で `allowed-tools` の警告が出る | 想定どおりです。警告のみでロードは成功します |
| 「複数のクラスタがあります。どれですか」と聞かれる | 仕様です。勘で選ばず聞き返します。クラスタ識別子を指定してください |
| ほとんどの領域が UNKNOWN になる | IAM 権限不足、または `SYS:MONITOR` 未付与。レポートの Gaps セクションに不足内容が書かれています |
| テーブル設計が UNKNOWN のまま | Multi-AZ クラスタでは `SVV_TABLE_INFO` が存在しません。仕様です。single-AZ にリストアしたコピーで診断するか、superuser にビュー出力を提供してもらってください |
| コスト診断の金額が全部 UNKNOWN | Cost Explorer / CUR が参照できていません。`ce:GetCostAndUsage` 権限と、Cost Explorer が**`us-east-1`（グローバルエンドポイント）**であることを確認してください |
| ワークロードの数字が実態と合わない | `SYS:MONITOR` 未付与で 1 ユーザー分しか見えていない可能性があります。`scope: caller_only` と出ていればこれです |

---

## 開発者向け

### 構造ゲート

[`.github/workflows/hygiene.yml`](.github/workflows/hygiene.yml) 経由で PR ごとに実行されます。ローカルでも動きます。

```bash
bash misc/run-all-gates.sh      # CI のゲートをまとめてローカル実行
```

個別に実行する場合:

```bash
bash misc/check-references.sh   # 参照先ファイルの存在確認、相対リンク切れ検出
bash misc/check-hygiene.sh      # frontmatter、description 上限、evals カバレッジ
bash misc/verify-vendor.sh      # vendor 済みツリーが .vendor-sha と一致し、帰属表記があるか
```

`check-references.sh` は実際に起きた障害への対策です。`SKILL.md` が `references/<x>.md` を読むよう指示していても、そのファイルが無いときに**エラーになりません** — エージェントはそのまま進み、欠けた部分を推測で埋めます。ある時点で 48 件が欠落していましたが、何も検出されませんでした。

`check-hygiene.sh` は許可された frontmatter キー、`description` の 1024 文字上限、Skill ごとの 8 positive / 8 negative の最低本数を強制します。

`verify-vendor.sh` はサードパーティ製コンテンツを守るためのゲートです。本リポジトリには該当するものが無く（[`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md) に記録してあります）、このゲートは「チェック対象 0 件」と報告します。将来 vendor したツリーが入ったときに、ローカルでの改変が気付かれずに通ってしまわないよう、接続したまま残しています。

`run-all-gates.sh` は CI のジョブをローカルで再現します。CI は push / PR のときしか動かないため、「ゲートが通っている」という主張を push 前に確認する手段がこれです。**SKIP は PASS と明確に区別して報告します。** ローカルでは既定で走らないゲートがいくつかあります — shellcheck が入っていない場合があり、AWS CLI のサブコマンド確認は `aws` が PATH にあることが前提、実インストールのゲートは `$HOME/.kiro` に書き込むため `--include-install` が必要、スコア付き eval はハーネスがそもそも無いので実行できません。いずれも PASS ではなく理由付きの SKIP として出ます。pre-push フックで使うなら `--strict` を付けて SKIP を非ゼロ終了にしてください。

**eval を CI でゲートするのは上流 APEX との意図的な差分です。** 上流は PR ゲート用に設計された hygiene チェッカーを同梱していますが、接続していません。構造ゲートを自動実行する一方で eval baseline を `NOT_MEASURED` のまま出荷している理由は [ADR 0005](docs/adr/0005-ci-gates-and-unmeasured-baselines.md) にあります。

### リポジトリ構成

| ディレクトリ | 役割 | 状態 |
|-----------|------|------|
| `skills/` | エージェントが**何を知っているか** | 自前 8 Skill、reference 61 件 |
| `steering/` | エージェントが**どう案件を進めるか** | 完了 |
| `rules/` | エージェントが**どう振る舞うか** | 完了 |
| `docs/adr/` | 設計判断（却下した選択肢も記録） | ADR 7 件 |
| `misc/evals/` | 5 層の評価フレームワーク | `triggering.json` / `evals.json` は自前 8 Skill 全部。baseline は全て `status: NOT_MEASURED` |
| `misc/tools/` | レポート変換（`report_to_html.py`） | 完了 |
| `misc/check-*.sh`, `misc/run-all-gates.sh` | 構造ゲート | 完了 |

上の表は「実際に存在するもの」を書いています。未完了の部分が暗示ではなく明示されるようにするためです。**どの Skill もスコア測定は済んでいません。** eval ハーネスが未接続なので、誰も測っていない数値を書く代わりに baseline は全て `NOT_MEASURED` としています。

### 設計判断

[`docs/adr/`](docs/adr/) に、リポジトリの形から逆算しないと分からない判断を記録しています — なぜクエリチューニングが単一クエリ限定の別 Skill なのか、なぜ system view の階層が 2 つではなく 3 つなのか、なぜ read-only の担保をデータベースロールに置いたのか。各 ADR には却下した選択肢とその理由が書かれています。

### Steering

| ファイル | 役割 |
|------|------|
| [`steering/redshift.md`](steering/redshift.md) | サービスハブ — 形態判定、pre-flight ゲート、ルーティング、重複時の順序付け |
| [`steering/apex.md`](steering/apex.md) | メタハブ — 貢献者向け操作 |
| [`steering/workflows/assessment.md`](steering/workflows/assessment.md) | 案件プレイブック — 5 フェーズ、4 STOP ゲート |
| [`steering/workflows/new-skill.md`](steering/workflows/new-skill.md) | Skill 追加、evals の後付け |
| [`steering/commands/apex/`](steering/commands/apex/) | スラッシュコマンドのエントリポイント |

**判定基準:** steering を全部消しても、エージェントは正しい答えを知っている（知識は Skill が持つ）。しかし案件をどう進めるかは分からなくなる。

**ワークフローと Skill の切り分け:** 同僚に*「関連するときに読んでおいて」*と伝える内容なら Skill の知識。*「私が言ったらこの手順に従って」*ならワークフロー。

### Skill を追加する

[`steering/workflows/new-skill.md`](steering/workflows/new-skill.md) に 6 フェーズの手順があります。守るべき不変条件:

- **役割分離** — discovery は採点しない、judgment は discovery を再実装しない
- **読み取り専用** — 書き込みはお客様実行のコマンドとして提示
- **参照先ファイルは必ず存在する** — チェックが必要とする reference は同じ変更で追加する
- **事実は AWS ドキュメントで検証する** — 確認できないものは `要検証` と明示する

---

## 免責

教育・デモ目的のサンプルコードです。レビュー、テスト、検証なしに本番環境でそのまま使うことを意図していません。診断のアウトプットは**人間のレビュー用のドラフト**です。実行前に必ず自分の環境で各推奨事項を検証してください。

## セキュリティ

詳しくは [CONTRIBUTING](CONTRIBUTING.md#security-issue-notifications) を参照してください。

## ライセンス

MIT-0.
