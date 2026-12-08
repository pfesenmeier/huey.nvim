# Demo recordings

Records the GIFs in the READMEs from a scripted Neovim session, so they can
be made again when the UI changes. They live on the
[`assets`](https://github.com/pfesenmeier/plex.nvim/tree/assets) branch, not
here, so installing the plugin doesn't download them; the READMEs link to
them there.

```sh
make deps                                         # mini.nvim, for the demo config
npm install --prefix scripts/demo @xterm/headless # and Playwright with Chromium
git worktree add ../plex-assets assets            # where the GIFs go
PLEX_DEMO_OUT=../plex-assets scripts/demo/record.sh   # or: ... record.sh explorer term
```

Then commit and push in `../plex-assets`. Without `$PLEX_DEMO_OUT` the GIFs
go to `$PLEX_DEMO_DIR-out`.

Needs Neovim 0.12, git, Python 3, Node, Playwright with Chromium, and ffmpeg.
Everything runs under `$PLEX_DEMO_DIR` (default `$TMPDIR/plex-demo`) with its
own `$HOME` and XDG folders, so your config and projects are untouched.

- `init.lua`: the demo config, as in the main README plus mini.tabline and
  mini.notify.
- `agent`: a stand-in agent. It prints a short transcript and reports its
  state through OSC 7501: blocked on permission for a prompt with "fix" or
  "bug", blocked on a question for "test", done for "docs" or "readme", and
  working otherwise.
- `seed.lua`: the workspaces and agents the explorer scenes start with.
- `scenes/*.py`: the keys each scene types, and when.
- `record.py`: runs nvim in a pty, types a scene, saves an asciicast.
- `render.js`: replays the asciicast through xterm.js, screenshots each frame
  and joins them into a GIF with ffmpeg.
