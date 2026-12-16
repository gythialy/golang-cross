# Agent notes — golang-cross

Read this before touching the repo. Only what cost someone an afternoon the first
time; the repo's own docs cover the rest.

## Repo shape

`Dockerfile.tools` builds `golang-cross-tools`, the base every image sits on:
`Dockerfile.zig` and `Dockerfile.builder` both `FROM` it, and `Dockerfile` sits
`FROM` the latter. `Dockerfile.osx_sdk` is a `FROM scratch` SDK carrier and is
outside that chain.

`versions.json` is the only source of truth for versions — supported majors, the
Go patch and tarball `sha256` per major, the codenames to build, the builders to
publish. The README lists no versions for that reason: adding a Go version must
never require a README edit.

## `.supported` and `.releases` are not the same list

`.supported` is "majors to track", `.releases` is "majors with a record". A new
major appears only in `.supported` first, and `check-update.sh:41` relies on that
state to create its first `.releases` entry.

Check both when hunting drift: iterating only `.releases` silently drops an entire
new major. `release-drift.sh` did exactly that — a missing `.releases[$m]` made jq
error, the process substitution came back empty, the `while` loop never ran, and
the script **exited 0 reporting clean**. Test for absence with `// empty`: a
missing key renders as an object of nulls, not as null.

## Three invariants on the publishing path

1. **The tag owns the signature.** Downstreams assert
   `<workflow>@refs/tags/vX.Y.Z-N`, so publishing straight from `main` would
   invalidate every one of them. The tag has to stay.
2. **A `GITHUB_TOKEN`-created tag does not fire `release: created`**
   (`workflow_dispatch` is the documented exception). This is the root cause of
   every "the tag exists but nothing happened" report — the dispatch must be
   explicit.
3. **Recovery is re-dispatching against the tag that already exists**, not
   re-running `publish-on-merge`: a re-run derives `N+1` and leaves the original
   tag empty forever. `release-drift.sh` inspects every revision of the pinned
   patch, so a half-finished one stays visible even after a later revision
   publishes.

**`outputs` with `push-by-digest=true` and `tags:` cannot coexist.** Both become
image names, and buildx fails every leg with `can't push tagged ref … by digest`.
Push by digest only; the assemble job owns the tag. `build` also has to wait on
`assemble-tools` (`needs`), because its Dockerfile `FROM`s the tag assemble-tools
creates.

**Never identify a merged PR by `base.ref == "main"`.** In a stack every PR except
the bottom one targets its parent branch, so that filter matches only the bottom
and the rest are mistaken for direct pushes — which silently publishes nothing.
Match `merge_commit_sha == <commit>` instead: it equals the squash or merge commit
itself. That bug shipped in #523 and was caught only by the first real merge
(#526); the unit-level check passed because it was fed hand-picked old commits.

**`gh workflow run --ref <tag>` executes the workflow file at that tag, not on
`main`.** Dispatching an old tag is therefore not a way to test current workflow
code — it tests whatever shipped with that tag. Doing exactly that against
`v1.27.4-0` ran the pre-#522 guard (`if [ "$EVENT_NAME" = "release" ]`, which
`workflow_dispatch` bypasses), rebuilt and re-pushed every v1.27.4-0 image, and
stranded the previous digests. They stay pullable and validly signed, but nothing
points at them any more. To exercise current code, dispatch a tag cut from a
commit that contains it — the tags `publish-on-merge` cuts satisfy this, historical
ones do not.

## Lint baselines (compare counts, not "no errors")

| command | baseline | where |
|---|---|---|
| `actionlint .github/workflows/*.yml` | 13 | pre-existing, no new ones |
| `shellcheck -x scripts/*.sh scripts/lib/*.sh` | 11 | `llvm.sh` 9, `release.sh` 1, `clean-cache.sh` 1 |

`-x` is not optional: `check-update.sh` and `check-os-compat.sh` both source
`scripts/lib/dockerhub.sh`, and without it shellcheck cannot see the functions
they call.

Counts matter most on YAML: a batch edit that turns `\"` into a literal backslash
(9 of them) moved the number from 13 to 18, which reading the diff did not catch.

## Four bash / jq traps, all measured here

```sh
# 1. macOS ships bash 3.2 -- no ${var,,}
/bin/bash --version                     # 3.2.57
v=ABC; echo "${v,,}"                    # bad substitution
# use: printf '%s' "$v" | tr '[:upper:]' '[:lower:]'

# 2. under set -e, a function ending in [[ ]] && cmd returns 1 and kills the script
f() { [[ a = b ]] && echo yes; }; f; echo alive     # rc=1, nothing printed
# end the function with an explicit return 0, or use if

# 3. a missing .releases[$m] renders as an all-null object, not null
jq -r '.releases["1.99"].version'            # null     <- looks like a value
jq -r '.releases["1.99"].version // empty'   # empty    <- what you must test

# 4. grep -q races on exit code under pipefail (SC2337)
git tag -l x | grep -q .        # SC2337
[ -n "$(git tag -l x)" ]        # correct
```

Local validation commands live in
[docs/development.md](docs/development.md#validating-a-change) and are not
repeated here. For an image or Dockerfile change, only a local build plus a smoke
test counts.

## Documentation map

| file | reader |
|---|---|
| [README.md](README.md) | people pulling the image: what it is, quick start, tags |
| [docs/verifying-images.md](docs/verifying-images.md) | pinning a digest: signing identity, traps |
| [docs/migrating-to-zig.md](docs/migrating-to-zig.md) | coming from osxcross: the `CC`/`CXX` mapping |
| [docs/osxcross.md](docs/osxcross.md) | the legacy toolchain, frozen at 1.24 |
| [docs/development.md](docs/development.md) | maintainers: building, testing, bumping, publishing |

The design rationale and measurements behind the publishing path are in issue
#494; `docs/development.md#publishing` is its implementation-state version. When
the two disagree, the docs win and the docs get fixed.
