-- 'plex.internal.edits' on its own: matching a pane's lines to its rows, and
-- what the edits to each kind of pane mean. Pure, so it runs in the test
-- process with no child nvim. 'tests/test_explorer.lua' covers editing real
-- panes.
local helpers = dofile('tests/helpers.lua')

local edits = require('plex.internal.edits')
local eq = helpers.expect.equality
local new_set = MiniTest.new_set

local T = new_set()

--- Rows listing `texts`, each item named after its text
local rows_of = function(texts)
  return vim.tbl_map(function(t) return { text = t, item = { name = t } } end, texts)
end

--- Marks as a pane listing `n` rows has them before any edit: row i on line i
local fresh_marks = function(n)
  local out = {}
  for i = 1, n do
    out[i] = { i, i - 1 }
  end
  return out
end

--- What `edits.diff()` makes of `rows` read as `texts` under `marks`, as the
--- texts of the rows: each line's row (false for a new line), and the removed
local diff = function(rows, texts, marks)
  local lines, removed = edits.diff(rows, texts, marks)
  return {
    vim.tbl_map(function(l) return l.row and l.row.text or false end, lines),
    vim.tbl_map(function(r) return r.text end, removed),
  }
end

T['diff()'] = new_set()

T['diff()']['an untouched pane is every row, in place'] = function()
  local rows = rows_of({ 'a', 'b' })
  eq(diff(rows, { 'a', 'b' }, fresh_marks(2)), { { 'a', 'b' }, {} })
end

T['diff()']['a line keeps its row while it carries its mark, edited or not'] = function()
  local rows = rows_of({ 'a', 'b' })
  eq(diff(rows, { 'a', 'renamed' }, fresh_marks(2)), { { 'a', 'b' }, {} })
end

T['diff()']['a deleted line removes its row'] = function()
  local rows = rows_of({ 'a', 'b', 'c' })
  eq(diff(rows, { 'a', 'c' }, { { 1, 0 }, { 3, 1 }, { 2, 1, true } }), {
    { 'a', 'c' },
    { 'b' },
  })
end

T['diff()']['a deleted line put back elsewhere is its row again'] = function()
  -- `ddp` on a: its mark went with the delete, and the text came back
  local rows = rows_of({ 'a', 'b' })
  eq(diff(rows, { 'b', 'a' }, { { 2, 0 }, { 1, 0, true } }), { { 'b', 'a' }, {} })
end

T['diff()']['a new line is no row, and blank lines are ignored'] = function()
  local rows = rows_of({ 'a' })
  eq(
    diff(rows, { 'a', '', '  new  ' }, fresh_marks(1)),
    { { 'a', false, false }, {} }
  )
  local lines = edits.diff(rows, { 'a', '', '  new  ' }, fresh_marks(1))
  eq(lines[3].text, 'new')
end

T['projects()'] = new_set()

local plan_projects = function(texts, now, marks, current)
  local rows = rows_of(texts)
  local lines, removed = edits.diff(rows, now, marks)
  return edits.projects(lines, removed, { current = current, store = 'store.json' })
end

T['projects()']['removes deleted projects, but not the current one'] = function()
  local p = plan_projects(
    { 'a', 'b', 'c' },
    { 'b' },
    { { 2, 0 }, { 1, 0, true }, { 3, 0, true } },
    'c'
  )
  eq(p.remove, { 'a' })
  eq(p.changes, { { 'Remove project', 'a' } })
  eq(p.warnings, { "can't remove the current project; kept c" })
end

T['projects()']['ignores new and renamed lines, and says so'] = function()
  local p = plan_projects({ 'a' }, { 'x', 'new' }, fresh_marks(1))
  eq(p.remove, {})
  eq(p.warnings, {
    'adding projects is not supported, use :PlexProjectAdd; ignored new',
    'renaming projects is not supported, edit store.json; kept a',
  })
end

T['workspaces()'] = new_set()

local plan_workspaces = function(texts, now, marks, keep)
  local rows = rows_of(texts)
  local lines, removed = edits.diff(rows, now, marks)
  return edits.workspaces(lines, removed, { keep = keep or { default = true } })
end

T['workspaces()']['creates new lines and removes deleted ones'] = function()
  local p = plan_workspaces(
    { 'default', 'old' },
    { 'default', 'new', 'new' },
    { { 1, 0 }, { 2, 1, true } }
  )
  eq(p.remove, { 'old' })
  eq(p.create, { 'new' })
  eq(p.start, {})
  eq(p.changes, { { 'Delete workspace', 'old' }, { 'Create workspace', 'new' } })
end

T['workspaces()']['a renamed line removes the old and creates the new'] = function()
  local p = plan_workspaces(
    { 'default', 'old' },
    { 'default', 'new' },
    fresh_marks(2)
  )
  eq(p.remove, { 'old' })
  eq(p.create, { 'new' })
end

T['workspaces()']['name/prompt starts an agent, creating the workspace if new'] = function()
  local p = plan_workspaces(
    { 'default', 'feature' },
    { 'default', 'feature/ fix it ', 'login/a/b /c' },
    fresh_marks(2)
  )
  eq(p.remove, {})
  eq(p.create, { 'login' })
  eq(p.start, { { 'feature', 'fix it' }, { 'login', 'a/b /c' } })
  eq(p.changes, {
    { 'Create workspace', 'login' },
    { 'Start agent', 'fix it  (in feature)' },
    { 'Start agent', 'a/b /c  (in login)' },
  })
end

T['workspaces()']['a trailing / starts no agent'] = function()
  local p = plan_workspaces({ 'default' }, { 'default', 'login/' }, fresh_marks(1))
  eq(p.create, { 'login' })
  eq(p.start, {})
end

T['workspaces()']['keeps the workspaces it is told to, and says so'] = function()
  local p = plan_workspaces(
    { 'default', 'here', 'other' },
    {},
    {},
    { default = true, here = true }
  )
  eq(p.remove, { 'other' })
  eq(
    p.warnings,
    { "can't remove the default or current workspace; kept default, here" }
  )
end

T['agents()'] = new_set()

local agent_rows = function()
  return {
    { text = 'one', item = { text = 'one', server = { label = 'beta' } } },
    { text = 'two', item = { text = 'two', server = { label = 'beta/x' } } },
  }
end

T['agents()']['stops deleted agents and starts new lines in one workspace'] = function()
  local rows = agent_rows()
  local lines, removed = edits.diff(
    rows,
    { 'two', 'fix it', 'fix it' },
    { { 2, 0 }, { 1, 0, true } }
  )
  local p = edits.agents(lines, removed, { single = true })
  eq(p.remove, { rows[1].item })
  eq(p.start, { 'fix it' })
  eq(p.changes, { { 'Stop agent', 'one' }, { 'Start agent', 'fix it' } })
  eq(p.warnings, {})
end

T['agents()']['over several workspaces, names where and starts none'] = function()
  local rows = agent_rows()
  local lines, removed = edits.diff(
    rows,
    { 'two', 'new' },
    { { 2, 0 }, { 1, 0, true } }
  )
  local p = edits.agents(lines, removed, { single = false })
  eq(p.start, {})
  eq(p.changes, { { 'Stop agent', 'one  (in beta)' } })
  eq(
    p.warnings,
    { 'agents start in one workspace, open its agents with l; ignored new' }
  )
end

T['agents()']['an edited line keeps its agent'] = function()
  local lines, removed =
    edits.diff(agent_rows(), { 'renamed', 'two' }, fresh_marks(2))
  local p = edits.agents(lines, removed, { single = true })
  eq(p.changes, {})
end

return T
