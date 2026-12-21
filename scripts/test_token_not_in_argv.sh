#!/usr/bin/env bash
# test_token_not_in_argv.sh [script] — the HA token never reaches curl's argv or environment (Flow 7c094198).
# A process's argv is world-readable (/proc/<pid>/cmdline, ps), so the bearer header goes to curl as a config
# line on stdin (-K -). Offline: the helper runs against a fake curl on PATH, then real curl against a loopback
# listener with no proxy and no curlrc; nothing reaches HA. Run: bash scripts/test_token_not_in_argv.sh
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
S="${1:-$here/enroll-camera.sh}"
FUNCS="ha"
call() { local TOKEN="$1" HA_TOKEN="$1" HA_URL="$2"; ha POST /api/config/core/check_config '{"a":1}'; }   # $1 token, $2 base URL; locals, so nothing is exported to curl
EXPECT_PATH=/api/config/core/check_config
EXPECT_STDIN_LINE="header = \"Authorization: Bearer tok-7c094198-SENTINEL\""
EXPECT_AUTH="Bearer tok-7c094198-SENTINEL"
EXPECT_BODY='{"a":1}'

# ---- generic part (same in every repo of Flow 7c094198) ----
fail=0
ok() { echo "PASS $1"; }; bad() { echo "FAIL $1"; fail=1; }
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
sentinel="tok-7c094198-SENTINEL"

# 1. Static: no code line expands a variable into a Bearer header or a -u user:password (comments are not argv).
pat='Bearer \$|Bearer "\$|-u "?[A-Za-z0-9_.-]*:\$'
ctl='curl -H "Authorization: Bearer $TOKEN" x'   # argv-secret-ok: the scan's planted control, never run
[ "$(printf '%s\n' "$ctl" | grep -cE "$pat")" = 1 ] \
  && ok "static: the pattern sees a planted argv header (control)" || bad "static: control not seen"
for f in $S; do
  hits=$(grep -nE "$pat" "$f" | grep -vE '^[0-9]+:[[:space:]]*#' || true)
  [ -z "$hits" ] && ok "static: no token expansion in argv ($(basename "$f"))" \
    || bad "static: token in argv in $(basename "$f") at line(s) $(cut -d: -f1 <<<"$hits" | tr '\n' ' ')"
done

# 2. Behaviour: the real helper(s) against a fake curl that records argv and stdin.
mkdir "$work/bin"
cat > "$work/bin/curl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$CURL_LOG.argv"
env > "$CURL_LOG.env"
cat > "$CURL_LOG.stdin"
exit "${FAKE_CURL_RC:-0}"
EOF
chmod +x "$work/bin/curl"
funcs=""
for fn in $FUNCS; do
  # A function ends at a line that is "}" alone or ends in "; }" (one-liners, "cmd; }" closers).
  body=$(awk -v fn="$fn" '$0 ~ "^" fn "\\(\\) *\\{" { on = 1 } on { print } on && ($0 ~ /^}/ || $0 ~ /; *}[[:space:]]*$/) { on = 0 }' $S)
  [ -n "$body" ] && funcs+="$body"$'\n' || bad "function $fn() not found"
done
( eval "$funcs"; PATH="$work/bin:$PATH" CURL_LOG="$work/c" call "$sentinel" "http://127.0.0.1:9" </dev/null ) >/dev/null 2>&1 || true
if [ ! -s "$work/c.argv" ]; then
  bad "behaviour: the fake curl never ran"
else
  grep -qF "$EXPECT_PATH" "$work/c.argv" && ok "behaviour: curl ran with the path (control)" || bad "behaviour: path missing from argv"
  grep -qF "$sentinel" "$work/c.argv" && bad "behaviour: the token is in curl's argv" || ok "behaviour: token absent from argv"
  grep -qF "$sentinel" "$work/c.env" && bad "behaviour: the token is in curl's environment" || ok "behaviour: token absent from curl's environment"
  grep -qxF "$EXPECT_STDIN_LINE" "$work/c.stdin" 2>/dev/null \
    && ok "behaviour: the credential arrives on stdin" || bad "behaviour: no credential line on stdin"
  grep -qx -- '-K' "$work/c.argv" && ok "behaviour: curl reads its config from -K -" || bad "behaviour: no -K in argv"
  if [ -n "${EXPECT_BODY:-}" ]; then
    grep -qxF -- "$EXPECT_BODY" "$work/c.argv" && ok "behaviour: the body still goes in argv" || bad "behaviour: body lost"
  fi
fi

# 2b. A curl failure still fails the helper, and a token that is not JWT-shaped is refused before curl runs:
#     the config line is only safe for base64url and dots (no quote, backslash or newline).
rc=0; ( set +e; eval "$funcs"; PATH="$work/bin:$PATH" CURL_LOG="$work/f" FAKE_CURL_RC=22 call "$sentinel" "http://127.0.0.1:9" </dev/null ) >/dev/null 2>&1 || rc=$?
[ "$rc" -ne 0 ] && ok "behaviour: a curl failure fails the helper (rc=$rc)" || bad "behaviour: a curl failure was swallowed"
( eval "$funcs"; PATH="$work/bin:$PATH" CURL_LOG="$work/q" call 'abc"
url = "http://evil' "http://127.0.0.1:9" </dev/null ) >/dev/null 2>&1; rc=$?
[ "$rc" -ne 0 ] && [ ! -e "$work/q.argv" ] && ok "behaviour: a token with a quote/newline is refused, curl never runs" \
  || bad "behaviour: an unsafe token reached curl (rc=$rc)"

# 3. Real curl: the credential from the stdin config reaches a loopback listener (nothing leaves the host).
cat > "$work/srv.py" <<'EOF'
import http.server, sys
out = sys.argv[1]
class H(http.server.BaseHTTPRequestHandler):
    def _any(self):
        n = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(n).decode()
        with open(out, "w") as f:
            f.write(f"{self.headers.get('Authorization')}\n{body}\n")
        self.send_response(200); self.send_header("Content-Type", "application/json"); self.end_headers()
        self.wfile.write(b'{"result":"valid","message":"API running."}')
    do_GET = do_POST = _any
    def log_message(self, *a): pass
s = http.server.HTTPServer(("127.0.0.1", 0), H)
s.timeout = 8
print(s.server_address[1], flush=True)
s.handle_request()
EOF
if command -v curl >/dev/null && command -v python3 >/dev/null; then
  coproc SRV { python3 -B "$work/srv.py" "$work/seen"; }
  srv_pid=$SRV_PID
  port=""; read -r -t 5 port <&"${SRV[0]}" || true
  [ -n "$port" ] || bad "real curl: the loopback listener did not start"
  # Loopback only: no proxy whatever the environment says (ha's no_live_hosts.sh sets a dead one), and no
  # curlrc (HOME/CURL_HOME/XDG_CONFIG_HOME point at the empty work dir), so nothing else shapes the request.
  real=$( eval "$funcs"; unset http_proxy HTTP_PROXY https_proxy HTTPS_PROXY all_proxy ALL_PROXY
          export NO_PROXY='*' no_proxy='*' HOME="$work" CURL_HOME="$work" XDG_CONFIG_HOME="$work"
          call "$sentinel" "http://127.0.0.1:${port:-9}" 2>&1 ) || true
  wait "$srv_pid" 2>/dev/null
  [ "$(sed -n 1p "$work/seen" 2>/dev/null)" = "$EXPECT_AUTH" ] \
    && { [ -z "${EXPECT_BODY:-}" ] || [ "$(sed -n 2p "$work/seen")" = "$EXPECT_BODY" ]; } \
    && grep -qE 'valid|API running' <<<"$real" \
    && ok "real curl: the credential (and body) arrive, the reply comes back" || bad "real curl: credential/body/reply wrong"
else
  bad "real curl: curl or python3 missing"
fi
# 4. ha() has a second, bodyless branch (GET): the same two facts there.
( eval "$funcs"; HA_TOKEN="$sentinel"; HA_URL="http://127.0.0.1:9"
  PATH="$work/bin:$PATH" CURL_LOG="$work/g" ha GET /api/states </dev/null ) >/dev/null 2>&1 || true
grep -qF /api/states "$work/g.argv" 2>/dev/null && ! grep -qF "$sentinel" "$work/g.argv" \
  && grep -qxF "$EXPECT_STDIN_LINE" "$work/g.stdin" && grep -qx -- '-K' "$work/g.argv" \
  && ok "behaviour: the GET branch also sends the token on stdin only" || bad "behaviour: the GET branch leaks or loses the token"
exit $fail
