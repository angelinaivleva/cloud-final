# Step-by-step guide: deploy, test, collect evidence, pause, tear down

This guide takes you from "the code is in GitHub" to "every screenshot in REPORT.md is
filled in and nothing is billing". It assumes no prior experience with these tools.
Follow it in order. Commands are in grey boxes: copy them exactly.

**Time and money at a glance**

| Session | What you do | Platform running | Approx. cost |
|---|---|---|---|
| 0. Preparation | account checks, budget, GitHub settings | nothing | $0 |
| 1. Build (~3 h) | create everything, first deploy, first screenshots | ~3 h | ~$0.50 |
| 2. Drills (~3–4 h) | DB, failover, restore, zone drill, load test, alerts, logs | ~4 h | ~$0.70 |
| 3. Final (~3 h) | rebuild drill, demo video, cost proof, teardown | ~3 h | ~$0.50 |
| Between sessions | **paused** (`ops/pause.sh`) | stopped | ~$1.10 per day |
| After grading | **destroyed** (`ops/down.sh`) | nothing | $0 |

Running costs about **$0.16 per hour** (≈ $113/month if you forgot it for a whole month).
Paused costs about **$1.10 per day** (disks, load balancer, IP addresses).
If you do the 3 sessions within about 10 days, the total is roughly **$15–20**,
well under the $40 budget. **The single most important habit: end every session with
`ops/pause.sh` (Step 9) and check the EC2 console shows every instance "Stopped".**

---

## Session 0: Preparation (no cost)

### Step 0.1: Check your AWS account
1. Sign in at https://console.aws.amazon.com.
2. Top-right region selector: choose **Europe (Frankfurt) eu-central-1**. Always use this region.
3. Search bar → **Billing and Cost Management** → **Credits**: note how much credit you have.
   (If your account is on the *Free plan* and a later step says a service "is not
   available on the free plan", upgrade the plan in Billing → Account plan; your credits
   still pay for usage.)
4. Search bar → **IAM** → **Identity providers**. If you see
   `token.actions.githubusercontent.com` there (you may have created it in another course),
   remember this: you will set `create_github_oidc_provider = false` in Step 1.3.

> Use an IAM user or Identity Center user with **AdministratorAccess**, not the root user,
> if you have one. If you only have root, it works, but do not create access keys for root.

### Step 0.2: GitHub "production" environment
1. Open https://github.com/angelinaivleva/cloud-final → **Settings** → **Environments** →
   **New environment** → name it exactly `production` → **Configure environment**.
2. Leave it empty for now. You will add three variables in Step 4.

### Step 0.3: (Optional) e-mail for alerts
Decide which e-mail address should receive alarms and budget warnings.

---

## Session 1: Build the platform (~3 hours)

### Step 1.1: Open AWS CloudShell (no installs on your laptop)
CloudShell is a terminal inside the AWS console that is already logged in as you.
1. In the console (region **eu-central-1**), click the **>_** icon in the top bar (or search "CloudShell").
2. Wait for the prompt `[cloudshell-user@ip-... ~]$`.

> CloudShell closes after ~20–30 minutes **without keyboard input**. During long commands
> (Step 2) click into the window and press **Shift** every few minutes.
> Its home folder keeps files between sessions, but only 1 GB, which is why we set
> `TF_DATA_ROOT` below. Prefer your own laptop? See the appendix at the end.

### Step 1.2: Install the tools (once; they stay in your home folder)
Paste this whole block:
```bash
mkdir -p ~/bin && cd /tmp
# Terraform
TFV=1.14.0
curl -sSLo tf.zip https://releases.hashicorp.com/terraform/${TFV}/terraform_${TFV}_linux_amd64.zip && unzip -oq tf.zip -d ~/bin
# kustomize
curl -sSL "https://github.com/kubernetes-sigs/kustomize/releases/download/kustomize%2Fv5.7.1/kustomize_v5.7.1_linux_amd64.tar.gz" | tar xz -C ~/bin
# k6 (load test)
curl -sSL https://github.com/grafana/k6/releases/download/v1.4.2/k6-v1.4.2-linux-amd64.tar.gz | tar xz --strip-components=1 -C ~/bin
# settings for every new session
grep -q TF_DATA_ROOT ~/.bashrc || cat >> ~/.bashrc <<'EOF'
export PATH="$HOME/bin:$PATH"
export AWS_REGION=eu-central-1 AWS_DEFAULT_REGION=eu-central-1
export TF_DATA_ROOT=/tmp/tfdata
EOF
source ~/.bashrc
terraform version && kustomize version && k6 version && aws --version && jq --version
```
Each tool should print a version. If a download URL fails because a version moved, open
the project's GitHub "Releases" page, pick the newest version and change the number.

### Step 1.3: Get the code and set your settings
```bash
cd ~ && git clone https://github.com/angelinaivleva/cloud-final.git && cd cloud-final
cp terraform/terraform.tfvars.example terraform/terraform.tfvars
nano terraform/terraform.tfvars
```
In the editor:
- set `alert_email = "your-address@example.com"`
- if Step 0.1.4 found the GitHub provider, remove the `#` in front of
  `create_github_oidc_provider = false`
- save with **Ctrl+O**, **Enter**, exit with **Ctrl+X**.

(`terraform.tfvars` is git-ignored: it never goes to GitHub.)

> If you merged the PR already, `main` has everything. If not, run
> `git checkout claude/project-thread-3ao7b5` now and merge in Step 4.

### Step 2: Create everything (about 15–20 minutes)
```bash
cd ~/cloud-final
ops/up.sh 2>&1 | tee ~/up-$(date +%F).log
```
What happens, in order:
1. Creates the Terraform **state bucket** `ci-angelina-ivleva-0834-tfstate-<account>` (once).
2. Generates 12 passwords and stores them in **SSM Parameter Store**
   (`/ci-angelina-ivleva-0834/...`). You never see or type them.
3. `terraform apply`: about 90 resources (VPC, subnets, NAT, load balancer, 6 VMs, buckets,
   ECR, IAM, alarms, budget...).
4. Waits until the k3s server answers.

At the end you see `platform up in NNN s -> https://ci-angelina-ivleva-0834-alb-....elb.amazonaws.com`.
**Write down that time** (report §11) and the URL.

📸 **Screenshot S1**: the end of the `terraform apply` output (`Apply complete! Resources: N added`).

**Check your e-mail** now: AWS sends "AWS Notification - Subscription Confirmation".
Click **Confirm subscription**, otherwise you will not receive alarms.

### Step 3: Wait for the machines to finish booting (~10 minutes)
The VMs install PostgreSQL, ClickHouse and k3s after they start. Check:
```bash
. ops/lib.sh
kctl get nodes -o wide -L topology.kubernetes.io/zone
```
You want **3 nodes** (1 server + 2 agents), `STATUS Ready`, zones `eu-central-1a` and
`eu-central-1b`. If you get fewer, wait 2 minutes and repeat.

Check the databases:
```bash
pg_roles; echo "primary=$PG_PRIMARY replica=$PG_REPLICA"
ssm_run "$PG_PRIMARY" "sudo -u postgres psql -xc 'select client_addr, state, replay_lag from pg_stat_replication'"
```
You want one row with `state | streaming`.

### Step 4: Connect GitHub to AWS and do the first deploy
1. Print the three values:
   ```bash
   cd ~/cloud-final
   . ops/lib.sh
   echo "AWS_DEPLOY_ROLE_ARN = $(tf_out github_deploy_role_arn)"
   echo "AWS_REGION          = eu-central-1"
   echo "APP_URL             = $(tf_out app_url)"
   ```
2. GitHub → repo **Settings** → **Environments** → **production** → **Environment variables** →
   **Add variable**, three times, names exactly as above, values from the output.
3. **Merge the pull request** (PR 1 → *Merge pull request* → *Confirm merge*), if not done yet.
   Merging to `main` starts the pipeline automatically.
   If you merged earlier, the deploy on `main` failed because AWS did not exist yet. That is
   expected: go to **Actions** → **ci-cd** → **Run workflow** → branch `main` → **Run workflow**.
4. Watch **Actions** → the newest **ci-cd** run. Order: 8 check jobs →
   `build-push` (~8–10 min, builds for ARM) → `deploy` (~5–8 min the first time, it installs
   monitoring) → smoke test.

📸 **Screenshot S2** (report §9): the green run graph with all jobs.
📸 **Screenshot S3**: ECR → repository `ci-angelina-ivleva-0834/helpdesk` → the image tag (12 characters) and *Tag immutability: Immutable*; click the image → *Vulnerabilities* (scan on push).

### Step 5: Look at the running app
1. Open the APP_URL in your browser. You get a **certificate warning** (self-signed cert, no
   domain): click *Advanced* → *Proceed*. This is expected and explained in the report.
2. You should see **IT Helpdesk Tickets**, owner **Angelina Ivleva (s23069373)**, version, host.
3. Open `APP_URL/info` → `"db_engine":"postgresql"`, `"storage_backend":"s3"`, `"analytics":true`.
4. Open `APP_URL/docs` → try `POST /api/items` with `{"title":"Printer on fire","description":"3rd floor"}`.

📸 **S4**: home page. 📸 **S5**: `/info`.

5. **Grafana**: open `APP_URL/grafana/`. User `admin`; password:
   ```bash
   aws ssm get-parameter --with-decryption --name /ci-angelina-ivleva-0834/grafana/admin_password --query Parameter.Value --output text
   ```
   Dashboards → `ci-angelina-ivleva-0834 / Helpdesk app`, `... / PostgreSQL + ClickHouse`,
   and *Kubernetes / Compute Resources / Namespace (Pods)*.

📸 **S6–S8** (report §12): the three dashboards.

### Step 6: Evidence you can collect right away (~45 minutes)
Run each block, take the listed screenshot of the terminal (or copy the text into the report).

| # | Command | Screenshot / report section |
|---|---|---|
| 6.1 | `ops/collect-evidence.sh` | saves ~16 text files in `evidence/<time>/`: nodes by zone, pods, HPA, rollout history, open ports, replication, backups, target health, alarms, bucket settings, SSM list. Use them in §4, §6, §7, §8 |
| 6.2 | `ops/check-db-unreachable.sh` | 📸 **S9** §3: "blocked (good)" from the public tier, "open (expected)" from the app tier |
| 6.3 | `ops/db-check-roles.sh` | 📸 **S10** §7: `permission denied` for app_ro INSERT and app_rw CREATE ROLE; weak passwords rejected by PostgreSQL and ClickHouse |
| 6.4 | `curl -sk -X POST "$(tf_out app_url)/api/admin/check-password" -H 'content-type: application/json' -d '{"password":"Sh0rt!Pass"}'` | 📸 **S11** §7: `"ok": false`, `min_length 15` |
| 6.5 | `TTL=60 ops/presign-demo.sh` | 📸 **S12** §6: 403 → 200 → 403 after expiry |
| 6.6 | Console screenshots | 📸 **S13** VPC → Subnets (6 subnets, CIDRs). **S14** Security groups → `…-db-sg` inbound rules. **S15** Network ACLs → `…-nacl-data` inbound. **S16** EC2 → Instances (7 instances, no public IP except NAT). **S17** Load balancers → `…-alb` listeners + target group health. **S18** S3 → bucket → Properties (versioning, encryption) and Permissions (Block Public Access). **S19** IAM → Roles filtered by `ci-angelina`. **S20** Systems Manager → Parameter Store (names only, never click "Show"). **S21** CloudWatch → Alarms (names with 60 and 20). **S22** Billing → Budgets → `…-monthly-40usd`. **S23** EC2 → Lifecycle Manager policy (14 days) |

### Step 7: End of session 1, PAUSE (do not skip)
Go to **Step 9**.

---

## Session 2: Drills (~3–4 hours)

### Step 8: Start again
1. Open CloudShell (region eu-central-1), then:
   ```bash
   cd ~/cloud-final && git pull && ops/init.sh && ops/resume.sh
   . ops/lib.sh
   ```
   `ops/resume.sh` starts NAT → databases → ClickHouse → k3s server → agents and waits until the
   app is ready (5–10 minutes).

### Step 8.1: Rolling update and rollback (report §4, §9)
1. In GitHub, edit any harmless text (e.g. a line in `README.md`) and commit to `main`.
   The pipeline deploys a new version: this is the rolling update.
2. Show the history:
   ```bash
   kctl -n ci-angelina-ivleva-0834 rollout history deploy/ci-angelina-ivleva-0834-helpdesk
   ```
3. Roll back: GitHub → **Actions** → **rollback** → **Run workflow** (empty revision), or
   `ops/rollback.sh`.

📸 **S24**: rollout history with change-causes, and the rollback run.

**A run blocked by a check** (report §9 asks for one): on a new branch, change
`tests/test_variant_policy.py` so the strong password is `"Short1!"`, open a PR, watch
`password-policy` go red and deploy not run. 📸 **S25**. Close the PR without merging.

### Step 8.2: Self-healing and zone drill (report §4, §5, §13)
```bash
ops/zone-drill.sh pod
ops/zone-drill.sh node
ops/zone-drill.sh zone eu-central-1a
```
Each prints `RESULT mode=... recovered_after_s=... failed_probes=...`. Put the numbers in the
§4 table. During the `zone` run, take 📸 **S26** of EC2 → Auto Scaling groups → Activity
(instance terminated, new one launched) and 📸 **S27** of `kctl get pods -o wide -n ci-angelina-ivleva-0834` (pods now in eu-central-1b).

### Step 8.3: Load test, autoscaling and the CPU alert (report §5, §12)
Open Grafana *Helpdesk app* dashboard and the CloudWatch dashboard `ci-angelina-ivleva-0834-overview` in two tabs, then:
```bash
ops/load-test.sh
```
It runs ~17 minutes with two spikes. Watch replicas rise (HPA at 50 %) and, if CPU stays
high, a third agent appear (ASG target tracking).
📸 **S28** Grafana RPS + p95 + replicas during the spikes. **S29** `kctl describe hpa -n ci-angelina-ivleva-0834`. **S30** CloudWatch dashboard. **S31** k6 summary at the end.
📸 **S32 alert firing then resolving**: the CPU alarm `…-cpu-above-60` turns *In alarm* during
the spike and back to *OK* afterwards; you also get two e-mails (ALARM / OK). Screenshot the
alarm history and both e-mails.
If CPU never passes 60 %, use the ClickHouse alert instead: in EC2 stop the
`ci-angelina-ivleva-0834-clickhouse` instance, wait ~3 minutes for the *ClickHouseDown*
e-mail, start it again, wait for the *RESOLVED* e-mail.

### Step 8.4: Logs: follow one request (report §12)
```bash
curl -sk -D - -o /dev/null "$(tf_out app_url)/api/items" | grep -i x-request-id
```
Copy the id. Grafana → **Explore** → data source **Loki** → code mode:
```
{namespace="ci-angelina-ivleva-0834"} | json | request_id="PASTE-ID"
```
📸 **S33**. Click **Save** (star) on the query so it is a saved query.

### Step 8.5: Backups, restore test, failover (report §7)
1. Backups exist:
   ```bash
   pg_roles; ssm_run "$PG_PRIMARY" "sudo -u postgres pgbackrest --stanza=main info"
   ```
   📸 **S34** (full + incr backups, WAL archive range).
2. Restore test (≤ 30 min allowed):
   ```bash
   ops/db-restore-drill.sh
   ```
   📸 **S35**: `RESULT restore_seconds=...` and restored ticket count = production count.
3. Failover drill with a crash (≤ 30 min allowed):
   ```bash
   ops/db-failover.sh --crash
   ```
   📸 **S36**: `service writable again after N s`, `marker ticket present`.
4. Bring the old primary back as a replica (it prints the instance id at the end):
   ```bash
   ops/db-rejoin.sh i-xxxxxxxxxxxxxxxxx
   ```
   After this, `pg-b` is the primary and `pg-a` the replica. That is fine; the scripts detect it.

### Step 8.6: End of session 2, PAUSE → Step 9.

---

## Step 9: How, when and where to PAUSE (every session end)

**When:** every time you stop working, even for a lunch break of more than 2 hours.
**Where:** AWS CloudShell, region eu-central-1.
**How:**
```bash
cd ~/cloud-final && . ops/lib.sh && ops/pause.sh
```
**Check it worked** (this takes 1 minute):
1. EC2 → **Instances**: every `ci-angelina-ivleva-0834-*` instance shows **Stopped** (the agents
   show *Terminated*, which is correct: the autoscaling group is at 0).
2. EC2 → **Auto Scaling groups** → `…-k3s-agents`: Desired **0**.

**Start again:** `cd ~/cloud-final && git pull && ops/init.sh && ops/resume.sh`.

**Every day, while the platform exists:** Billing → **Bills** (or **Cost Explorer**) → check
yesterday's cost. Paused ≈ $1.10/day; running ≈ $3.70/day. The budget e-mails at $20, $32 and
$40 are your safety net, not your plan.

> Pausing does **not** delete data: disks, the database, backups and the load balancer stay.
> After pausing, the app URL shows 503: that is expected.

---

## Session 3: Final evidence, video, teardown (~3 hours)

### Step 10: Resume (Step 8.1 of this guide) and record the demo video
Recommended ~7-minute script (rubric: architecture 2 pts, live demo 3, drill 2, time 1):
1. (1 min) Architecture diagram from `docs/architecture.md` on GitHub, point at both AZs, the
   private DB, and say the variant values out loud (prefix, CIDR, HPA 50, alarms 60 / 20).
2. (2 min) Browser: app home page, `/info`, create a ticket in `/docs`, attachment link.
   CloudShell: `kctl get pods -o wide -n ci-angelina-ivleva-0834` and
   `kctl get hpa -n ci-angelina-ivleva-0834`, `kctl get nodes -L topology.kubernetes.io/zone`.
3. (2 min) One drill live: `ops/zone-drill.sh node` (or `ops/db-failover.sh`), show the result line.
4. (1 min) Grafana dashboard + one alert e-mail.
5. (1 min) Cost: budget page; teardown plan.
Record with OBS / Windows Game Bar / macOS Screenshot (Cmd+Shift+5). Upload to YouTube as *Unlisted*.

### Step 11: IaC rebuild drill (report §11)
Find the current image tag (Actions → last green run → build-push → the 12-character tag), then:
```bash
ops/rebuild-timed.sh <tag> 2>&1 | tee ~/rebuild-$(date +%F).log
```
This destroys everything and builds it again (~35–45 minutes total). Keep pressing a key in
CloudShell. 📸 **S37**: `RESULT destroy_s=... apply_and_deploy_s=...` and `/info`.
Note: the rebuild creates **new, empty** databases (fresh passwords are reused from SSM).

### Step 12: Cost evidence (report §13)
```bash
ops/cost-report.sh
```
📸 **S38** the table + budget line. 📸 **S39** Billing → Budgets → `…-monthly-40usd` (actual vs $40).
Optional: AWS Pricing Calculator (https://calculator.aws) → add the items from the report's
cost table for eu-central-1 → **Share** → put the link in §13.

### Step 13: Tag the final commit
GitHub → **Releases** → *Draft a new release* → tag `final` on `main` → Publish.
Put the tag and commit in the report cover.

### Step 14: TEAR DOWN (after the demo / after grading)
**When:** after your video is recorded and screenshots are done. If the defense is live and you
want to show it running, tear down right after the defense (the rubric gives −2 for resources
left running after grading without teardown proof).
```bash
cd ~/cloud-final && ops/init.sh && ops/down.sh 2>&1 | tee ~/teardown-$(date +%F).log
```
Takes ~10–15 minutes. It ends with `ops/leftovers.sh`: instances, volumes, load balancers,
IPs should all be empty.
📸 **S40** the leftovers output (report §13 teardown proof).

What deliberately remains (cost ≈ $0):
- the state bucket `ci-angelina-ivleva-0834-tfstate-…` (a few KB) and the SSM parameters (free).
- EBS snapshots made by the lifecycle policy: delete them in EC2 → Snapshots (filter
  `ci-angelina-ivleva-0834`) → select all → Delete, or keep them until they expire (14 days, cents).

To remove *everything* when the course is over: delete the snapshots, then
```bash
for p in $(aws ssm describe-parameters --parameter-filters "Key=Name,Option=BeginsWith,Values=/ci-angelina-ivleva-0834/" --query 'Parameters[].Name' --output text); do aws ssm delete-parameter --name "$p"; done
B=ci-angelina-ivleva-0834-tfstate-$(aws sts get-caller-identity --query Account --output text)
aws s3api delete-objects --bucket $B --delete "$(aws s3api list-object-versions --bucket $B --query '{Objects: Versions[].{Key:Key,VersionId:VersionId}}')"
aws s3api delete-objects --bucket $B --delete "$(aws s3api list-object-versions --bucket $B --query '{Objects: DeleteMarkers[].{Key:Key,VersionId:VersionId}}')" 2>/dev/null || true
aws s3 rb s3://$B
```

### Step 15: Finish the report
1. Replace every 📸 and ⟨…⟩ in `REPORT.md` with your screenshot / number (edit on GitHub, drag
   images into the editor; GitHub stores them).
2. Section 14 *Reflection*: write the hardest problem in your own words.
3. Export to PDF: open `REPORT.md` on GitHub → print to PDF (Ctrl+P), or VS Code with a
   "Markdown PDF" extension.
4. Submit: the public repo link + the PDF.

---

## Troubleshooting

| Symptom | Fix |
|---|---|
| `Error acquiring the state lock` | a previous run was interrupted. `. ops/lib.sh && tf "$TF_DIR" force-unlock <LOCK_ID>` (the id is in the error) |
| CloudShell closed during `up.sh` | open it again, `cd ~/cloud-final && source ~/.bashrc && ops/up.sh` (it continues where it stopped) |
| `ops/*` says `no outputs` / `Backend initialization required` | run `ops/init.sh` first in every new CloudShell session |
| `kctl get nodes` shows < 3 nodes after 15 min | EC2 → the agent instance → Actions → Monitor → *Get system log*; or `aws ssm start-session --target <id>` then `sudo tail -100 /var/log/ci-angelina-ivleva-0834-bootstrap.log` |
| Spot capacity error in the ASG activity | ignore: the on-demand base instance still runs; or set `agent_min = 2` and re-apply later |
| `EntityAlreadyExists ... token.actions.githubusercontent.com` | set `create_github_oidc_provider = false` in `terraform/terraform.tfvars`, run `ops/up.sh` again |
| Deploy job: `Could not assume role` | the three GitHub variables are not in the **production** environment, or a typo in the ARN |
| App URL shows 503 | pods not ready yet (first deploy installs monitoring, ~5 min), or the platform is paused |
| Grafana 404 | first deploy still installing; wait 5 min |
| Budget e-mail at 80 % | run `ops/pause.sh` now and check Billing for an unexpected service |

## Appendix: using your own laptop instead of CloudShell
- **Windows:** install WSL (`wsl --install` in PowerShell as admin, reboot), then use the Ubuntu terminal.
- **macOS/Linux/WSL:** install AWS CLI v2, Terraform ≥ 1.10, jq, kustomize, k6.
- Credentials: `aws configure sso` (Identity Center) or an IAM user's access key with `aws configure`
  (never put keys in the repo). Then `export AWS_REGION=eu-central-1` and follow the same steps;
  you don't need `TF_DATA_ROOT`.
