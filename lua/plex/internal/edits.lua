-- What the edits to an explorer pane mean, as 'plex.explorer' applies them on
-- `=`. Pure: takes what the pane listed and what its lines read now, returns
-- what to do, and touches no buffer, window, server or disk. Internal: no
-- setup, no global, no docs of its own.
--
-- A row is `{ text = <line as listed>, item = <project, workspace or agent> }`.
-- `Edits.diff()` matches a pane's lines to its rows; `Edits.projects()`,
-- `Edits.workspaces()` and `Edits.agents()` turn that into a plan:
--   {
--     changes  = { { 'Delete workspace', 'feature' }, ... }, -- for the prompt
--     warnings = { "can't remove ...", ... },                 -- edits that are ignored
--     ...                                                     -- what to do, per pane
--   }
local Edits = {}
local H = {}

---@alias plex.Row { text: string, item: table }
---@alias plex.Line { row: plex.Row?, text: string }

--- Matches the lines of a pane to the `rows` it listed. `texts` are its
--- lines now, `marks` the row marks on them as `{ id, lnum, invalid }`, where
--- `id` is the row's place in `rows` and `lnum` counts from 0. A line is its
--- row's while it carries the row's valid mark, whatever its text now. A line
--- with no mark that reads as a row whose own line is gone is that row put
--- back, as `ddp` does: a deleted line takes its mark with it.
---
--- Returns, by line, the row each is (nil for a new one) and its trimmed text,
--- and the rows no line is, which were deleted. A blank line is no row.
---@param rows plex.Row[]
---@param texts string[]
---@param marks { [1]: integer, [2]: integer, [3]: boolean? }[]
---@return plex.Line[] lines
---@return plex.Row[] removed
Edits.diff = function(rows, texts, marks)
  local out, claimed = {}, {}
  for i, text in ipairs(texts) do
    out[i] = { text = vim.trim(text) }
  end
  for _, m in ipairs(marks) do
    local row, line = rows[m[1]], out[m[2] + 1]
    if row and line and not m[3] and line.text ~= '' then
      if not line.row and not claimed[row] then
        line.row, claimed[row] = row, true
      end
    end
  end
  for _, line in ipairs(out) do
    if not line.row and line.text ~= '' then
      for _, row in ipairs(rows) do
        if not claimed[row] and row.text == line.text then
          line.row, claimed[row] = row, true
          break
        end
      end
    end
  end
  local removed = vim.tbl_filter(function(r) return not claimed[r] end, rows)
  return out, removed
end

--- Plans the project pane: a deleted line removes its project. The current
--- project is where this nvim runs, so it is kept. New lines are not projects
--- to add; that takes a folder, which `:PlexProjectAdd` picks. A project whose
--- line was edited stays as it is: it is renamed in the store.
---@param lines plex.Line[]
---@param removed plex.Row[]
---@param ctx { current: string?, store: string }
---@return { changes: string[][], warnings: string[], remove: string[] }
Edits.projects = function(lines, removed, ctx)
  local warnings = {}
  local remove = vim.tbl_map(function(r) return r.item.name end, removed)
  if ctx.current and vim.tbl_contains(remove, ctx.current) then
    warnings[#warnings + 1] = "can't remove the current project; kept "
      .. ctx.current
    remove = vim.tbl_filter(function(n) return n ~= ctx.current end, remove)
  end
  local added = H.added(lines)
  if #added > 0 then
    warnings[#warnings + 1] = 'adding projects is not supported, use :PlexProjectAdd; ignored '
      .. table.concat(added, ', ')
  end
  local renamed = {}
  for _, line in ipairs(lines) do
    if line.row and line.row.text ~= line.text then
      renamed[#renamed + 1] = line.row.text
    end
  end
  if #renamed > 0 then
    warnings[#warnings + 1] = ('renaming projects is not supported, edit %s; kept %s'):format(
      ctx.store,
      table.concat(renamed, ', ')
    )
  end
  return {
    changes = vim.tbl_map(function(n) return { 'Remove project', n } end, remove),
    warnings = warnings,
    remove = remove,
  }
end

--- Plans a workspace pane: a deleted line removes its workspace, a new line
--- `name` creates one, and `name/prompt` (new, or a workspace's own line with
--- a prompt added) starts an agent in it, creating it first when needed. A
--- workspace's line renamed to another name removes it and creates the new
--- one. The workspaces `ctx.keep` names (the default and current ones) are
--- never removed.
---@param lines plex.Line[]
---@param removed plex.Row[]
---@param ctx { keep: table<string, true> }
---@return { changes: string[][], warnings: string[], remove: string[], create: string[], start: string[][] }
---   `start` holds `{ workspace, prompt }` pairs
Edits.workspaces = function(lines, removed, ctx)
  local names = {}
  for _, line in ipairs(lines) do
    if line.row then names[line.row.text] = true end
  end
  for _, r in ipairs(removed) do
    names[r.text] = true
  end

  local gone = vim.tbl_map(function(r) return r.text end, removed)
  local create, start = {}, {}
  for _, line in ipairs(lines) do
    if line.text ~= '' and (not line.row or line.row.text ~= line.text) then
      local name, prompt = H.split_workspace_line(line.text)
      -- renamed
      if line.row and name ~= line.row.text then gone[#gone + 1] = line.row.text end
      if not names[name] and not vim.tbl_contains(create, name) then
        create[#create + 1] = name
      end
      if prompt then start[#start + 1] = { name, prompt } end
    end
  end

  local warnings = {}
  local kept = vim.tbl_filter(function(n) return ctx.keep[n] end, gone)
  if #kept > 0 then
    warnings[1] = "can't remove the default or current workspace; kept "
      .. table.concat(kept, ', ')
  end
  local remove = vim.tbl_filter(function(n) return not ctx.keep[n] end, gone)

  local changes = {}
  for _, name in ipairs(remove) do
    changes[#changes + 1] = { 'Delete workspace', name }
  end
  for _, name in ipairs(create) do
    changes[#changes + 1] = { 'Create workspace', name }
  end
  for _, s in ipairs(start) do
    changes[#changes + 1] = { 'Start agent', ('%s  (in %s)'):format(s[2], s[1]) }
  end
  return {
    changes = changes,
    warnings = warnings,
    remove = remove,
    create = create,
    start = start,
  }
end

--- Plans an agent pane: a deleted line stops its agent, and a new line starts
--- one with the line as its prompt, in a pane of one workspace
--- (`ctx.single`). An agent's line that was edited keeps its agent: agents
--- can't be renamed.
---@param lines plex.Line[]
---@param removed plex.Row[]
---@param ctx { single: boolean }
---@return { changes: string[][], warnings: string[], remove: table[], start: string[] }
---   `remove` holds the agents (rows' items), `start` the prompts
Edits.agents = function(lines, removed, ctx)
  local warnings = {}
  local remove = vim.tbl_map(function(r) return r.item end, removed)
  local start = H.added(lines)
  if #start > 0 and not ctx.single then
    warnings[1] = 'agents start in one workspace, open its agents with l; ignored '
      .. table.concat(start, ', ')
    start = {}
  end

  local changes = {}
  for _, g in ipairs(remove) do
    local where = ctx.single and '' or ('  (in %s)'):format(g.server.label)
    changes[#changes + 1] = { 'Stop agent', g.text .. where }
  end
  for _, prompt in ipairs(start) do
    changes[#changes + 1] = { 'Start agent', prompt }
  end
  return { changes = changes, warnings = warnings, remove = remove, start = start }
end

-- Helpers --------------------------------------------------------------------

-- The new lines of a diff, without blanks and repeats
H.added = function(lines)
  local out = {}
  for _, line in ipairs(lines) do
    if not line.row and line.text ~= '' and not vim.tbl_contains(out, line.text) then
      out[#out + 1] = line.text
    end
  end
  return out
end

-- Splits a workspace line `name/prompt` into the workspace name and the
-- prompt, nil when there is none. Every later `/` is part of the prompt.
H.split_workspace_line = function(line)
  local name, prompt = line:match('^([^/]*)/(.*)$')
  if not name then return vim.trim(line), nil end
  prompt = vim.trim(prompt)
  return vim.trim(name), prompt ~= '' and prompt or nil
end

return Edits
