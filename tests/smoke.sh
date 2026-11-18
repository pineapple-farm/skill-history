#!/bin/bash
# Smoke tests for skill-history.com
# Run: npm test  (or: bash tests/smoke.sh)

PASS=0
FAIL=0
BASE="${BASE_URL:-https://skill-history.com}"

check() {
  local name="$1"
  local result="$2"
  if [ "$result" = "true" ]; then
    echo "✅ $name"
    PASS=$((PASS+1))
  else
    echo "❌ $name"
    FAIL=$((FAIL+1))
  fi
}

echo "Testing $BASE"
echo

status=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/")
check "Homepage returns 200" "$([ "$status" = "200" ] && echo true)"

status=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/gavinlinasd/self-preserve")
check "Skill page returns 200" "$([ "$status" = "200" ] && echo true)"

status=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/faq")
check "FAQ page returns 200" "$([ "$status" = "200" ] && echo true)"

status=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/nonexistent/fakeskill")
check "404 for unknown skill" "$([ "$status" = "404" ] && echo true)"

ct=$(curl -s -o /dev/null -w "%{content_type}" "$BASE/chart/gavinlinasd/self-preserve.svg")
check "Chart SVG content type" "$(echo "$ct" | grep -q 'image/svg+xml' && echo true)"

ct=$(curl -s -o /dev/null -w "%{content_type}" "$BASE/badge/gavinlinasd/self-preserve.svg")
check "Badge SVG content type" "$(echo "$ct" | grep -q 'image/svg+xml' && echo true)"

# Rendered in-Worker by resvg (src/og-png.ts). A redirect here means the
# render threw and fell back to the static image.
ct=$(curl -s -o /dev/null -w "%{http_code} %{content_type}" "$BASE/og/gavinlinasd/self-preserve.png")
check "OG PNG renders (200 image/png)" "$([ "$ct" = "200 image/png" ] && echo true)"

status=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/api/search?q=$(printf '%%25_%.0s' {1..80})")
check "Search tolerates wildcard-heavy query" "$([ "$status" = "200" ] && echo true)"

status=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/robots.txt")
check "robots.txt returns 200" "$([ "$status" = "200" ] && echo true)"

robots=$(curl -s "$BASE/robots.txt")
check "robots.txt blocks AhrefsBot + SemrushBot, allows others" "$(echo "$robots" | python3 -c '
import sys
from urllib.robotparser import RobotFileParser
rp = RobotFileParser(); rp.parse(sys.stdin.read().splitlines())
u = "https://skill-history.com/gavinlinasd/self-preserve"
ok = not rp.can_fetch("AhrefsBot", u) and not rp.can_fetch("SemrushBot", u) and rp.can_fetch("Googlebot", u) and rp.can_fetch("ClaudeBot", u)
print("true" if ok else "false")')"

status=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/sitemap.xml")
check "sitemap.xml returns 200" "$([ "$status" = "200" ] && echo true)"

# Edge cache: a second fetch of the same URL should be served from the Cache
# API without touching D1 (the middleware stamps X-Cache on stored responses).
curl -s -o /dev/null "$BASE/faq" >/dev/null
xcache=$(curl -s -D - -o /dev/null "$BASE/chart/gavinlinasd/self-preserve.svg" >/dev/null; curl -s -D - -o /dev/null "$BASE/chart/gavinlinasd/self-preserve.svg" | tr -d '\r' | grep -i '^x-cache:' | awk '{print tolower($2)}')
check "Edge cache serves repeat chart request" "$([ "$xcache" = "hit" ] && echo true)"

body=$(curl -s "$BASE/llms.txt")
check "llms.txt mentions MCP" "$(echo "$body" | grep -q 'MCP' && echo true)"

body=$(curl -s "$BASE/api/openapi.json")
check "OpenAPI spec valid" "$(echo "$body" | python3 -c 'import sys,json; d=json.load(sys.stdin); print("true" if d.get("openapi","").startswith("3.") else "false")' 2>/dev/null)"

body=$(curl -s -H "Accept: application/json" "$BASE/gavinlinasd/self-preserve")
check "JSON API returns skill data" "$(echo "$body" | python3 -c 'import sys,json; d=json.load(sys.stdin); print("true" if "skill" in d and "snapshots" in d else "false")' 2>/dev/null)"

body=$(curl -s "$BASE/api/search?q=self-preserve")
check "Search returns results" "$(echo "$body" | python3 -c 'import sys,json; d=json.load(sys.stdin); print("true" if len(d.get("results",[])) > 0 else "false")' 2>/dev/null)"

body=$(curl -s "$BASE/api/search?q=a")
check "Search rejects 1 char" "$(echo "$body" | python3 -c 'import sys,json; d=json.load(sys.stdin); print("true" if len(d.get("results",[])) == 0 else "false")' 2>/dev/null)"

body=$(curl -s "$BASE/api/search?q=gavinlinasd")
check "Search by handle" "$(echo "$body" | python3 -c 'import sys,json; d=json.load(sys.stdin); print("true" if any(r["handle"]=="gavinlinasd" for r in d.get("results",[])) else "false")' 2>/dev/null)"

# Stateless server: GET (SSE stream) must be refused, not left to hang.
status=$(curl -s -o /dev/null --max-time 10 -w "%{http_code}" "$BASE/mcp")
check "MCP GET returns 405" "$([ "$status" = "405" ] && echo true)"

body=$(curl -s -X POST "$BASE/mcp" \
  -H "Content-Type: application/json" \
  -H "Accept: application/json, text/event-stream" \
  -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"smoke-test","version":"1.0"}}}')
check "MCP initialize" "$(echo "$body" | grep -q 'skill-history' && echo true)"

body=$(curl -s -X POST "$BASE/mcp" \
  -H "Content-Type: application/json" \
  -H "Accept: application/json, text/event-stream" \
  -d '{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}')
check "MCP lists tools" "$(echo "$body" | grep -q 'get_skill_downloads' && echo "$body" | grep -q 'search_skills' && echo true)"

body=$(curl -s -X POST "$BASE/mcp" \
  -H "Content-Type: application/json" \
  -H "Accept: application/json, text/event-stream" \
  -d '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"get_skill_downloads","arguments":{"handle":"gavinlinasd","slug":"self-preserve"}}}')
check "MCP get_skill_downloads" "$(echo "$body" | grep -q 'Self Preserve' && echo true)"

body=$(curl -s -X POST "$BASE/mcp" \
  -H "Content-Type: application/json" \
  -H "Accept: application/json, text/event-stream" \
  -d '{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"search_skills","arguments":{"query":"browser","limit":3}}}')
check "MCP search_skills" "$(echo "$body" | grep -q 'browser' && echo true)"

# Blog
status=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/blog")
check "Blog index returns 200" "$([ "$status" = "200" ] && echo true)"

body=$(curl -s "$BASE/blog")
check "Blog index lists posts" "$(echo "$body" | grep -q 'trending-openclaw-skills-week-of-' && echo true)"

# Use a known good week (week of 2026-04-20 — first complete week of data)
status=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/blog/trending-openclaw-skills-week-of-2026-04-20")
check "Blog weekly post returns 200" "$([ "$status" = "200" ] && echo true)"

body=$(curl -s "$BASE/blog/trending-openclaw-skills-week-of-2026-04-20")
check "Blog weekly post has trending content" "$(echo "$body" | grep -q 'Fastest Growing\|Hot New Skills' && echo true)"

# Bad slug → 404
status=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/blog/not-a-real-post")
check "Blog 404 for bad slug" "$([ "$status" = "404" ] && echo true)"

# Sitemap mentions blog URLs
body=$(curl -s "$BASE/sitemap.xml")
check "Sitemap includes blog URLs" "$(echo "$body" | grep -q '/blog' && echo true)"

# Branded X campaign short link → 302 redirect to /blog with UTM
status=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/x/weekly-trends")
check "X weekly-trends link redirects (302)" "$([ "$status" = "302" ] && echo true)"

loc=$(curl -s -o /dev/null -w "%{redirect_url}" "$BASE/x/weekly-trends")
check "X weekly-trends redirect embeds UTM" "$(echo "$loc" | grep -q '/blog?utm_source=x&utm_medium=social&utm_campaign=weekly-trends' && echo true)"

# ── Agent / MCP discovery manifests ──
for path in \
  "/.well-known/mcp.json" \
  "/.well-known/agent-card.json" \
  "/agent-card.json" \
  "/agents/agent-card.json" \
  "/mcp/agent-card.json" \
  "/v1/agent.json" \
  "/a2a.json"; do
  status=$(curl -s -o /dev/null -w "%{http_code}" "$BASE$path")
  check "Discovery $path returns 200" "$([ "$status" = "200" ] && echo true)"

  ct=$(curl -s -o /dev/null -w "%{content_type}" "$BASE$path")
  check "Discovery $path is JSON" "$(echo "$ct" | grep -q 'application/json' && echo true)"

  acao=$(curl -s -D - -o /dev/null "$BASE$path" | grep -i 'access-control-allow-origin')
  check "Discovery $path has CORS" "$(echo "$acao" | grep -q '\*' && echo true)"

  body=$(curl -s "$BASE$path")
  check "Discovery $path is valid JSON" "$(echo "$body" | python3 -c 'import sys,json; json.load(sys.stdin); print("true")' 2>/dev/null)"
done

# MCP card points at the /mcp endpoint and lists the registered tools
body=$(curl -s "$BASE/.well-known/mcp.json")
check "MCP card transport points to /mcp" "$(echo "$body" | python3 -c 'import sys,json; d=json.load(sys.stdin); print("true" if d["transport"]["url"].endswith("/mcp") else "false")' 2>/dev/null)"
check "MCP card lists get_skill_downloads" "$(echo "$body" | python3 -c 'import sys,json; d=json.load(sys.stdin); print("true" if any(t["name"]=="get_skill_downloads" for t in d["tools"]) else "false")' 2>/dev/null)"

# Agent card exposes skills mirroring the MCP tools
body=$(curl -s "$BASE/.well-known/agent-card.json")
check "Agent card names skill-history" "$(echo "$body" | python3 -c 'import sys,json; d=json.load(sys.stdin); print("true" if d["name"]=="skill-history" else "false")' 2>/dev/null)"
check "Agent card lists search_skills skill" "$(echo "$body" | python3 -c 'import sys,json; d=json.load(sys.stdin); print("true" if any(s["id"]=="search_skills" for s in d["skills"]) else "false")' 2>/dev/null)"

echo
echo "Results: $PASS passed, $FAIL failed out of $((PASS+FAIL)) tests"
[ "$FAIL" -eq 0 ] && exit 0 || exit 1
