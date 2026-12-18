#!/usr/bin/env bash
# preflight.sh — read-only facts about an application repo, for /app-cicd Phase 0.
#
# Prints `key=value` lines and nothing else on stdout, so the skill can quote them back verbatim.
# It decides nothing: every value is something it SAW in the repo, and an empty value means "not
# found", never "assumed". Exit 0 on success, 1 when the directory is not a git work tree.
#
# Usage: preflight.sh [--repo <dir>]
set -uo pipefail

repo="."
while [ $# -gt 0 ]; do
  case "$1" in
    --repo) repo="${2:?--repo needs a directory}"; shift 2 ;;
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

# --- ecosystems and their lockfiles (SCA only sees what is LOCKED) ------------------------------
eco=(); locks=()
if has package.json; then
  eco+=(npm)
  for l in package-lock.json npm-shrinkwrap.json yarn.lock pnpm-lock.yaml bun.lock bun.lockb; do has "$l" && locks+=("$l"); done
fi
if has pyproject.toml || has requirements.txt || has Pipfile || has setup.py; then
  eco+=(pip)
  for l in poetry.lock uv.lock Pipfile.lock requirements.txt; do has "$l" && locks+=("$l"); done
fi
has go.mod && { eco+=(gomod); has go.sum && locks+=(go.sum); }
has pom.xml && eco+=(maven)
{ has build.gradle || has build.gradle.kts; } && { eco+=(gradle); has gradle.lockfile && locks+=(gradle.lockfile); }
has composer.json && { eco+=(composer); has composer.lock && locks+=(composer.lock); }
has Gemfile && { eco+=(bundler); has Gemfile.lock && locks+=(Gemfile.lock); }
kv ecosystems "${eco[*]:-}"
kv lockfiles "${locks[*]:-}"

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
  for f in next nuxt vite @angular/core react-scripts @sveltejs/kit astro @nestjs/core express fastify; do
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
k8s=""; ecs=""
for f in CLAUDE.md .claude/CLAUDE.md README.md docs/specs/*.md; do
  [ -f "$f" ] || continue
  grep -qiE 'kubernetes|\beks\b|argo ?cd|helm|kustomiz' "$f" 2>/dev/null && k8s="$k8s $f"
  grep -qiE '\becs\b|fargate|codedeploy' "$f" 2>/dev/null && ecs="$ecs $f"
done
kv hint_kubernetes "${k8s# }"
kv hint_ecs "${ecs# }"
kv k8s_manifests "$(git ls-files 2>/dev/null | grep -E '(^|/)(kustomization\.ya?ml|Chart\.yaml)$' | head -5 | tr '\n' ' ' | sed 's/ $//')"
kv task_definition_files "$(git ls-files 2>/dev/null | grep -iE 'task-?def[a-z-]*\.json$' | head -5 | tr '\n' ' ' | sed 's/ $//')"
