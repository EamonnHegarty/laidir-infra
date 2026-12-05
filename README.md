# laidir-infra

Terraform for **Láidir** (Irish for *strong*): a local-first workout tracker with a
Claude connector, so you can build a routine in chat and have it appear in the app.

This repo is one of three:

| Repo | What |
|---|---|
| **laidir-infra** (this) | AWS infrastructure: Terraform, GitHub OIDC, CI/CD |
| laidir-api | TypeScript Lambdas: REST API + MCP server, OpenAPI spec (source of truth) |
| laidir-mobile | Expo / React Native app (Android first), SQLite local-first, typed client from OpenAPI |

## Architecture

```mermaid
flowchart LR
  subgraph clients[Clients]
    app[Láidir app<br/>Expo · SQLite]
    claude[Claude<br/>custom connector]
  end

  subgraph aws[AWS account: fitness · eu-west-1]
    cognito[Cognito user pool<br/>managed login · PKCE<br/>clients: mobile · claude · devtools]
    signup[Lambda: signup<br/>pre sign-up check]
    apigw[API Gateway HTTP API<br/>per-route throttles]
    api[Lambda: api<br/>REST /v1/* · /health]
    mcp[Lambda: mcp<br/>/mcp + /.well-known]
    ddb[(DynamoDB<br/>single table · on-demand)]
    cw[CloudWatch alarms] --> sns[SNS]
    sns --> email[email to owner]
    sns --> breaker[Lambda: circuit-breaker<br/>throttles → 0]
  end

  subgraph gh[GitHub]
    infra[laidir-infra CI] -- OIDC --> plan_role[plan / apply roles]
    apici[laidir-api CI] -- OIDC --> deploy_role[UpdateFunctionCode role]
  end

  app -- sign in / sign up --> cognito
  claude -- OAuth --> cognito
  cognito -- trigger --> signup
  app -- JWT --> apigw
  claude -- Bearer token --> apigw
  apigw -- JWT authorizer --> api
  apigw -- token checked in Lambda --> mcp
  api --> ddb
  mcp --> ddb
  breaker -.-> apigw
  plan_role -.plan / apply.-> aws
  deploy_role -.code only.-> api & mcp & signup
```

**Why `/mcp` skips the gateway's JWT authorizer:** Claude starts sign-in only when it receives a
`401` with a `WWW-Authenticate: Bearer resource_metadata=...` header. API Gateway's built-in authorizer
returns a bare 401, so the MCP Lambda validates the Cognito token itself and returns the right header.

**Why there's no NAT, ALB, RDS or VPC:** nothing here needs a network. Everything is pay-per-request,
so idle cost is ~€0.

## Repo layout

```
bootstrap/          S3 state bucket (versioned, SSE, TLS-only). Applied once, by hand.
global/             Account-wide: GitHub OIDC provider, CI roles, permissions boundary, budget. Applied by hand.
modules/            Reusable modules (one concern each).
envs/prod/          The app, composed from modules. Applied by CI on merge to main.
.github/workflows/  pr.yml (checks + plan comment), deploy.yml (apply on merge).
docs/               Access patterns and design notes.
```

Each root has its own state file in `laidir-tfstate-<account-id>`, locked with S3-native lock files
(`use_lockfile = true`, Terraform ≥ 1.11). No DynamoDB lock table.

Every provider block sets `allowed_account_ids`, so Terraform refuses to run against any account
other than the workload account, even with the wrong `AWS_PROFILE`.

## CI/CD

```mermaid
flowchart LR
  branch[feature branch] --> pr[PR]
  pr --> checks[checks:<br/>fmt · validate · tflint · checkov]
  pr --> plan[plan envs/prod<br/>read-only role via OIDC]
  plan --> comment[PR comment:<br/>summary + full plan]
  checks & plan --> merge[merge to main]
  merge --> apply[re-plan + apply<br/>apply role · Environment prod]
  human[human with SSO] -. by hand .-> global[global/ and bootstrap/]
```

- `main` is protected: PRs only, checks must pass, branch must be up to date.
- The plan comment is updated in place on each push, and flags destroys and replaces with a warning.
- Deploy re-plans against live state instead of reusing the PR's plan, so a stale plan can't be applied.
- Applies are serialised with a concurrency group and never cancelled mid-run.
- Every third-party action is pinned to a full commit SHA (Dependabot keeps them current), so a hijacked tag can't
  run code with our AWS credentials. The PR comment is posted with the runner's built-in `gh`, not an extra action.
- Workflows from outside contributors need manual approval, and the default `GITHUB_TOKEN` is read-only.

### Security model

| Role | Trusted for (OIDC `sub`) | Can do |
|---|---|---|
| `laidir-gha-infra-plan` | `repo:EamonnHegarty@91144434/laidir-infra@1457972060:pull_request` | Read-only, plus write state lock files |
| `laidir-gha-infra-apply` | `repo:EamonnHegarty@91144434/laidir-infra@1457972060:environment:prod` | Read-only, plus writes scoped to `laidir-prod-*` |
| `laidir-gha-api-deploy-prod` | `repo:…/laidir-api@<id>:environment:prod` | `lambda:UpdateFunctionCode` on the api, mcp and signup functions, nothing else |

GitHub issues **immutable subject claims** for these repos: owner and repo numeric IDs are part of `sub`. If a repo is
deleted and someone recreates one with the same name, it gets a new ID and can't assume these roles.
Check a repo's format with `gh api repos/<owner>/<repo>/actions/oidc/customization/sub`.

- **No long-lived keys anywhere.** Humans use IAM Identity Center (SSO); CI uses OIDC.
- **Permissions boundary.** The apply role can only create IAM roles that carry `laidir-workload-boundary`,
  and it can't modify the boundary. So CI can't escalate past it, even with a bad PR.
- **CI can't edit its own access.** `global/` (the CI roles themselves) is applied by a human only.
- **CI can't read user data.** Both roles explicitly deny DynamoDB item reads, Cognito user listing and
  log reads, even though `ReadOnlyAccess` would allow them.
- Trust conditions use `StringEquals` on exact `sub` claims (no wildcards), and forks never get a token.

### Lambda code ownership

Terraform creates each function with placeholder code and ignores code changes
(`lifecycle { ignore_changes = [filename, source_code_hash] }`). The `laidir-api` repo's CI ships code with
`aws lambda update-function-code`. Terraform owns configuration (memory, env vars, IAM); the API repo owns code.

## Cost notes (personal scale)

| Service | Free allowance (always-free unless noted) | Expected |
|---|---|---|
| Lambda | 1M requests + 400k GB-s / month | €0 |
| DynamoDB on-demand | 25 GB storage; requests ~$0.63/M writes, ~$0.13/M reads | cents |
| API Gateway HTTP API | none on the paid plan; $1.00 / M requests | cents |
| Cognito (Essentials) | 10,000 monthly active users | €0 |
| CloudWatch | 10 alarms, 5 GB logs ingest | €0 (alarms kept ≤ 10) |
| S3 (state) | n/a | < €0.01 |
| Budgets | first 2 budgets free | €0 |

Guard rails: an account budget (€5, created by `global/`), the organization-wide €10 budget in the management account,
throttling on every API route (including a `$default` catch-all for unmatched paths), the cost circuit breaker below,
and short log retention.

### Circuit breaker

Three layers. Throttles cap the **rate** of requests; DynamoDB throughput ceilings cap the **cost per second** whatever
each request does; the circuit breaker caps the **duration**, which matters because Budgets lag by hours.

```mermaid
flowchart LR
  traffic[API Count > 2,000 in 5 min<br/>measured peak 18] --> alarm[alarm<br/>laidir-prod-api-request-flood]
  writes[table write units > 5,000 in 5 min<br/>measured peak 14] --> alarm2[alarm<br/>laidir-prod-table-write-flood]
  alarm --> sns[SNS]
  alarm2 --> sns
  sns --> breaker[laidir-prod-circuit-breaker] --> zero[every route's throttle = 0<br/>API answers 429]
  sns --> email[email to the owner]
  zero -. "alarm back to OK,<br/>then re-run deploy.yml" .-> restored[Terraform restores throttles]
```

| Route | Normal limit (rps / burst) |
|---|---|
| `GET /health`, `.well-known/*`, `$default` (unmatched paths) | 1 / 2 |
| `ANY /mcp` | 3 / 10 |
| `ANY /v1/{proxy+}` (JWT at the gateway) | 10 / 20 |

The request threshold sits below 300 × the `/v1` rate (3,000), so one client at the full `/v1` rate trips it. Request
counts alone don't see how big each write is (a push can carry 25 items of up to 350 KB), hence the write alarm.

| DynamoDB ceiling (`modules/data-table`) | Per second |
|---|---|
| Write request units, table and each GSI separately | 200 |
| Read request units, table and each GSI separately | 400 |

Above a ceiling DynamoDB throttles (the API answers 500 and the app retries on its next sync). Normal use is well under
1 unit per second. At the write ceilings, the table and both GSIs together cost roughly $1–2 per hour at most, so the
5–15 minutes before the breaker trips cost well under a dollar.

**Reset after a trip:**
1. Check the access logs (`/aws/apigateway/laidir-prod-access`) to see what happened.
2. Wait until the alarm is back to `OK` (traffic has stopped). If you reset while it's still in `ALARM`, it can't
   trip again, because alarms only act on state *changes*.
3. Re-run the deploy workflow; Terraform sees the zeroed throttles as drift and restores them:
   ```bash
   gh workflow run deploy.yml --repo EamonnHegarty/laidir-infra
   ```

**Test it** (takes the API down until reset):
```bash
aws cloudwatch set-alarm-state --alarm-name laidir-prod-api-request-flood --state-value ALARM --state-reason "manual test"
```

Deliberately **not** used: NAT Gateway (~€35/month), ALB, RDS, provisioned concurrency, customer-managed KMS keys
(~€1/month each; AWS-owned keys are used instead, with Checkov exceptions documented inline).

## First-time setup

Prerequisites: Terraform ≥ 1.11, AWS CLI v2, an SSO profile for the workload account (`fitness-admin`).

```bash
aws sso login --sso-session eamonn-sso
export AWS_PROFILE=fitness-admin
aws sts get-caller-identity   # Account must be 670518205160
```

**1. Bootstrap the state bucket** (local state, then migrate into the bucket):

```bash
cd bootstrap
terraform init
terraform apply
# uncomment the backend block in backend.tf, then:
terraform init -migrate-state
```

**2. Apply the account-wide resources:**

```bash
cd ../global
cp terraform.tfvars.example terraform.tfvars   # set alert_email
terraform init
terraform apply
terraform output
```

**3. Wire up GitHub** (from the outputs above):

- Repo variables: `AWS_PLAN_ROLE_ARN`, `AWS_APPLY_ROLE_ARN`
- Repo secret: `ALERT_EMAIL`
- Environment `prod`, restricted to the `main` branch
- Branch protection on `main`: require PR, require the `checks` and `plan (prod)` status checks, require up-to-date branches

After that, every change goes through a PR.

## Sign-up and inviting users

Self sign-up is **open from the app only, capped at 30 accounts** (`allow_self_signup = true`, `local.max_users` in
`envs/prod`). Cognito runs the `laidir-prod-signup` pre sign-up trigger (code in laidir-api `src/signup/`) on every
self sign-up:

```mermaid
flowchart TD
  start[Someone signs up on Cognito's page] --> trig[pre sign-up trigger]
  trig --> client{Client name is<br/>laidir-prod-mobile?}
  client -- no --> refuse1[Refused: message on Cognito's page]
  client -- yes --> count{ListUsers count<br/>fewer than MAX_USERS?}
  count -- no --> refuse2[Refused: full]
  count -- yes --> ok[Allowed → email code → account]
  invite[admin-create-user] --> ok2[Always allowed]
```

The trigger looks the client up by name (DescribeUserPoolClient) because passing the ID would make a Terraform
cycle. The app's client ID is public, so the sign-up page can be opened in a browser with it; the cap and the email
code still apply. Raise or drop `max_users` before a public launch.

To invite someone directly (Cognito emails them a temporary password, which they change on first sign-in):

```bash
aws cognito-idp admin-create-user \
  --user-pool-id "$(terraform -chdir=envs/prod output -raw cognito_issuer | awk -F/ '{print $NF}')" \
  --username friend@example.com \
  --user-attributes Name=email,Value=friend@example.com Name=email_verified,Value=true \
  --desired-delivery-mediums EMAIL
```

## Testing the API with real tokens

A third Cognito client, `laidir-prod-devtools` (output `devtools_client_id`), is a public PKCE client whose only
redirect is `http://localhost:8976/callback`. The `/v1` JWT authorizer accepts its access tokens as well as the app's,
so a developer can sign in from a laptop (laidir-api `pnpm auth:token`) and call `/v1` with Bruno. Its refresh tokens last
12 hours. Tenant isolation is unchanged: the API only ever acts on the token's `sub`. Set `devtools_client = false` to remove it.

## Claude connector

The MCP server sits behind Cognito. Cognito doesn't support Dynamic Client Registration, so Claude uses a
**pre-registered public app client** (PKCE, callback `https://claude.ai/api/mcp/auth_callback`):

- **Custom connector (live):** users paste the MCP URL and the client ID into Claude → Settings → Connectors, then
  press Reconnect on Claude's banner to sign in. A Cognito resource server whose identifier is the MCP URL makes
  access tokens carry `aud` = the MCP URL; without it the code exchange fails with `invalid_grant`.
- **Directory listing (later):** switch the client to confidential (`claude_client_confidential = true`) and give
  Anthropic the ID and secret. Users then connect with one click.
- Claude Code needs a loopback redirect on a random port, which Cognito can't match. That needs a small DCR/CIMD
  proxy in `laidir-api` later.

## Path to production

Things to do before marketing Láidir beyond friends:

- [ ] Move `envs/prod` to its own AWS account (provider + backend change only), keep `fitness` for dev
- [ ] Cognito email through SES (`ses_email_identity_arn`); the default sender is limited to about 50 emails a day
- [ ] Re-evaluate the Cognito tier (`user_pool_tier`): Lite is about a third of the per-MAU price of Essentials
- [ ] Per-user rate limiting in the API; consider AWS WAF (~$5+/month)
- [ ] Lambda concurrency quota increase (new accounts can start at 10): requested, pending
- [ ] Custom domain (Route 53 + ACM), so the MCP URL survives infrastructure changes
- [x] GDPR basics: account deletion (app, API, web page) and data export are done; privacy policy written
  (laidir-site, not published yet)
- [ ] Retention policy for soft-deleted records
- [ ] Claude directory submission: tool annotations (done), docs URL, privacy policy URL, Anthropic-held client credentials
- [ ] Raise or drop the 30-account sign-up cap
- [ ] Budget kill switch: a Budgets action that applies a deny-all SCP to the Workloads OU
