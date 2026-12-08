#!/usr/bin/env bash
# Records the README GIFs into $PLEX_DEMO_OUT. See scripts/demo/README.md.
# usage: scripts/demo/record.sh [scene ...]   (default: every scene)
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
export PLEX_REPO=$(cd "$here/../.." && pwd)
export D=${PLEX_DEMO_DIR:-${TMPDIR:-/tmp}/plex-demo}
out=$(mkdir -p "${PLEX_DEMO_OUT:-$D-out}" && cd "${PLEX_DEMO_OUT:-$D-out}" && pwd)
scenes=("$@"); [ ${#scenes[@]} -gt 0 ] || scenes=(explorer create term termlink)

# Everything nvim and git touch lives under $D, away from your own config
export PATH=$here:$PATH HOME=$D/home TERM=xterm-256color COLORTERM=truecolor
export XDG_CONFIG_HOME=$D/config XDG_DATA_HOME=$D/data XDG_STATE_HOME=$D/state
export XDG_RUNTIME_DIR=$D/run XDG_CACHE_HOME=$D/cache
export GIT_AUTHOR_NAME=demo GIT_AUTHOR_EMAIL=demo@example.com
export GIT_COMMITTER_NAME=demo GIT_COMMITTER_EMAIL=demo@example.com

# Fresh projects, workspaces and, unless $1 is "empty", agents to show
reset() {
  pkill -f "nvim --listen $D" 2>/dev/null || true; sleep 0.5
  rm -rf "$D"; mkdir -p "$XDG_CONFIG_HOME/nvim" "$XDG_RUNTIME_DIR" "$HOME/code"
  chmod 700 "$XDG_RUNTIME_DIR"; cp "$here/init.lua" "$XDG_CONFIG_HOME/nvim/"
  for p in webapp api docs-site; do
    mkdir -p "$HOME/code/$p/src/auth" "$HOME/code/$p/src/routes"
    (cd "$HOME/code/$p" && git init -q -b main
      printf '# %s\n' "$p" > README.md
      printf '{ "name": "%s", "private": true }\n' "$p" > package.json
      printf "import { login } from './routes/login'\n\nexport { login }\n" > src/index.ts
      printf "export function isExpired(token: string): boolean {\n  return Date.now() > Number(token.split('.')[1])\n}\n" > src/auth/session.ts
      printf "import { isExpired } from '../auth/session'\n\nexport function login(token: string) {\n  return !isExpired(token)\n}\n" > src/routes/login.ts
      git add -A && git commit -qm init)
    (cd "$HOME" && nvim --headless -c "lua PlexProjects.add('$HOME/code/$p')" -c qa)
  done
  [ "${1:-}" = empty ] || (cd "$HOME" && nvim --headless -c "luafile $here/seed.lua")
}

for s in "${scenes[@]}"; do
  case $s in term|termlink) reset empty ;; *) reset ;; esac
  (cd "$HOME/code/webapp" && python3 "$here/record.py" "$here/scenes/$s.py" "$D/$s.cast")
  node "$here/render.js" "$D/$s.cast" "$out/$s.gif" 10
  echo "wrote $out/$s.gif"
done
pkill -f "nvim --listen $D" 2>/dev/null || true
