#!/usr/bin/env bash
# preflight.sh — read-only facts about an application repo, for /app-cicd Phase 0.
#
# Prints `key=value` lines and nothing else on stdout, so the skill can quote them back verbatim.
# It decides nothing: every value is something it SAW in the repo, and an empty value means "not
# found", never "assumed". Exit 0 on success, 1 when the directory is not a git work tree (stop there).
#
# Usage: preflight.sh [--repo <dir>]
set -uo pipefail

repo="."
while [ $# -gt 0 ]; do
  case "$1" in
    --repo) [ -n "${2:-}" ] || { echo "error=--repo needs a directory"; exit 2; }; repo="$2"; shift 2 ;;
    -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

cd "$repo" 2>/dev/null || { echo "error=cannot cd into $repo"; exit 1; }
root=$(git rev-parse --show-toplevel 2>/dev/null) || { echo "error=not a git work tree: $repo"; exit 1; }
cd "$root" || exit 1

kv() { printf '%s=%s\n' "$1" "$2"; }
has() { [ -e "$1" ]; }
first_existing() { for f in "$@"; do [ -e "$f" ] && { printf '%s' "$f"; return; }; done; }

kv repo_root "$root"
kv current_branch "$(git rev-parse --abbrev-ref HEAD 2>/dev/null)"
kv default_branch "$(git symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^origin/##')"
kv dirty_files "$(git status --porcelain 2>/dev/null | wc -l | tr -d ' ')"

# Long-lived branches that exist locally or on origin — the candidates for branch → environment.
branches=$(git for-each-ref --format='%(refname:short)' refs/heads refs/remotes/origin 2>/dev/null \
  | sed 's#^origin/##' | grep -Ex 'main|master|develop|development|dev|staging|stage|demo|release' | sort -u | tr '\n' ' ')
kv long_lived_branches "${branches% }"
kv tags_v "$(git tag -l 'v*' 2>/dev/null | wc -l | tr -d ' ')"

# --- container --------------------------------------------------------------------------------
kv dockerfile "$(first_existing Dockerfile dockerfile)"
kv other_dockerfiles "$(git ls-files '*Dockerfile*' 2>/dev/null | grep -vx 'Dockerfile' | tr '\n' ' ' | sed 's/ $//')"
kv dockerignore "$(first_existing .dockerignore)"
kv compose "$(first_existing compose.yaml compose.yml docker-compose.yml docker-compose.yaml)"

# --- ecosystems (root manifests) and every lockfile in the repo (SCA only sees what is LOCKED) ----
files=$(git ls-files --cached --others --exclude-standard 2>/dev/null)
eco=()
has package.json && eco+=(npm)
{ has pyproject.toml || has requirements.txt || has Pipfile || has setup.py; } && eco+=(pip)
has go.mod && eco+=(gomod)
has pom.xml && eco+=(maven)
{ has build.gradle || has build.gradle.kts; } && eco+=(gradle)
has composer.json && eco+=(composer)
has Gemfile && eco+=(bundler)
kv ecosystems "${eco[*]:-}"
# Not only the root: a second package (packaging/lambda/package-lock.json) ships too, and Dependabot
# needs an entry per directory.
kv lockfiles "$(grep -E '(^|/)(package-lock\.json|npm-shrinkwrap\.json|yarn\.lock|pnpm-lock\.yaml|bun\.lockb?|poetry\.lock|uv\.lock|Pipfile\.lock|requirements\.txt|go\.sum|gradle\.lockfile|composer\.lock|Gemfile\.lock)$' <<<"$files" \
  | grep -vE '(^|/)(node_modules|vendor)/' | sort | tr '\n' ' ' | sed 's/ $//')"
# secret-scan.yml blocks these: the required check is red until they leave the repo.
kv tracked_env_files "$(git ls-files 2>/dev/null | grep -E '(^|/)\.env(\.[^/]+)?$' | grep -vE '\.(example(\.[^/]+)?|sample|template|dist)$' | tr '\n' ' ' | sed 's/ $//')"

# --- Node specifics: package manager, version source, scripts, framework ----------------------
if has package.json; then
  pm=npm
  has pnpm-lock.yaml && pm=pnpm
  has yarn.lock && pm=yarn
  { has bun.lock || has bun.lockb; } && pm=bun
  kv node_package_manager "$pm"
  kv node_version_file "$(first_existing .nvmrc .node-version .tool-versions)"
  kv node_engines "$(python3 -I -c 'import json;print(json.load(open("package.json")).get("engines",{}).get("node",""))' 2>/dev/null)"
  kv node_scripts "$(python3 -I -c 'import json;print(" ".join(sorted(json.load(open("package.json")).get("scripts",{}))))' 2>/dev/null)"
  deps=$(python3 -I -c 'import json;d=json.load(open("package.json"));print(" ".join(sorted({**d.get("dependencies",{}),**d.get("devDependencies",{})})))' 2>/dev/null)
  fw=""
  for f in next nuxt vite @angular/core react-scripts @sveltejs/kit astro \
           @nestjs/core express fastify hono koa @hapi/hapi; do
    case " $deps " in *" $f "*) fw="$fw $f" ;; esac
  done
  kv node_frameworks "${fw# }"
fi

# --- static-site hints: config files that pin an output directory ------------------------------
kv static_hints "$(for f in vite.config.ts vite.config.js vite.config.mjs next.config.js next.config.mjs next.config.ts nuxt.config.ts angular.json astro.config.mjs svelte.config.js; do has "$f" && printf '%s ' "$f"; done | sed 's/ $//')"

# --- what is already there (extend, never clobber) ---------------------------------------------
kv existing_workflows "$(find .github/workflows -maxdepth 1 -type f \( -name '*.yml' -o -name '*.yaml' \) 2>/dev/null | sort | tr '\n' ' ' | sed 's/ $//')"
kv existing_dependabot "$(first_existing .github/dependabot.yml .github/dependabot.yaml)"
kv existing_renovate "$(first_existing renovate.json renovate.json5 .github/renovate.json .renovaterc .renovaterc.json)"
kv existing_gitleaks_config "$(first_existing .gitleaks.toml)"
kv existing_hadolint_config "$(first_existing .hadolint.yaml .hadolint.yml)"
kv existing_grype_config "$(first_existing .grype.yaml .grype.yml)"
kv existing_sonar_config "$(first_existing sonar-project.properties)"
kv existing_codeowners "$(first_existing .github/CODEOWNERS CODEOWNERS docs/CODEOWNERS)"

# --- deployment-target hints (the skill weighs these; this script only reports them) -----------
k8s=""; ecs=""; lambda_docs=""
for f in CLAUDE.md .claude/CLAUDE.md README.md docs/specs/*.md; do
  [ -f "$f" ] || continue
  grep -qiE 'kubernetes|\beks\b|argo ?cd|helm|kustomiz' "$f" 2>/dev/null && k8s="$k8s $f"
  grep -qiE '\becs\b|fargate|codedeploy' "$f" 2>/dev/null && ecs="$ecs $f"
  grep -iE '\blambda\b' "$f" 2>/dev/null | grep -qviE 'lambda@edge' && lambda_docs="$lambda_docs doc:$f"
done
kv hint_kubernetes "${k8s# }"
kv hint_ecs "${ecs# }"
# A function has no Dockerfile and often a `build` script — the same shape as a static client. Its own
# files, dependencies and handler types tell them apart; a doc mention alone may be about another repo.
lambda=""
for f in serverless.yml serverless.yaml serverless.ts samconfig.toml sst.config.ts; do has "$f" && lambda="$lambda file:$f"; done
for f in template.yaml template.yml; do grep -qs 'AWS::Serverless' "$f" && lambda="$lambda file:$f"; done
for d in @types/aws-lambda aws-lambda serverless serverless-http @middy/core @aws-lambda-powertools/logger \
         @vendia/serverless-express @codegenie/serverless-express @fastify/aws-lambda; do
  case " ${deps:-} " in *" $d "*) lambda="$lambda dep:$d" ;; esac
done
grep -qsE '^\s*"?(mangum|aws-lambda-powertools|chalice)\b' requirements.txt pyproject.toml && lambda="$lambda dep:python"
for f in $(git grep -lE 'hono/aws-lambda|APIGatewayProxy(Event|Handler)|LambdaFunctionURL|awslambda\.|def lambda_handler' -- '*.ts' '*.js' '*.mjs' '*.py' 2>/dev/null | head -3); do lambda="$lambda code:$f"; done
lambda="$lambda$lambda_docs"
kv hint_lambda "${lambda# }"
kv k8s_manifests "$(git ls-files 2>/dev/null | grep -E '(^|/)(kustomization\.ya?ml|Chart\.yaml)$' | head -5 | tr '\n' ' ' | sed 's/ $//')"
kv task_definition_files "$(git ls-files 2>/dev/null | grep -iE 'task-?def[a-z-]*\.json$' | head -5 | tr '\n' ' ' | sed 's/ $//')"
