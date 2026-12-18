# coax_infra_golden_ami

Packer + Ansible code that bakes COAX Golden images for POC projects:
Ubuntu LTS, hardened, Docker Engine + Compose, Portainer CE — AWS AMIs (amd64 and
arm64) and DigitalOcean snapshots, built from the same playbook so environments
stay equivalent.

Ticket: [DO] Create new Golden AMI for POC projects.

## Repository structure

```text
coax_infra_golden_ami/
├── golden-ami.pkr.hcl          # Packer sources (AWS amd64 + arm64) + shared build block
├── golden-do.pkr.hcl           # Packer source & build for DigitalOcean snapshot
├── ansible/
│   ├── playbook.yml
│   └── roles/
│       ├── hardening/          # unattended-upgrades, SSH, ufw (IP-restricted), auditd, sysctl, umask
│       ├── docker/             # Docker Engine + Compose plugin (official apt repo, not snap)
│       ├── portainer/          # Portainer CE container, named volume, restart=always
│       ├── agents/             # AWS only: SSM agent + CloudWatch agent
│       └── do_agents/          # DO only: droplet-agent, do-agent, node_exporter, cAdvisor, Docker log rotation, swap
├── docs/
│   └── inventory.md            # Server checklist verification results & commands
├── scripts/
│   ├── verify-lynis.sh         # Phase 3: run lynis on a launched test instance, pull the report
│   └── cleanup-old-amis.sh     # Phase 4: deregister stale golden AMIs + snapshots
├── iam/
│   └── packer-golden-ami-policy.json  # attach to whatever role/user runs `packer build`
└── .github/workflows/build-ami.yml    # scheduled weekly rebuild
```

## Target account

Builds and test-launches run in the existing AQA account, reusing its
network so no new VPC/subnets are needed:

- Account: `016697166399`, region `us-east-1`
- VPC: `cxen-prd-vpc` (public subnets, no NAT — resolved automatically via
  `vpc_filter`/`subnet_filter` in `golden-ami.pkr.hcl`, same tag pattern as
  `cxcx_infra_github_runners`)

This account is otherwise used for `Env=prd` AQA runner infra — golden AMI
builds only touch it transiently (a build instance that terminates when
`packer build` finishes) and tag their own resources `Type=golden-ami`, so
they don't collide with the runner resources.

**Before the first build**, attach `iam/packer-golden-ami-policy.json` to
whatever identity runs Packer (a dedicated IAM user/role, or the AQA
runner's instance role if you want the scheduled workflow below to work
without separate credentials).

## Build

```bash
packer init golden-ami.pkr.hcl
packer validate golden-ami.pkr.hcl
packer build golden-ami.pkr.hcl
```

Base AMI is resolved dynamically each build via `source_ami_filter`
(owner `099720109477`, most recent) — never a pinned AMI ID. Defaults to
Ubuntu 26.04 "Resolute Raccoon"; if something in the stack doesn't have
26.04 package support yet, fall back with:

```bash
packer build -var "ubuntu_release=24.04" -var "ubuntu_codename=noble" golden-ami.pkr.hcl
```

Output: one AMI per architecture, tagged `Type=golden-ami`, `Architecture`,
`Owner`, `BaseOS`, `BuildDate`, `Version`.

## DigitalOcean Snapshot Build

DigitalOcean snapshots are built from [`golden-do.pkr.hcl`](golden-do.pkr.hcl)
using the same [`ansible/playbook.yml`](ansible/playbook.yml) with
`cloud_provider=digitalocean` (which skips AWS `agents` and applies `do_agents`).

### Prerequisites

1. Create a DigitalOcean Personal Access Token (**API → Tokens → Generate New Token**)
   with permissions to create/delete droplets, SSH keys, and snapshots.
2. Export the token as an environment variable (never commit it):

   ```bash
   export DIGITALOCEAN_TOKEN="your_do_token"
   ```

3. **Connect to the VPN** before running `packer build`. Once `hardening`
   configures `ufw`, SSH (`22`), HTTP/HTTPS (`80`, `443`), and Portainer (`9443`)
   are restricted to the VPN and office IPs, while `9100`/`8080` are restricted to
   the monitoring server.

### Build the snapshot

```bash
packer init golden-do.pkr.hcl
packer validate golden-do.pkr.hcl
packer build golden-do.pkr.hcl
```

This provisions a temporary `s-1vcpu-1gb` Ubuntu 24.04 x64 droplet in `fra1`,
runs Ansible, cleans `machine-id` and SSH host keys, and saves a snapshot named
`golden-do-ubuntu-24.04-<YYYY-MM-DD-hhmm>`.

### Create a Droplet from the snapshot

#### Option 1: DigitalOcean Console

1. Go to **Create → Droplets**.
2. Under **Choose an image**, open **Snapshots** and select `golden-do-ubuntu-24.04-<date>`.
3. Choose region **Frankfurt (FRA1)** and size **Basic → Regular → $6/mo (`s-1vcpu-1gb`)**.
4. Under **Authentication**, select your SSH key (do not enable password auth).
5. Leave **Monitoring** unchecked (`do-agent` and `droplet-agent` are already baked into the snapshot).
6. Add hostname and tag `owner-<your-name>`, then click **Create Droplet**.

#### Option 2: `doctl` CLI

1. Find the snapshot ID:

   ```bash
   doctl compute snapshot list
   ```

2. Create a Droplet from it:

   ```bash
   doctl compute droplet create <name>-test \
     --region fra1 \
     --size s-1vcpu-1gb \
     --image <snapshot-id> \
     --ssh-keys <ssh-key-fingerprint> \
     --tag-names owner-<name>
   ```

3. Connect with VPN enabled:

   ```bash
   ssh root@<droplet-ip>
   ```

## Verify (Phase 3)

Launch an instance from each built AMI in the same VPC, then:

```bash
./scripts/verify-lynis.sh <instance-ip> <ssh-key-path>
```

This installs and runs `lynis audit system` over SSH and copies
`/var/log/lynis-report.dat` back locally. Fix every `WARNING`; document any
accepted `SUGGESTION` with a reason. **Minimum hardening index: TBD — agree
and record the threshold here before sign-off.**

Smoke test on the same instance: `docker run hello-world`, open
`https://<ip>:9443` and complete Portainer's initial admin setup, deploy one
sample container through the UI.

### Results — 2026-08-28

Built from this exact code, verified on freshly launched test instances in
`016697166399`/`cxen-prd-vpc` (`t3.micro` / `t4g.micro`, terminated after
verification — these were throwaway test instances, not the golden AMIs
themselves):

| | amd64 | arm64 |
|---|---|---|
| AMI ID | `ami-0cb9c0d1eedf0eb2d` | `ami-01da502ad5ae66348` |
| Lynis hardening index | 66 | 66 |
| Lynis WARNING | 0 | 0 |
| Lynis SUGGESTION | 41 (not yet triaged) | 41 (not yet triaged) |
| `docker run hello-world` | pass | pass |
| Portainer container + named volume | pass | pass |
| Portainer UI on :9443 | reachable (307 → setup wizard) | reachable (307 → setup wizard) |
| ufw: only 22/9443 open, default-deny | pass | pass |
| Unique `machine-id` / SSH host keys per launch | pass | pass |

Full reports: [`verification/lynis-report-amd64-2026-08-28.dat`](verification/lynis-report-amd64-2026-08-28.dat),
[`verification/lynis-report-arm64-2026-08-28.dat`](verification/lynis-report-arm64-2026-08-28.dat)
— attach these to the Jira ticket per the acceptance criteria.

**Not yet done from this pass:** the 41 SUGGESTIONs per arch aren't triaged
(accept-with-rationale vs fix); Portainer's initial admin setup wizard and a
sample app deploy through the UI weren't completed (needs a human at the
browser, not just an API-reachability check).

## Scheduled rebuild + cleanup (Phase 4)

`.github/workflows/build-ami.yml` runs `packer build` weekly on the
existing self-hosted AQA runner and then calls
`scripts/cleanup-old-amis.sh`, which keeps the last `KEEP_LAST_N` (default
3) golden AMIs per architecture and deregisters/deletes anything older
(image + backing snapshots).

## Not yet done / open items

- [x] ~~Attach the IAM policy to the build identity in account `016697166399`~~ — not needed, build/verify used existing AdministratorAccess SSO role
- [ ] Agree the Lynis hardening index threshold (currently 66 on both arches) and record it above
- [ ] Triage the 41 Lynis SUGGESTIONs per arch — fix or document accepted rationale
- [ ] Complete Portainer's initial admin setup wizard + deploy one sample app through the UI (Phase 3 smoke test, needs a browser)
- [ ] Confirm which account(s)/region(s) the finished AMIs get **shared**
      to beyond the build account
- [ ] Push this repo to the actual GitHub remote and link it in the Jira ticket (currently local-only, not yet `git init`'d)
- [ ] Attach `verification/lynis-report-*.dat` to the Jira ticket
- [ ] Confluence page: AMI IDs per arch, how to reach Portainer, rebuild
      instructions
- [ ] Enable `.github/workflows/build-ami.yml` on a real remote + confirm the AQA runner's role has AMI-build permissions (currently only validated locally with admin creds, not via that runner's actual role)
