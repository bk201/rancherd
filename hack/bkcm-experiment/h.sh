#!/bin/bash
# Local harness for the buildkit-cache-mounts experiment.
# Usage: h.sh {extract|inject|prune|list|make|outer-zstd|outer-unzstd|du} [cache-dir]
set -euo pipefail
WORK=${WORK:-/tmp/bkcm-exp}; mkdir -p "$WORK"
REPO=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)
SCRIPT=${SCRIPT:-$REPO/.github/actions/buildkit-cache-mounts/scripts/buildkit-cache-mounts.sh}
export MOUNTS=$'rancherd-go-mod-gha-ci\nrancherd-go-build-gha-ci'
export BUILDER=default
export HELPER_IMAGE=${HELPER_IMAGE:-docker.io/library/alpine:3.25@sha256:69447917796609cfd4bc55d0e4989e311549510ca3c5ee4eb768e25dce5f78bc}
export CACHE_PATH=${2:-$WORK/cache}
t() { local s=$(date +%s.%N); "$@"; local rc=$?; echo "TIME $(awk -v a=$s -v b=$(date +%s.%N) "BEGIN{printf \"%.1f\", b-a}") s: $*" >&2; return $rc; }
mount_records() {
  docker buildx du --builder default --verbose --filter type=exec.cachemount 2>/dev/null |
    awk '/^ID:/{id=$2} /^Description:/ && /rancherd-go-(mod|build)-gha-ci/{print id}'
}
case $1 in
  extract) t bash "$SCRIPT" extract ;;
  inject)  t bash "$SCRIPT" inject ;;
  prune)
    for r in $(mount_records); do docker buildx prune --builder default -f --filter id=$r >/dev/null; done
    echo "remaining records: $(mount_records | wc -l)" ;;
  du) docker buildx du --builder default --verbose --filter type=exec.cachemount 2>/dev/null |
        awk '/^ID:/{id=$2} /^Size:/{sz=$2} /^Description:/ && /gha-ci/{print id, sz, $NF}' ;;
  list)
    # Listing (mode owner size name) of every mount, through the helper image.
    out=${3:-$WORK/list.txt}
    run="RUN --network=none"
    i=0; for id in $MOUNTS; do run+=" --mount=type=cache,target=/mnt/$i,id=$id,readonly"; i=$((i+1)); done
    docker buildx build --builder default --progress=quiet --build-arg B=$(date +%s%N) --output type=local,dest=$WORK/listout - >/dev/null <<DF
FROM registry.suse.com/bci/bci-base:latest AS l
ARG B
$run bash -c "set -e; mkdir /o && cd /mnt && set -o pipefail; tar --numeric-owner -cvvf /dev/null . | LC_ALL=C sort -k6 > /o/list.txt"
FROM scratch
COPY --from=l /o/list.txt /
DF
    mv $WORK/listout/list.txt "$out"; rmdir $WORK/listout
    wc -l "$out"; md5sum "$out" ;;
  make)
    # Bust the layer cache (untracked file in the context), then time make ci.
    date +%s%N > $REPO/.layer-bust
    log=${3:-$WORK/make.log}
    ( cd $REPO && t make ci MK_REPO_ID=gha-ci ) > "$log" 2>&1
    rm -f $REPO/.layer-bust
    tail -1 "$log"; echo "go: downloading lines: $(grep -c 'go: downloading' "$log" || true)"
    grep -E '^#[0-9]+ DONE|RUN --mount' "$log" | grep -B1 DONE | grep -A1 'scripts/(build|test|validate)' | grep -E 'scripts|DONE' ;;
  outer-zstd)   # emulate actions/cache save compression
    t sh -c "tar -cf - -P -C '$CACHE_PATH' . | zstd -T0 --long=30 -o '$WORK/outer.tzst' -f -q"; ls -l "$WORK/outer.tzst" ;;
  outer-unzstd)
    rm -rf "$CACHE_PATH"; mkdir -p "$CACHE_PATH"
    t sh -c "zstd -d --long=30 -c $WORK/outer.tzst | tar -xf - -P -C '$CACHE_PATH'" ;;
esac
