# Creating the assessment IAM role

The read-only policy is embedded in the [top-level README](../../README.md) inside a collapsed
`<details>` block. [`assessor-readonly-policy.json`](assessor-readonly-policy.json) is the same
policy as a file, because copying JSON out of collapsed markdown is where mistakes get made.

An IAM **role** with short-lived credentials. **No IAM user, and no long-lived access key.**

## The supported path: a non-superuser database identity

The read-only guarantee needs **two** layers, and this page sets up both:

1. **IAM** (this policy) limits which AWS APIs the role can call and on which targets.
2. **The database** refuses writes, because the role connects as its own non-superuser database
   identity, `IAMR:redshift-apex-assessor`, holding only the `apex_diagnostic` role from
   [`diagnostic-role.md`](../../skills/redshift-recon/references/diagnostic-role.md)
   (`SYS:MONITOR` plus catalog read), **and** the administrator has revoked the write privileges
   every user inherits from `PUBLIC` (diagnostic-role.md section 4a). Redshift gives `PUBLIC`
   `CREATE` on schema `public` by default, so without that step the assessor can still create
   tables.

IAM alone cannot make SQL read-only: `redshift-data:ExecuteStatement` carries whatever SQL it is
given. If either layer is missing, the assessment is **not** read-only. The write probe in
diagnostic-role.md section 5d is the check.

What the policy grants on the database path, and why each piece is scoped:

| Statement | Actions | Scope |
|---|---|---|
| `DataApiOnTargetOnly` | `redshift-data:ExecuteStatement`, `ListDatabases`, `ListSchemas`, `ListTables`, `DescribeTable` | The one cluster ARN and the one workgroup ARN being assessed |
| `DataApiOwnStatementsOnly` | `DescribeStatement`, `GetStatementResult`, `ListStatements` | Only statements this role submitted (`redshift-data:statement-owner-iam-userid` = `${aws:userid}`). These actions have no resource type, so `Resource` must be `*`; the condition does the scoping |
| `ProvisionedDbAuthAsOwnIamIdentity` | `redshift:GetClusterCredentialsWithIAM` | The one `dbname` ARN. The database user is derived from the IAM role (`IAMR:redshift-apex-assessor`); the caller cannot choose another user |
| `ServerlessDbAuthAsOwnIamIdentity` | `redshift-serverless:GetCredentials` | The one workgroup ARN. Same identity mapping |

What it deliberately does **not** grant:

- **`redshift:GetClusterCredentials`.** It takes a caller-chosen `DbUser`, so the holder can request
  credentials for the admin user. `GetClusterCredentialsWithIAM` cannot.
- **`secretsmanager:GetSecretValue`.** Reading the cluster's admin (master) user secret makes the
  holder a database superuser.
- **`redshift-data:BatchExecuteStatement` and `CancelStatement`.** No skill needs them.

### Unsupported: the admin (master) user

Running an assessment as the admin user, through its Secrets Manager secret
(`--secret-arn`) or through `GetClusterCredentials` with a superuser `DbUser`, is **not
supported**. A superuser can write, so nothing on this page holds. Do not add those permissions to
the assessor role.

## Render the policy for your target

The file uses placeholders: account `111122223333`, Region `us-east-1`, `CLUSTER_ID`, `DATABASE`
and `WORKGROUP_ID`. Write a rendered copy rather than editing the file:

```bash
PROFILE=apex-lab              # a profile that can create roles
REGION=us-east-1
CLUSTER_ID=<cluster-identifier>          # provisioned target
DATABASE=<database-name>                 # provisioned target
WORKGROUP_ID=<workgroup-id>              # serverless target: the ID, not the name

# Derived rather than pasted: nothing to look up, and no account ID left behind
# in a copy of this file.
ACCOUNT=$(aws sts get-caller-identity --profile "$PROFILE" --query Account --output text)

# Serverless only. The workgroup ARN uses the ID, which get-workgroup reports.
# WORKGROUP_ID=$(aws redshift-serverless get-workgroup --workgroup-name <name> \
#   --profile "$PROFILE" --region "$REGION" --query workgroup.workgroupId --output text)

sed -e "s/111122223333/${ACCOUNT}/g" \
    -e "s/us-east-1/${REGION}/g" \
    -e "s/CLUSTER_ID/${CLUSTER_ID}/g" \
    -e "s/WORKGROUP_ID/${WORKGROUP_ID}/g" \
    -e "s/DATABASE/${DATABASE}/g" \
    misc/iam/assessor-readonly-policy.json > /tmp/assessor-readonly-policy.json
```

Assessing only a provisioned cluster, or only a workgroup? Leave the other placeholder as it is.
An ARN that names no real resource grants nothing.

## Create the role

```bash
CALLER_ROLE=Admin             # the role you already federate in as

# Trust policy: only the role you actually sign in with may assume this one.
# Scoping it to that role rather than to the account root keeps the blast radius small.
cat > /tmp/assessor-trust.json <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": { "AWS": "arn:aws:iam::${ACCOUNT}:role/${CALLER_ROLE}" },
      "Action": "sts:AssumeRole"
    }
  ]
}
EOF

aws iam create-role \
  --role-name redshift-apex-assessor \
  --assume-role-policy-document file:///tmp/assessor-trust.json \
  --description "Read-only role for Redshift APEX assessments" \
  --max-session-duration 3600 \
  --profile "$PROFILE"

aws iam put-role-policy \
  --role-name redshift-apex-assessor \
  --policy-name redshift-apex-readonly \
  --policy-document file:///tmp/assessor-readonly-policy.json \
  --profile "$PROFILE"
```

`--max-session-duration 3600` is the default and is deliberate: an assessment does not need a long
session, and a short one limits how long a leaked credential is useful.

## Set up the database identity

A database administrator runs the SQL in
[`diagnostic-role.md`](../../skills/redshift-recon/references/diagnostic-role.md) once, granting
`apex_diagnostic` to `"IAMR:redshift-apex-assessor"` and revoking the `PUBLIC` write defaults
(section 4a, which affects every non-superuser; read its warning first). Where to run it from is covered
[below](#where-the-administrator-runs-the-database-side-sql). The skills never run it.

## Use it

Add a profile that assumes the role. `source_profile` points at your federated profile, so **no
access key is ever written to disk** — the CLI calls `sts:AssumeRole` with your short-lived
credentials each time.

`~/.aws/config`:

```ini
[profile apex-assessor]
role_arn = arn:aws:iam::111122223333:role/redshift-apex-assessor
source_profile = apex-lab
region = us-east-1
```

Then point the tooling at it:

```bash
aws sts get-caller-identity --profile apex-assessor
```

Expect an ARN of the form `arn:aws:sts::111122223333:assumed-role/redshift-apex-assessor/...`.

For the Redshift MCP server, set `AWS_PROFILE` to `apex-assessor` in its `env` block. On a
provisioned cluster the MCP server does not pass a `DbUser`, so the Data API authenticates with
`GetClusterCredentialsWithIAM` as `IAMR:redshift-apex-assessor`, which is what this policy allows.

For the CLI fallback, pass `--cluster-identifier` (or `--workgroup-name`) and `--database` only.
Do not pass `--db-user` or `--secret-arn`; this policy refuses both paths.

## Verify it is actually read-only

Creating the role is not the same as confirming its limits. Run these **as the assessor profile**.

AWS side: the first must succeed and the rest must fail with `AccessDenied`:

```bash
P=apex-assessor
R=us-east-1

# must SUCCEED
aws redshift describe-clusters --profile $P --region $R --query 'Clusters[].ClusterIdentifier'

# must all FAIL
aws redshift delete-cluster --cluster-identifier <cluster-identifier> --skip-final-cluster-snapshot \
  --profile $P --region $R
aws redshift modify-cluster --cluster-identifier <cluster-identifier> --allow-version-upgrade \
  --profile $P --region $R
aws redshift get-cluster-credentials --cluster-identifier <cluster-identifier> \
  --db-user <admin-user> --profile $P --region $R
aws iam create-user --user-name should-not-work --profile $P
```

Database side: connected as the assessor, `usesuper` must be `false`, and every write probe in
[`diagnostic-role.md`](../../skills/redshift-recon/references/diagnostic-role.md) section 5d must
fail with a permission error.

```sql
SELECT current_user, usesuper FROM pg_user WHERE usename = current_user;
```

If any AWS-side "must FAIL" call succeeds, `usesuper` is `true`, or a write probe succeeds, the
setup is wider than intended and the assessment is not read-only. Fix it before assessing. The
5d guidance in `diagnostic-role.md` names the usual causes; the most common is `PUBLIC`'s default
`CREATE` on schema `public` (section 4a).

## Tear down

```bash
aws iam delete-role-policy --role-name redshift-apex-assessor \
  --policy-name redshift-apex-readonly --profile apex-lab
aws iam delete-role --role-name redshift-apex-assessor --profile apex-lab
```

---

# Where the administrator runs the database-side SQL

`GRANT ROLE sys:monitor ...` and the role setup in
[`diagnostic-role.md`](../../skills/redshift-recon/references/diagnostic-role.md) are one-time SQL
run by a **database administrator with their own administrative access**. This is not the
assessor role, and the skills never do it. Which paths exist depends on how the cluster is
reachable, and for a cluster that is not publicly accessible most of the obvious ones do not work.

## Data API through the AWS CLI — works regardless of network reachability

The Redshift Data API is an AWS-managed control-plane path, so **your machine does not need network
reachability to the cluster**. This is the only option verified against the CDK defect lab, whose
cluster reports `PubliclyAccessible = False` and sits in isolated subnets with no NAT gateway.

The administrator connects however their organisation normally grants admin access. The example
below uses the admin user's managed secret under the administrator's own profile (`apex-lab`).
**It is an administrator action only.** Never give the assessor role this secret.

```bash
P=apex-lab; R=us-east-1; C=<cluster-identifier>; DB=<database-name>
SECRET=$(aws redshift describe-clusters --cluster-identifier $C \
  --profile $P --region $R --query 'Clusters[0].MasterPasswordSecretArn' --output text)

ID=$(aws redshift-data batch-execute-statement \
  --cluster-identifier $C --database $DB --secret-arn "$SECRET" \
  --profile $P --region $R --query Id --output text \
  --sqls 'CREATE ROLE apex_diagnostic;' \
         'GRANT ROLE sys:monitor TO ROLE apex_diagnostic;' \
         'GRANT ROLE apex_diagnostic TO "IAMR:redshift-apex-assessor";' \
         'REVOKE CREATE ON SCHEMA public FROM PUBLIC;')

# ALWAYS check this. A returned Id means the statement was ACCEPTED,
# not that it succeeded.
aws redshift-data describe-statement --id "$ID" --profile $P --region $R \
  --query '[Status,Error]' --output text
```

Several statements at once need `batch-execute-statement` — `ExecuteStatement` takes a **single**
statement only. The batch runs as one transaction, so a failure rolls the whole set back, which for
a sequence of grants is the behaviour you want. Add the catalog grants from `diagnostic-role.md`
section 3 to the same batch.

The last statement, `REVOKE CREATE ON SCHEMA public FROM PUBLIC`, removes a Redshift default from
**every** non-superuser in that database, not only the assessor. Grant `CREATE ON SCHEMA public`
explicitly to the users and applications that rely on it before running the batch, and run the
`PUBLIC` grant checks in `diagnostic-role.md` section 4a. If the revoke is not acceptable in this
database, leave it out, but then the assessor can create tables there and the assessment is not
read-only.

`GRANT ... TO "IAMR:redshift-apex-assessor"` fails if that database user does not exist yet.
Redshift creates it on the role's first connection, so connect once as the assessor first (any
`SELECT 1` through the Data API), then run the grant.

## Query editor v2 — console, no local setup

An AWS-managed web SQL client. Requires one of the query editor v2 managed policies plus
`redshift:GetClusterCredentialsWithIAM` or `redshift:GetClusterCredentials`, per
[Configuring your AWS account](https://docs.aws.amazon.com/redshift/latest/mgmt/query-editor-v2-getting-started.html).
Those permissions belong to the administrator's own role, not to the assessor.

**It does reach a cluster with `PubliclyAccessible = False`.** Confirmed against the defect lab: the
cluster is listed and connectable in the editor. Query editor v2 connects server-side, so the
browser's own network path to the VPC is irrelevant.

For the administrator, connection options that work on a cluster created with
`ManageMasterPassword`:

- **AWS Secrets Manager** — the admin secret is listed, because Redshift tags managed secrets with a
  key of exactly `Redshift` and the editor filters on keys starting with that.
- **Temporary credentials using a database user name** — enter the admin user. Nothing is stored,
  so prefer this one.

Two that do not, and why:

- **Federated user** fails with `The RedshiftDbUser principal tag is required for a federated user
  connection`. Isengard federation does not set that principal tag, and it is set in IAM or the IdP
  rather than in the editor, so this option is a dead end here.
- **Temporary credentials using your IAM identity** connects as `IAMR:<role>`, which is a *different*
  database identity from the admin user: not a superuser, and holding no grants on user schemas. That
  is exactly what the assessor connection looks like, so it cannot run the setup grants itself.

Set **Database** to the cluster's actual database. The dialog defaults to `dev`, which may not
exist on your cluster.

## psql, DBeaver, any local client — does not work here

The lab cluster is not publicly accessible and its VPC has no NAT gateway and no VPN, so the
endpoint resolves to a private address your machine cannot route to. Port 5439 will not open. Reaching
it would need a bastion inside the VPC, Client VPN or Direct Connect, or making the cluster publicly
accessible — and the last of those would break the lab's deliberate configuration.

## Which database identity receives the grant

The grant goes to the identity the **assessor** connects as. Getting it wrong produces a grant that
looks applied and does nothing:

| Assessor connection path | Database identity | Grant syntax |
|---|---|---|
| IAM role via `GetClusterCredentialsWithIAM` / serverless `GetCredentials` (supported) | `IAMR:<role-name>` | `TO "IAMR:redshift-apex-assessor"` |
| Admin user via secret or `GetClusterCredentials` | the admin user | **unsupported** for assessments — superuser |
| IAM user | `IAM:<user-name>` | not applicable in Isengard — no IAM users |

The double quotes are required. An identity containing a colon is not a valid bare identifier.

## Confirm the assessor is not a superuser

A **superuser sees all rows** in the `SYS_*` views —
[SYS_QUERY_HISTORY](https://docs.aws.amazon.com/redshift/latest/dg/SYS_QUERY_HISTORY.html) states it
directly: "Superusers can see all rows; regular users can see only their own data." That is why the
non-superuser assessor needs `sys:monitor`, and why a superuser connection is not an acceptable
shortcut: it gets full visibility by also getting the ability to write.

```sql
SELECT current_user, usesuper FROM pg_user WHERE usename = current_user;
```

Run as the assessor, `usesuper` must be `false`.

**Do not use "how many distinct users are visible in SYS_QUERY_HISTORY" as the only test on a
single-user cluster.** It is the check suggested by `diagnostic-role.md` verification 5b and it is a
good check in general, but on a cluster where only one identity has ever connected it returns `1`
whether `sys:monitor` is active or not. Check the role grant directly with verification 5a.
