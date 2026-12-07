#!/usr/bin/env bash
# Build free-ran-ue at exactly $FRU_COMMIT into $FRU_BIN (no sudo).
# The source comes from `git archive` of that commit, so local edits in $FRU_DIR (for example the
# config/*.yaml changes, or the nas.go edit that once produced a broken binary) never leak in.
#   ./build-fru.sh            build (keeps the previous binary as $FRU_BIN.prev)
#   ./build-fru.sh verify     check $FRU_BIN.commit against FRU_COMMIT and the binary's sha256
source "$(dirname "$0")/lib.sh"
[ "$(id -u)" -ne 0 ] || die "run as the normal user"
STAMP=$FRU_BIN.commit

verify() {
  [ -x "$FRU_BIN" ] && [ -f "$STAMP" ] || die "no $FRU_BIN or $STAMP; run ./build-fru.sh"
  read -r c sum < "$STAMP"
  full=$(git -C "$FRU_DIR" rev-parse --verify "$FRU_COMMIT^{commit}") || die "FRU_COMMIT $FRU_COMMIT not in $FRU_DIR"
  [ "$c" = "$full" ] || die "$FRU_BIN was built from $c, expected $full"
  [ "$(sha256sum "$FRU_BIN" | cut -d' ' -f1)" = "$sum" ] || die "$FRU_BIN changed since it was built"
  log "OK: $FRU_BIN = free-ran-ue $c"
}

case "${1:-build}" in
  verify) verify ;;
  build)
    [ -d "$FRU_DIR/.git" ] || die "$FRU_DIR missing: git clone https://github.com/free-ran-ue/free-ran-ue.git $FRU_DIR"
    full=$(git -C "$FRU_DIR" rev-parse --verify "$FRU_COMMIT^{commit}" 2>/dev/null) ||
      die "commit $FRU_COMMIT not in $FRU_DIR (git -C $FRU_DIR fetch origin)"
    src=$(mktemp -d); trap 'rm -rf "$src"' EXIT
    git -C "$FRU_DIR" archive "$full" | tar -x -C "$src"
    mkdir -p "$(dirname "$FRU_BIN")"
    log "building free-ran-ue $full with $(go version | cut -d' ' -f3)"
    (cd "$src" && go build -trimpath -o "$FRU_BIN.new" main.go) || die "go build failed"
    [ -f "$FRU_BIN" ] && mv -f "$FRU_BIN" "$FRU_BIN.prev"
    mv "$FRU_BIN.new" "$FRU_BIN"
    echo "$full $(sha256sum "$FRU_BIN" | cut -d' ' -f1)" > "$STAMP"
    verify ;;
  *) die "usage: $0 [build|verify]" ;;
esac
