# Build / test snippets per ecosystem

`/app-cicd` Phase 2 replaces the block between `# >>> app-cicd:build-test` and
`# <<< app-cicd:build-test` in `app-ci.yml` (and `# >>> app-cicd:build` in `app-cd-static.yml`) with
the repo's OWN commands. Rules:

- **Use the repo's scripts, never invent one.** `npm run lint` only if `package.json` has `lint`;
  `pytest` only if tests exist. A step that runs nothing proves nothing.
- **Pin the runtime from the repo** (`.nvmrc`, `.python-version`, `go.mod`'s `go` line, `engines`),
  never a number picked here. No source in the repo → use the Dockerfile's base-image version and say so.
- **Every `uses:` keeps its full commit SHA and `# vX.Y.Z` comment**, copied from the templates.
- **CI may cache dependencies; a release build may not.** Release builds (`app-cd-static.yml`) set
  the cache input off — zizmor's `cache-poisoning` audit fails a tag-triggered workflow that restores
  a cache any branch could have written.

SHAs below match the templates. When the templates move, move these with them.

## Node (npm / pnpm / yarn)

```yaml
      - uses: actions/setup-node@949feb2413d6458794dcd2491c4babbbce0c15c1 # v7.1.0
        with:
          node-version-file: .nvmrc        # or: node-version: '<from engines / Dockerfile>'
          cache: npm                       # pnpm | yarn — CI only; release: package-manager-cache: false
      - run: npm ci                        # pnpm install --frozen-lockfile | yarn install --immutable
      - run: npm run lint                  # only the scripts package.json actually has
      - run: npm test
      - run: npm run build
```

pnpm needs `pnpm/action-setup` (SHA-pinned) **before** `setup-node`. Corepack-managed yarn:
`corepack enable` as the first `run:`.

## Python (uv / poetry / pip)

```yaml
      - uses: actions/setup-python@6d4fd22b20465ccc0f7354476588e8df7c9ca0e0 # v7.1.0
        with:
          python-version-file: .python-version   # or pyproject's requires-python
      - run: pip install uv && uv sync --frozen  # poetry: pipx install poetry && poetry install --no-root
      - run: uv run ruff check .                 # only what the repo already configures
      - run: uv run pytest
```

## Go

```yaml
      - uses: actions/setup-go@<sha> # vX.Y.Z — resolve the SHA when adding (git ls-remote)
        with:
          go-version-file: go.mod
      - run: go vet ./...
      - run: go test -race ./...
      - run: go build ./...
```

## Java (Maven / Gradle)

```yaml
      - uses: actions/setup-java@<sha> # vX.Y.Z
        with:
          distribution: temurin
          java-version: '<from pom / toolchain>'
          cache: maven                        # gradle
      - run: ./mvnw -B verify                 # ./gradlew build
```

## PHP (Composer)

```yaml
      - uses: shivammathur/setup-php@<sha> # vX.Y.Z
        with:
          php-version: '<from composer.json "require.php">'
      - run: composer install --no-interaction --prefer-dist
      - run: vendor/bin/phpunit
```

## Resolving a SHA for an action not listed here

```bash
r=actions/setup-go; t=$(git ls-remote --tags --refs "https://github.com/$r" | awk '{print $2}' \
  | sed 's#refs/tags/##' | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | sort -V | tail -1)
sha=$(git ls-remote "https://github.com/$r" "refs/tags/$t^{}" | awk '{print $1}')
[ -n "$sha" ] || sha=$(git ls-remote "https://github.com/$r" "refs/tags/$t" | awk '{print $1}')
echo "uses: $r@$sha # $t"
```

`^{}` is the peeled commit of an annotated tag; a lightweight tag has none, hence the fallback.
