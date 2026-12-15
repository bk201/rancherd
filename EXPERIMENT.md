# Experiment: faster buildkit-cache-mounts restore and save

Goal: speed up the restore (actions/cache + inject) and save (extract +
actions/cache) of
`harvester/harvester-actions/actions/buildkit-cache-mounts@7c7d0f0e4af9cc19fd7cd71769519e280db832c3`
as used by this repo's `build.yml` (mounts `rancherd-go-mod-gha-ci` and
`rancherd-go-build-gha-ci`, builder `default`, docker driver).

The action is copied to `.github/actions/buildkit-cache-mounts/` and changed
one step per commit. Each commit uses its own `key-prefix` part (`expN`) so
its first CI run starts cold.

`EXPERIMENT.html` (open in a browser) has the same results with
data-flow figures for each step.

## Reference (upstream PR #138, run 49460566878)

| | Attempt 1 (cold + save) | Attempt 2 (warm, exact hit) |
|---|---|---|
| Job total | 11m04s | 4m34s |
| Restore step | 0s (miss) | 2m29s |
| `make ci` | 7m59s | 2m03s |
| Post (save) | 3m02s | 0s |

Restore 2m29s = download 6s + actions/cache unzstd 37s + inject context
(7.52 GB) 34.5s + `tar -xpf` 63.9s + ~7s setup.
Save 3m02s = `tar -cf` 39.8s + `COPY --from=extract` 36.1s + local exporter
54.0s + actions/cache zstd 33s + upload 5s.

## Results

### CI summary (bk201/rancherd, ubuntu-latest)

| Step | Save (post step) | Warm restore step | Warm `make ci` | Warm job | Cache entry |
|---|---|---|---|---|---|
| Reference (upstream run 49460566878) | 182s | 149s | 123s | 277s (4m34s) | 1.61 GB |
| exp0 baseline | 180s (upload stalled ~22s) | 121s | 90s | 221s | 1.61 GB |
| exp1 tar output stream | 104s | 142s (inject unchanged; variance) | 94s | 240s | 1.61 GB |
| exp3 + zstd-compressed tars | **39s** | **84s** | 105s | **193s** | 1.60 GB |

Single runs; the same unchanged inject took 121s and 142s on two runners,
so treat differences under ~20% as noise. Every warm run had 0
`go: downloading` lines and a `[build]` step of 5-7s (cold: ~100s+).

### All measurements

Local: 16 cores, NVMe, docker 29.7.2, buildx 0.36.1, default (docker) driver.
The local machine is about 4-6x faster than the CI runner per step, so local
numbers show the direction and relative size of a change; CI numbers are the
real measure. "Outer zstd/unzstd" emulates actions/cache
(measured with `tar | zstd -T0 --long=30`; actions/cache v6.1.0 actually runs
plain `zstdmt`, see "actions/cache compression" below, so the local outer sizes
are smaller than on CI: 1.20 vs 1.61 GB for exp0).

| Step | Change | Local extract | Local outer zstd | Local outer unzstd | Local inject | Local warm `make ci` | Stored size (outer) | CI cold/save run | CI warm restore | CI warm `make ci` |
|---|---|---|---|---|---|---|---|---|---|---|
| exp0 `cd73ca3` | Baseline (upstream copy) | 27.0s (RUN 10.9 + COPY 7.0 + export 8.9) | 13.3s | 5.7s | 27.2s (context 13.7 + tar -x 13.2) | 31.5s, 0 downloads | 7.52 GB raw / 1.20 GB | run 49498096902/1: job 614s; save 180s = extract 108.5 (RUN 38.3 + COPY 22.9 + export 36.0) + tar+zstd 16.0 + upload 55.5 (~22s stalled at 96%) | run 49498096902/2: 121s = download 9.7 + unzstd 28.2 + inject 81.8 (context 25.5 + tar -x 48.1); job 221s | 90s, 0 downloads, `[build]` 5.2s |
| exp1 `da2987e` | Save via `--output type=tar,dest=-` piped to `tar -x`; no scratch/COPY stage | 19.8s (RUN 10.0 + tar stream 9.5) | 13.6s | 5.8s | 26.3s (unchanged) | 29.9s, 0 downloads | 7.52 GB raw / 1.20 GB | run 49500715927/1: job 539s; save 104s = extract 91.5 (RUN 50.2 + tar stream 38.0) + tar+zstd 9.2 + upload 3.3 | run 49500715927/2: 142s = download 4.3 + unzstd 34.6 + inject 101.7 (context 30.2 + tar -x 63.7; inject unchanged from exp0); job 240s | 94s, 0 downloads, `[build]` 6.5s |
| exp2 (not committed) | Inject via a stdin tar-stream context (`-`) | - | - | - | **40.6s** (remote context 14.3 + `copy /context` 5.2 + tar -x 13.2) | - | - | skipped (slower locally) | - | - |
| exp3 `968cdee` | Store `<id>.tar.zst`: `tar \| zstd -T0` / `zstd -dc \| tar -xp` in BuildKit; helper image alpine:3.25 (+`apk add zstd`) | 12.8s (RUN 9.3 + tar stream 2.6) | 2.4s | 1.2s | 17.1s (context 1.69 GB 3.4 + unzstd\|tar -x 13.3) | 31.6s, 0 downloads | 1.69 GB raw / 1.60 GB | run 49503169417/1: job 451s; save 39s = extract 24.5 (RUN tar\|zstd 18.7 + tar stream 3.6) + tar+zstd 4.6 + upload 9.8 | run 49503169417/2: 84s = download 10.5 + unzstd 4.6 + inject 67.5 (context 1.69 GB 3.1 + `apk add zstd` 15.6 + unzstd\|tar -x 49.4); job 193s | 105s, 0 downloads, `[build]` 5.7s |

Every committed step passed the local round trip: extract -> outer
zstd/unzstd -> prune the two mounts -> inject -> list both mounts -> compare
with the listing taken before the extract (101,513 entries; mode, numeric
owner, size, name, and file mtime match; only directory mtimes differ) ->
warm `make ci` with the layer cache busted: no `go: downloading`, `[build]`
4.4s vs 105s cold. Go module dirs stay `dr-xr-xr-x 0/0`.

Local cold `make ci` (empty mounts): 215s.

### Notes per step

- **exp1** drops one full 7.5 GB copy inside BuildKit (the COPY stage) and
  replaces the local exporter with a tar stream. Locally the stream costs
  about the same as the local exporter (9.5s vs 8.9s), so the local gain is
  the COPY stage. On CI the COPY was 36s and the exporter 54s; the stream
  still writes 7.5 GB on the runner. The tar stream includes the helper
  image's files (a few MB), which `tar -x ... cache-output` discards.
- **exp2** is slower: with a stdin tar context BuildKit uploads the tar,
  unpacks it into a "remote build context", then copies it again
  (`copy /context /`) before the RUN sees it. It also needs a GNU-format
  tar (buildx does not detect the runner's pax default as a tar) and the
  Dockerfile inside the tar. Rejected without a CI run.
- **exp3** shrinks every byte that crosses the runner/BuildKit boundary
  and every runner-side copy to ~1.7 GB, and makes the actions/cache
  compression nearly free (it recompresses already compressed data). The
  decompression overlaps with `tar -x`, so the in-BuildKit extract time is
  unchanged locally. Trade-offs:
  - Needs zstd in the helper image. No SUSE BCI image tested ships the zstd
    CLI (bci-busybox, bci-micro, bci-minimal, bci-base), so the default
    becomes a digest-pinned `alpine:3.25`, and a helper stage runs
    `command -v zstd || apk add --no-cache zstd` (0.8s; needs network in that
    stage only, the copy RUN stays `--network=none`). Upstream may prefer a
    prebuilt helper image with zstd to avoid the apk download.
  - The stored entry size is unchanged on CI (1.60 vs 1.61 GB): inner
    `zstd -T0` and actions/cache's `zstdmt` use the same level. (Locally it
    looked larger, 1.60 vs 1.20 GB, only because the harness emulated the
    outer pass with `--long=30`.) Inner `--long` or a higher level could
    shrink it; download/upload were only 3-11s for 1.6 GB on CI.
  - The stored format changes (`.tar` -> `.tar.zst`). Old entries are
    ignored (inject finds no `<id>.tar.zst`), so callers should bump their
    key prefix, or the action should add a format version to the key.

### Candidate 4: cache less (repo side, findings only)

Fresh go-build cache sizes per `make` target (`du -sm` in BuildKit):

| Targets | go-build | files |
|---|---|---|
| `build` only (amd64 + arm64, `CGO_ENABLED=0`, static) | 3.8 GB | - |
| `test` only (`go test -cover -tags=test ./...`) | 1.9 GB | 13,088 |
| `validate` only (golangci-lint + go fmt) | 1.9 GB | 9,165 |
| `ci` (all) | 5.4 GB | 24,392 |

The go-mod cache is 1.99 GB. Observations:

- Each release arch compiles the whole dependency tree once (~1.9 GB each).
  `test` and `validate` together add ~1.6 GB more, mostly one shared
  host-arch compile set with the default environment (CGO on in the
  builder image, `-tags=test`), which shares little with the `CGO_ENABLED=0`
  release builds.
- Possible repo-side reductions (not measured): run tests and lint with
  the same `CGO_ENABLED`/tags as the amd64 build where the code allows it
  (the builder installs `trousers-devel`, so check whether any package
  needs cgo first); or cache only what PRs need (e.g. skip arm64 in PR
  builds).
- The golangci-lint cache (`$HOME/.cache/golangci-lint`) is not in a cache
  mount, so `validate` runs lint cold every time (22.6s locally, the
  largest step of a warm `make ci`). Mounting it would speed up warm
  builds (separate from this action's speed).

## Local vs CI

The direction of every change matches; the size does not, because the CI
runner's disk is much slower relative to its CPU than the local NVMe.

Runners: all six CI runs used image ubuntu-26.04 (release 20261129.15)
in five regions (us-west-2, us-east-1, centralus, eastus2). `validate`
(CPU-bound, golangci-lint cache never restored) took 41.9-47.3s in every
run (+-6%), so CPU was similar; I/O varied more: the same `tar -x` into
the mounts took 48.1s (exp0, us-east-1) and 63.7s (exp1, eastus2), and
the unchanged inject 81.8s vs 101.7s.

Per phase, local -> CI (seconds):

| Phase | exp0 | exp1 | exp3 | CI / local |
|---|---|---|---|---|
| Save: RUN tar inside BuildKit | 10.9 -> 38.3 | 10.0 -> 50.2 | 9.3 -> 18.7 (tar \| zstd) | 3.5-5x; 2x for exp3 |
| Save: COPY stage | 7.0 -> 22.9 | - | - | 3.3x |
| Save: export to runner | 8.9 -> 36.0 | 9.5 -> 38.0 | 2.6 -> 3.6 | ~4x for 7.5 GB |
| Restore: context transfer | 13.7 -> 25.5 | (same code) -> 30.2 | 3.4 -> 3.1 | ~2x for 7.5 GB |
| Restore: `tar -x` into mounts | 13.2 -> 48.1 | (same code) -> 63.7 | 13.3 -> 49.4 | 3.6-4.8x |
| Restore: `apk add zstd` | - | - | 0.8 -> 15.6 | ~20x |

Totals, local -> CI:

| | exp0 | exp1 | exp3 |
|---|---|---|---|
| Extract (save) | 27.0 -> 108.5 | 19.8 -> 91.5 (-27% local, -16% CI) | 12.8 -> 24.5 (-53% local, -77% CI) |
| Inject (restore) | 27.2 -> 81.8 | unchanged | 17.1 -> 67.5 (-37% local, -17% to -34% CI) |

- Save gains more on CI: steps that write 7.5 GB cost 3.5-5x more there,
  so writing 1.7 GB instead (exp3) pays off more; the RUN's CI/local
  ratio fell from ~4x to 2x.
- Restore gains less on CI: writing 7.5 GB of small files into the
  mounts is the same in every step and is 49-64s on CI, and `apk add
  zstd` (15.6s on CI vs 0.8s locally) eats part of exp3's gain.
- exp1's save gain is within noise on CI: its extract was 17s faster
  than exp0's, but its RUN happened to be 12s slower on that runner.

So local runs ranked the changes correctly (exp3 > exp1 > baseline >
exp2) but under-predicted the save gain and over-predicted the restore
gain. Every CI number is one run on a randomly assigned runner, and
identical code varied by up to ~30%; firm percentages would need about
three cold+warm pairs per step.

## actions/cache compression

actions/cache v6.1.0 (`55cc834`) has no option to disable compression:
its inputs are `path`, `key`, `restore-keys`, `upload-chunk-size`,
`fail-on-cache-miss`, `lookup-only`, `save-always`, and
`getCompressionMethod()` picks `zstdmt` (zstd -T0, no `--long`) when
`zstd` is on PATH, else gzip (`tar -z`). The compression method is part of
the cache version, so entries only match the same method. Workarounds
(a `zstdmt` shim on PATH, or artifacts with `compression-level: 0`) are
fragile or lose key/prefix lookup. With exp3 the extra pass costs only
4.6s on save and 4.6s on restore, so it is not worth working around.

## Recommendation

1. **Propose exp1 + exp3 upstream to harvester/harvester-actions** (tar
   output stream for save, and zstd-compressed `<id>.tar.zst` stored per
   mount). On CI, save drops from ~180s to 39s (-78%) and the warm restore
   from 121-149s to 84s (-30-44%); the cache entry size is unchanged
   (1.60 vs 1.61 GB). The remaining restore cost is `tar -x` of 7.5 GB of
   small files into the mounts (~49s), which only caching less reduces.
   Points to settle upstream:
   - **zstd in the helper image.** `apk add zstd` took 15.6s on a CI
     runner (0.8s locally), about 12s of the 67.5s inject; the post-step
     extract pays it again when the layer is not already there. A
     prebuilt, pinned helper image that already ships zstd (and tar)
     would remove that and the runtime dependency on the Alpine mirrors.
     The `command -v zstd ||` guard already lets such an image skip apk.
   - **Format versioning.** `.tar` -> `.tar.zst` changes what is stored;
     inject ignores old entries (no `<id>.tar.zst`) so nothing breaks,
     but the first run after upgrading restores nothing. Add a format
     tag to the key (e.g. `<key-prefix>-v2-<sha>`) so old and new entries
     do not shadow each other via the restore-key prefix.
   - Optional: inner `zstd --long=27`/level tuning to shrink the entry;
     not needed for speed (upload/download were 3-11s).
2. **Do not pursue exp2** (stdin tar context for inject); BuildKit copies
   the context twice and it was 50% slower locally.
3. Repo side (rancherd): consider caching less (candidate 4; go-build is
   5.4 GB, 3.8 GB of it the two release arches) and mounting the
   golangci-lint cache, the largest step of a warm `make ci`.

## Reproducing locally

`hack/bkcm-experiment/h.sh` (work dir `$WORK`, default `/tmp/bkcm-exp`):

```sh
H=hack/bkcm-experiment/h.sh
make ci MK_REPO_ID=gha-ci                # populate the mounts once (cold)
$H list x $WORK/src.txt                  # listing before the round trip
$H extract $WORK/cache                   # time the action's extract
$H outer-zstd $WORK/cache                # emulate actions/cache save
$H prune                                 # drop only the two gha-ci mounts
$H outer-unzstd $WORK/rt                 # emulate actions/cache restore
$H inject $WORK/rt                       # time the action's inject
$H list x $WORK/rt.txt
hack/bkcm-experiment/cmp.sh $WORK/src.txt $WORK/rt.txt
$H make x $WORK/make.log                 # warm make ci, layer cache busted
```

Set `HELPER_IMAGE=registry.suse.com/bci/bci-busybox:latest` for exp0 and
exp1 (the harness defaults to the exp3 alpine image), and `SCRIPT=` to test
an uncommitted script variant.

CI numbers come from read-only API calls:

```sh
hack/bkcm-experiment/ci-timings.sh <run-id> <attempt>     # step durations, BuildKit lines
gh api repos/bk201/rancherd/actions/jobs/<job-id>/logs > job.log
python3 -I hack/bkcm-experiment/ci-phases.py job.log       # download/unzstd/inject, extract/zstd/upload
```
