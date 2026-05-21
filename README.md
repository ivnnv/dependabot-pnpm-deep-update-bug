# dependabot-core deep_update_fallback corruption repro

Minimal reproduction for a pnpm-lock.yaml + package.json corruption produced by
[`dependabot/dependabot-core`](https://github.com/dependabot/dependabot-core)
when it falls back to `pnpm update <dep> --depth Infinity --lockfile-only`
during a transitive security update.

## Symptom in real PRs

Every pnpm security update PR Dependabot opens for a transitive dependency
ships with `pnpm-lock.yaml` `specifier:` lines rewritten for unrelated
direct dependencies, with no matching changes to `package.json`. CI's
frozen-lockfile install then rejects the PR.

```diff
 '@apollo/client':
-        specifier: ^3.13.0
+        specifier: ^3.14.0
         version: 3.14.0(graphql@16.12.0)
 '@babel/core':
-        specifier: ^7.21.4
+        specifier: ^7.29.0
         version: 7.29.0
 ...
```

`package.json` still says `^3.13.0` and `^7.21.4` in the same PR, so the
lockfile importer section no longer matches the manifest.

## Root cause

`pnpm_lockfile_updater.rb` falls back through three commands. When the
primary `pnpm update <dep>@<ver> --lockfile-only --no-save -r` and the
following `pnpm install --lockfile-only` both produce no change (typical
for transitive deps not listed in any `package.json`), it calls
[`run_pnpm_deep_update_command`](https://github.com/dependabot/dependabot-core/blob/main/npm_and_yarn/lib/dependabot/npm_and_yarn/native_helpers.rb#L72-L84):

```ruby
def self.run_pnpm_deep_update_command(dependency_name, recursive: false)
  flags = recursive ? "-r --include-workspace-root " : ""
  Helpers.run_pnpm_command(
    "#{flags}update #{dependency_name} --depth Infinity --lockfile-only",
    fingerprint: "#{flags}update <dependency_name> --depth Infinity --lockfile-only"
  )
end
```

The comment immediately above this method claims the command updates
the lockfile "without modifying any package.json (unlike `pnpm audit --fix`)".
That is not the behavior of current pnpm. On both pnpm `9.0.5` (the
version corepack picks inside the dependabot-updater-npm container when
the target repo's `packageManager` field is set to `pnpm@9.0.5`) and
pnpm `10.16.0` (the version baked into the same image globally),
this command:

1. Rewrites `dependencies` / `devDependencies` ranges in `package.json` to
   `^<currently-resolved-version>` for every direct dep whose resolved
   version is newer than its declared caret floor.
2. Rewrites the matching `specifier:` lines in `pnpm-lock.yaml`.

`PnpmLockfileUpdater` returns only the lockfile content back to the
Dependabot pipeline. `PackageJsonUpdater` then computes the final
`package.json` from the original, applying only the target dependency's
requirement update (none in the transitive case). The temp-dir
`package.json` mutations get discarded; the lockfile mutations survive.
The resulting PR ships lockfile changes with no matching `package.json`
changes, and CI's frozen-lockfile install fails.

## Candidate fix

Add `--no-save` to the deep-update command:

```diff
-"#{flags}update #{dependency_name} --depth Infinity --lockfile-only",
+"#{flags}update #{dependency_name} --depth Infinity --lockfile-only --no-save",
```

`--no-save` tells pnpm not to rewrite ranges in `package.json`. Verified
locally to:

- still bump the target transitive in the lockfile (the legitimate
  security update);
- produce zero `specifier:` rewrites and zero `package.json` mutations.

## Reproduce

Requires `corepack`/`pnpm`. From a clean checkout:

```
./repro.sh
```

Sample output (May 2026, registry state):

```
pnpm version: 9.0.5

=== Without --no-save (current dependabot behavior) ===
  command : pnpm update ws --depth Infinity --lockfile-only
  lockfile specifier rewrites : 10
  package.json diff lines     : 18
  package.json delta:
    -        "axios": "^1.0.0",
    -        "lodash": "^4.0.0",
    -        "socket.io": "^4.0.0",
    -        "debug": "^4.0.0",
    -        "dotenv": "^16.0.0"
    +        "axios": "^1.16.1",
    +        "debug": "^4.4.3",
    +        "dotenv": "^16.6.1",
    +        "lodash": "^4.18.1",
    +        "socket.io": "^4.8.3"

=== With --no-save (proposed fix) ===
  command : pnpm update ws --depth Infinity --lockfile-only --no-save
  lockfile specifier rewrites : 0
  package.json diff lines     : 0
```

The exact specifier counts depend on registry state at the time of the
run. The shape is stable: any package.json with caret-floor ranges below
the latest registry version on a tracked dep will be rewritten by the
unflagged command.

## Tested image

- `ghcr.io/dependabot/dependabot-updater-npm:latest` digest
  `sha256:6111cd1d49d96c63913ea564ce5c245435f047816cede5ba2d555c776861ebd6`
  (pnpm 10.16.0 global, corepack 0.34.6)

## Affected since

PR [dependabot/dependabot-core#14589](https://github.com/dependabot/dependabot-core/pull/14589)
("Audit fix fallback", merged 2026-04-27) introduced the deep-update
fallback path. Every transitive pnpm security PR since then is affected
when `enable_audit_fix_fallback` is enabled for the user's repository.
