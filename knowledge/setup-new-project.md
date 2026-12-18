# Using the `init-project` skill

This skill **bootstraps Claude Code Core for a new project** — auto-detects the tech stack, generates a tailored `CLAUDE.md`, selectively copies the relevant skills/agents/rules, and produces a `.mcp.json`.

> **Scope of this document:** this is the **deep reference for `/init-project`** (Stage 2 of the
> pipeline) — the detection table, `--sync` mode, and the copy-vs-symlink rationale. Want the
> **full-pipeline tutorial** (spec → init → IaC → review, with a worked example)? See
> [`pipeline-usage-guide.md`](pipeline-usage-guide.md).

---

## 1. Install (once per machine)

The skill lives in the `claude-code-guideline` repo. To make it available from any project on your machine, symlink it into your user-level skills directory. The same applies to the other **pipeline skills** (`spec-architect`, `iac-implement`, `ansible-implement`, `app-cicd`, `infra-review`, `infra-document`, `secret-scan`) — they are cross-project personal tools, so symlink them too (especially `spec-architect`, which runs **before** a project's `.claude/` even exists):

> ⚠️ This symlinks **from** the guideline repo — it must already be **cloned** (and these paths assume
> where). Set `GUIDE` to your clone. This is only the symlink step; the full new-machine setup (clone
> both repos, install CLIs/runtimes, set `TF_MODULE_LIB`, verify) is [`pipeline-usage-guide.md`](pipeline-usage-guide.md) §1.0–§1.5.

```bash
GUIDE=~/Documents/Devops/claude-code-guideline   # <-- set to wherever YOU cloned the guideline repo
mkdir -p ~/.claude/skills ~/.claude/workflows ~/.claude/agents
for s in init-project spec-architect iac-implement ansible-implement app-cicd infra-review infra-document secret-scan; do
  ln -sfn "$GUIDE/.claude/skills/$s" ~/.claude/skills/$s
done
# /infra-review runs this from ~/.claude/workflows/ (machine-independent path)
for wf in "$GUIDE"/.claude/workflows/*.js; do
  ln -sfn "$wf" ~/.claude/workflows/"$(basename "$wf")"
done
# reviewer agents the infra-review workflow calls — user-level so it works in any project
for a in infra-reviewer cost-optimizer security-auditor incident-responder; do
  ln -sfn "$GUIDE/.claude/agents/$a.md" ~/.claude/agents/$a.md
done
```

Verify (each must resolve — catches dangling symlinks from a wrong `GUIDE`):

```bash
for s in init-project spec-architect iac-implement ansible-implement app-cicd infra-review infra-document secret-scan; do
  readlink -f ~/.claude/skills/$s/SKILL.md >/dev/null 2>&1 && echo "ok $s" || echo "DANGLING $s — fix GUIDE/clone"
done
```

> These form the DevOps pipeline `/spec-architect → /init-project → /iac-implement →
> (/ansible-implement) → /infra-review → /infra-document → /secret-scan`, plus `/app-cicd` (G3c) in
> each application repo. See [`devops-workflow.md`](devops-workflow.md) for the full flow and the
> human approval gates (G1–G6, G3b, G3c).

> **Why a symlink instead of a copy?**
> When you `git pull` the guideline repo to update the skill, every project picks up the new version automatically.

> **Why not `/add-dir`?**
> `/add-dir` only grants read/write access to a directory — it does **not** load the `.claude/` config from that directory into the session. Skills/agents/rules are loaded only from:
> - `~/.claude/` (user level — visible to every project)
> - `<project>/.claude/` (current project only)

---

## 2. Standard workflow when starting a new project

### Step 1: Prepare the project

The project should contain at least one of:
- `README.md` (describes tech stack, CI/CD)
- `package.json` / `go.mod` / `Pipfile` / `Cargo.toml`
- `Dockerfile` / `docker-compose.yml`
- Terraform `.tf` files

→ The skill reads these files to **detect the tech stack**. An empty project produces a generic result.

### Step 2: Open Claude Code in the project directory

```bash
cd /path/to/your-new-project
claude
```

> ⚠️ **You must `cd` into the project before running `claude`** — do not use `/add-dir`. The `.claude/` directory is created at the **session's working directory** at startup.

### Step 3: Invoke the skill

In Claude Code, type:

```
/init-project
```

To write `CLAUDE.md` to a custom path, pass it as an argument:

```
/init-project docs/CLAUDE.md
```

### Step 4: The skill runs six phases automatically

| Phase | What it does |
|---|---|
| 1. Explore | Scans file structure, reads README + manifest files |
| 2. Analyze | Inspects Terraform / Docker / K8s configurations if present |
| 3. Generate CLAUDE.md | Writes a ~100–150 line file tailored to the project |
| 4. Copy Core Files | Copies **only** the relevant skills/agents/rules into `.claude/` |
| 5. Generate .mcp.json | Builds an MCP config with **only** the relevant servers, then adds it to `.gitignore` |
| 6. Summary | Prints a recap of everything it did |

### Step 5: Manual follow-up

Once the skill finishes:

1. **Fill in placeholders in `.mcp.json`:**
   ```bash
   grep -n '<your-' .mcp.json
   ```
   Common placeholders:
   - `<your-aws-profile>` — e.g. `claude-mcp-default` (see [aws-iam-mcp-setup.md](aws-iam-mcp-setup.md) for the recommended setup)
   - `<your-aws-region>` — e.g. `ap-southeast-1`
   - `<your-github-pat>` — GitHub Personal Access Token
   - `<your-grafana-url>` / `<your-grafana-api-token>`

2. **Set up the AWS IAM user for MCP** (one-time per developer per AWS account):
   Follow [aws-iam-mcp-setup.md](aws-iam-mcp-setup.md) to create a dedicated, read-only IAM user with permission boundary, conditional access, and rotation schedule. This is **required before MCP can talk to AWS**.

3. **Review `CLAUDE.md`:**
   - Verify the build/test/deploy commands are accurate
   - Add gotchas and quirks the skill couldn't infer

4. **Restart Claude Code** so the new `.claude/` is loaded:
   ```
   /exit
   claude
   ```

5. **Commit when you're ready** — your call. Just never commit `.mcp.json` (it's already gitignored;
   holds local profile/secrets).

---

## 3. Detection table — what the skill copies

| Detected | Skills added | Agents added | Rules added | MCP servers added |
|---|---|---|---|---|
| **Always** | `devops-engineer`, `secure-code-guardian` | — | `security.md` | — |
| **Terraform** | `terraform-engineer`, `cloud-architect` | `infra-reviewer.md` | `terraform.md` | `terraform`, `iac` |
| **Ansible** (`ansible.cfg`, `site.yml`, `roles/*/tasks/`, `playbooks/`, `group_vars/`) | `ansible-engineer` | `ansible-reviewer.md` | `ansible.md` | **none** — the catalog's `ansible` key is Red Hat **AAP** (needs a controller + OAuth token); a plain ansible-core-over-SSH project has nothing to point it at |
| **Docker** | — | — | `docker.md` | — |
| **Kubernetes / Helm** | `kubernetes-specialist` | — | `kubernetes.md` | `eks` (if EKS) |
| **PostgreSQL / Aurora** | `postgres-pro`, `database-optimizer` | — | — | `aurora-postgresql` |
| **MySQL** | — | — | — | `aurora-mysql` |
| **Redis / ElastiCache** | — | — | — | `elasticache`, `elasticache-valkey` |
| **Lambda / Serverless** | — | — | — | `serverless`, `lambda-tool` |
| **SQS / SNS** | — | — | — | `sns-sqs` |
| **Kafka / MSK** | — | — | — | `msk` |
| **ECS** | — | — | — | `ecs` |
| **AWS (any service)** | — | `cost-optimizer.md`, `incident-responder.md` | — | `aws-api`, `aws-knowledge`, `cloudwatch`, `iam` |
| **CLI tool** | `cli-developer` | — | — | — |
| **Chaos / resilience** | `chaos-engineer` | — | — | — |
| **SRE / SLO** | `sre-engineer` | — | — | — |
| **Security-sensitive** (PII / finance / healthcare) | `security-reviewer` | `security-auditor.md` | — | — |
| **Grafana / Prometheus** | `monitoring-expert` | — | — | `grafana` |
| **GitHub Actions in README** | — | — | `cicd.md` | `github` |
| **GitLab CI in README** | — | — | `cicd.md` | `gitlab` |
| **Jenkins in README** | — | — | `cicd.md` | `jenkins` |
| **New project / design phase** | — | — | — | `well-architected` |

> CI/CD detection reads the **README only**, not `.github/workflows/`. At init time the workflow files may not exist yet.

> `init-project` itself is **not** copied into the project — it is installed once per machine as a
> user-level symlink (§1) and is available to every project. A project-local copy would be
> redundant and would break `--sync` (it makes `$CLAUDE_SKILL_DIR` resolve into the project instead
> of the guideline repo — see Troubleshooting §4).

---

## 4. Troubleshooting

**Typing `/init-project` shows no suggestion?**
- Restart Claude Code (skills are loaded at startup).
- Check the symlink: `ls -la ~/.claude/skills/init-project`
- Check the frontmatter: `head -10 ~/.claude/skills/init-project/SKILL.md` — must include `name: init-project`.

**The skill ran but `.claude/` is empty / missing skills?**
- The skill only copies files that **already exist** under `~/Documents/Devops/claude-code-guideline/.claude/`. Verify:
  ```bash
  ls ~/Documents/Devops/claude-code-guideline/.claude/skills/
  ls ~/Documents/Devops/claude-code-guideline/.claude/agents/
  ls ~/Documents/Devops/claude-code-guideline/.claude/rules/
  ```
- A missing source file is silently skipped (not an error).

**`$GUIDELINE_CLAUDE` in `SKILL.md` resolving wrong?**
- `SKILL.md` uses `$(dirname "$(dirname "$CLAUDE_SKILL_DIR")")`. Claude Code sets `CLAUDE_SKILL_DIR` to the running skill's directory. With a symlink, it resolves through the symlink target — i.e. back into the guideline repo — which is correct.
- If you copied the skill instead of symlinking it, the variable resolves to `~/.claude/`, and the `skills/`, `agents/`, `rules/` directories must exist directly under `~/.claude/` (they don't, by default). This is another reason to symlink.

**`CLAUDE.md` already exists — does re-running the skill overwrite it?**
- Yes, it is overwritten. Either back it up first, or pass a different output path:
  ```
  /init-project CLAUDE.new.md
  ```

**`.mcp.json` already exists — what happens?**
- The skill **skips Phase 5 entirely** and leaves the existing `.mcp.json` untouched.

---

## 5. Keeping a project up to date — `--sync` vs. re-run

The skill **copies** skills/agents/rules into `<project>/.claude/` (it does **not** symlink them).
Copies are deliberate — see [§6](#6-project-claude-is-gitignored--copied-not-committed-not-symlinked). The trade-off is
that copies go stale when the guideline repo is updated. There are two ways to refresh.

### Option A — `/init-project --sync` (refresh in place)

Run this in the project after `git pull` in the guideline repo:

```
/init-project --sync
```

It pulls the **latest** version of every skill/agent/rule **already installed** in the project,
overwriting them in place. Then it prints `git diff --stat -- .claude/` so you can review.

| Sync **does** | Sync **does NOT** |
|---|---|
| Refresh existing `.claude/skills/`, `.claude/agents/`, `.claude/rules/` | Add anything not already installed |
| Print a diff for review (no auto-commit) | Touch `CLAUDE.md` (your customizations are safe) |
| | Touch `.mcp.json` (local secrets/placeholders) |
| | Touch `.claude/settings.json` (project-local settings) |

> To **add** a newly-relevant skill/agent (not just refresh existing ones), use
> **`/init-project --add <stack>`** — sync never introduces new files, and a full re-run would
> overwrite the `CLAUDE.md` you customized at G2. Add mode creates only what is absent, leaves
> `CLAUDE.md` alone, and **diffs `settings.json` instead of merging it** — that file is reached by
> neither sync nor re-init, so its new permissions and hooks are what a hand-copy forgets.

Review the diff (`git diff -- .claude/`), then commit whenever you choose — sync never auto-commits.

### Option B — full re-run `/init-project` (re-detect + re-copy)

✅ **Re-run** when:
- A new tech stack is added to the project (e.g. Terraform added to a Node.js project) — you need
  re-detection to pull in the matching skills/agents/rules
- You want a fresh `CLAUDE.md` regenerated from scratch

❌ **Don't re-run** when:
- You've heavily customized `CLAUDE.md` — it will be **overwritten** (use `--sync` instead, which
  leaves `CLAUDE.md` untouched)
- The change is small and doesn't affect the detected tech stack

| | `--sync` | `--add <stack>` | Full re-run |
|---|---|---|---|
| Re-detects tech stack | No | No — you name the stack | Yes |
| Adds newly-relevant skills/agents | No | **Yes**, for that stack | Yes |
| Refreshes existing skills/agents/rules | Yes | No — leaves them alone | Yes |
| Overwrites `CLAUDE.md` | **No** | **No** | **Yes** |
| Reaches `settings.json` | No | Diffs it, prints what is missing | Only when absent |

The last row is the one that decides between them on an existing project: a new stack's
permissions and hooks arrive through **neither** `--sync` nor a re-run, so `--add` is the only mode
that even tells you they are missing.
| Touches `.mcp.json` / `settings.json` | No | Skips if they already exist |

→ For a one-off single-file update, you can still copy directly from
`~/Documents/Devops/claude-code-guideline/.claude/`.

---

## 6. Project `.claude/` is gitignored + copied (not committed, not symlinked)

`/init-project` adds `.claude/` and `.mcp.json` to the project's `.gitignore`. The project repo may
go **public**, and the `.claude/` skills/agents/rules are **internal tooling** — they shouldn't be
exposed (and `.mcp.json` holds local profile/secrets). So the project's `.claude/` is **local,
gitignored, regenerated per machine** via `/init-project` and refreshed via `--sync`.

`CLAUDE.md` is the exception — it stays **tracked**: lightweight project guidance (stack, commands,
gotchas), useful to share and not sensitive.

| | Skill (§1) | Project `.claude/` (Phase 4) | `CLAUDE.md` |
|---|---|---|---|
| Lives at | `~/.claude/` | `<project>/.claude/` | `<project>/` |
| In git? | No (personal tool) | **No — gitignored** (local tooling) | **Yes — tracked** |

Why **copy** the content into the project (not symlink it) even though it's gitignored: a copy is a
**stable local snapshot** you refresh deliberately with `--sync` (see it in `git diff` before
nothing, since it's ignored — but you control when it changes). A symlink would instead be a fragile
absolute-path link into the guideline repo, and would be gitignored all the same — no upside.

> **Private team repo** and you *do* want to share the skills/agents/rules with teammates? Remove
> `.claude/` from `.gitignore` and commit it — then `--sync` + `git diff` review applies as before.

---

## 7. Related docs

- [`aws-iam-mcp-setup.md`](aws-iam-mcp-setup.md) — set up the AWS IAM user that powers all AWS MCP servers
- [`mcp-devops-setup.md`](mcp-devops-setup.md) — full catalog of supported MCP servers with `.mcp.json` snippets
- [`claude-code-core.md`](claude-code-core.md) — overview of Claude Code Core (skills/agents/rules system)
