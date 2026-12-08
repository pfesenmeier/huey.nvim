# plex.termlink

### Clickable OSC 8 links in terminal buffers

See more details in [Features](#features) and [Documentation](../doc/plex-termlink.txt).

---

⦿ This is a part of [plex](https://github.com/pfesenmeier/plex.nvim). See its
page for installation, dependencies and common design principles.

---

## Features

- Keeps the target of every OSC 8 hyperlink a program prints in a
  `:terminal` buffer, which nvim otherwise drops. Works for Claude Code,
  `rg --hyperlink-format`, `ls --hyperlink` and `eza --hyperlink`.
- Opens a link with a click or `gf` on it: files in the terminal's window
  (`<C-o>` goes back), at the line of a `#L12` / `#12` fragment; other URIs
  with `vim.ui.open()`.
- A click off a link behaves as usual, so clicking and selecting text are
  untouched.
- Sets `$FORCE_HYPERLINK` so programs that only link in terminals they
  recognise, Claude Code among them, link in nvim too.

Links come from the exact range each OSC 8 pair brackets, never from
guessing at screen text. Claude Code shows a shortened path but links the
absolute one, which scraping the screen could not recover.

![gf on a link that ls --hyperlink printed opens the file; <C-o> goes back](https://raw.githubusercontent.com/pfesenmeier/plex.nvim/assets/termlink.gif)

## Installation

Part of [plex](https://github.com/pfesenmeier/plex.nvim); install that. Needs no
other module.

## Setup

```lua
require('plex.termlink').setup()
```

Claude Code only links file paths in its verbose view: set
`"viewMode": "verbose"` in its `settings.json`, or run `claude --verbose`.

## Default config

```lua
{
  -- Opens the link under the mouse; any other click works as usual
  mouse_key = '<LeftMouse>',
  mouse_modes = { 't', 'n' },

  -- Opens the link under the cursor in Normal mode
  cursor_key = 'gf',

  -- Set $FORCE_HYPERLINK for programs this nvim starts
  force_hyperlink = true,

  -- Warn when `cursor_key` finds no link
  notify = true,

  -- Return to Terminal mode after a click off a link
  stay_in_terminal = true,
}
```
