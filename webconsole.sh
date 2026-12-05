#!/usr/bin/env bash
# Build / start / stop the WebConsole as the normal user (no sudo).
#   ./webconsole.sh build    frontend (vite) -> public/, backend -> bin/webconsole
#   ./webconsole.sh start|stop|status
source "$(dirname "$0")/lib.sh"
[ "$(id -u)" -ne 0 ] || die "run as the normal user, not root"
PIDF=$DEMO_DIR/run/webconsole.pid; LOGF=$DEMO_DIR/run/webconsole.log
mkdir -p "$DEMO_DIR/run"
running() { [ -f "$PIDF" ] && kill -0 "$(cat "$PIDF")" 2>/dev/null; }

case "${1:-status}" in
  build)
    b=$(git -C "$WEBCONSOLE_DIR" rev-parse --abbrev-ref HEAD)
    [ "$b" = "$WEBCONSOLE_BRANCH" ] || log "WARNING: building branch $b, expected $WEBCONSOLE_BRANCH (see README Versions)"
    (cd "$WEBCONSOLE_DIR/frontend" && npx vite build) >&2
    rm -rf "$WEBCONSOLE_DIR/public" && cp -R "$WEBCONSOLE_DIR/frontend/build" "$WEBCONSOLE_DIR/public"
    (cd "$WEBCONSOLE_DIR" && CGO_ENABLED=0 go build -o bin/webconsole ./server.go)
    log "built $WEBCONSOLE_DIR/bin/webconsole + public/ (branch $(git -C "$WEBCONSOLE_DIR" rev-parse --abbrev-ref HEAD) $(git -C "$WEBCONSOLE_DIR" rev-parse --short HEAD))" ;;
  start)
    running && { log "already running (pid $(cat "$PIDF"))"; exit 0; }
    (cd "$WEBCONSOLE_DIR" && exec setsid ./bin/webconsole -c "$WEBCONSOLE_CFG") >"$LOGF" 2>&1 </dev/null &
    echo $! >"$PIDF"
    wait_for "$WAIT_TIMEOUT" curl -sf -o /dev/null "$WEBCONSOLE_URL/" || die "WebConsole not answering at $WEBCONSOLE_URL; see $LOGF"
    log "WebConsole up at $WEBCONSOLE_URL (pid $(cat "$PIDF"), log $LOGF)" ;;
  stop)
    if running; then kill "$(cat "$PIDF")"; wait_for 10 sh -c "! kill -0 $(cat "$PIDF") 2>/dev/null"; log "stopped"; fi
    rm -f "$PIDF" ;;
  status) running && echo "running pid $(cat "$PIDF")" || echo "not running" ;;
  *) die "usage: $0 build|start|stop|status" ;;
esac
