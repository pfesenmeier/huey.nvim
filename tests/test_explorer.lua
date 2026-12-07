local helpers = dofile('tests/helpers.lua')

local child = helpers.new_child_neovim()
local eq = helpers.expect.equality
local new_set = MiniTest.new_set

local project_names = { 'alpha', 'beta', 'gamma' }

local temp_roots = {}
-- jj repos from `helpers.new_jj_repo()`, deleted after each case
local repos = {}

--- Loads the explorer in the child over a store listing `project_names`, with
--- `servers` and `status` stubbed (no sockets probed), `agents.list` finding
--- no agents, and `connect` recording its target as a label, e.g.
--- 'beta/feature'.
--- @param running table<string, boolean> which labels have a server that
---   answers (`_G.running` in the child); a project reports running when any
---   of its workspaces does
--- @param cwd string? project to chdir into first
--- @param paths table<string, string>? project name -> path, for projects that
---   must be somewhere other than a fresh empty folder
--- @return string root holding the store and the workspace dir
local setup = function(running, cwd, paths)
  local root = vim.fn.tempname()
  table.insert(temp_roots, root)
  local spec = {}
  for _, name in ipairs(project_names) do
    local path = (paths or {})[name] or (root .. '/' .. name)
    vim.fn.mkdir(path, 'p')
    spec[#spec + 1] = { name = name, path = path }
  end
  vim.fn.writefile({ vim.json.encode(spec) }, root .. '/projects.json')

  child.lua(
    [[
    local o
    o, _G.running = ...
    local projects = require('plex.projects')
    projects.setup(o)
    projects.status = function(name, ws)
      if _G.running[projects.label(name, ws)] then return 'running' end
      if not ws then
        for label in pairs(_G.running) do
          if vim.startswith(label, name .. '/') then return 'running' end
        end
      end
      return 'stopped'
    end
    -- the servers of `_G.running`, at made-up addresses, in project order
    projects.servers = function()
      local out = {}
      for _, p in ipairs(projects.list()) do
        local wss = {}
        for label, on in pairs(_G.running) do
          local name, ws = label:match('^([^/]+)/(.+)$')
          if on and (name or label) == p.name then wss[#wss + 1] = ws or 'default' end
        end
        table.sort(wss, function(a, b)
          if a == 'default' or b == 'default' then return a == 'default' and b ~= a end
          return a < b
        end)
        for _, ws in ipairs(wss) do
          local label = projects.label(p.name, ws)
          out[#out + 1] = { project = p.name, workspace = ws, addr = 'sock:' .. label, label = label }
        end
      end
      return out
    end
    -- which of `servers` answer: those at made-up addresses
    _G.answering = function(servers)
      local out = {}
      for _, s in ipairs(servers or projects.servers()) do
        if s.addr:match('^sock:') then out[s.addr] = true end
      end
      return out
    end
    require('plex.agents').list = function(on_done, servers)
      local answered = _G.answering(servers)
      if not on_done then return {}, answered end
      vim.schedule(function() on_done({}, answered) end)
    end
    _G.connected = {}
    projects.connect = function(name, ws)
      table.insert(_G.connected, projects.label(name, ws))
    end
    _G.explorer = require('plex.explorer')
  ]],
    {
      {
        store = root .. '/projects.json',
        server_dir = root .. '/servers',
        workspace_dir = root .. '/workspaces',
      },
      running or {},
    }
  )
  if cwd then child.fn.chdir((paths or {})[cwd] or (root .. '/' .. cwd)) end
  return root
end

local open = function() child.lua('_G.explorer.open()') end
local is_float = function() return child.api.nvim_win_get_config(0).relative ~= '' end
local cursor_line = function() return child.api.nvim_win_get_cursor(0)[1] end

--- Presses `keys`, then lets `vim.schedule` callbacks run.
local press = function(keys)
  child.type_keys(keys)
  child.poke_eventloop()
end

local T = new_set({
  hooks = {
    pre_case = child.setup,
    post_case = function()
      for _, root in ipairs(temp_roots) do
        vim.fn.delete(root, 'rf')
      end
      for _, repo in ipairs(repos) do
        vim.fn.delete(repo, 'rf')
      end
      temp_roots, repos = {}, {}
    end,
    post_once = child.stop,
  },
})

T['open()'] = new_set()

T['open()']['lists projects in a focused float'] = function()
  setup({})
  open()
  eq(is_float(), true)
  eq(child.get_lines(), project_names)
  eq(child.bo.modifiable, true)
end

T['open()']['starts on the current project'] = function()
  setup({}, 'gamma')
  open()
  eq(cursor_line(), 3)
end

T['open()']['starts on the first project outside any project'] = function()
  setup({})
  open()
  eq(cursor_line(), 1)
end

--- Glyph ahead of each line of the current pane. Marks hidden with their
--- deleted line are skipped.
local glyphs = function()
  return child.lua_get([[vim.tbl_map(function(m)
    return m[4].virt_text[1][1]
  end, vim.tbl_filter(function(m)
    return m[4].virt_text_pos == 'inline' and not m[4].invalid
  end, vim.api.nvim_buf_get_extmarks(0, -1, 0, -1, { details = true })))]])
end

--- Text of every end-of-line detail in the current pane, in line order,
--- without the padding that lines it up. Marks hidden with their deleted line
--- are skipped.
local details = function()
  return child.lua_get([[vim.tbl_map(function(m)
    local text = table.concat(vim.tbl_map(function(c) return c[1] end, m[4].virt_text))
    return { m[2], vim.trim(text) }
  end, vim.tbl_filter(function(m)
    return m[4].virt_text_pos == 'eol' and not m[4].invalid
  end, vim.api.nvim_buf_get_extmarks(0, -1, 0, -1, { details = true })))]])
end

--- Screen column where `texts[i]` starts on line i of the current pane, as
--- drawn, relative to the pane's left edge. Nil for a line it is not on.
--- @param texts table<integer, string>
--- @return table<integer, integer>
local screen_cols = function(texts)
  local pos = child.api.nvim_win_get_position(0)
  local rows = child.get_screenshot().text
  local cols = {}
  for i, text in pairs(texts) do
    local cells, chars = rows[pos[1] + i], vim.fn.split(text, '\\zs')
    for c = 1, #cells - #chars + 1 do
      local found = true
      for j, ch in ipairs(chars) do
        if cells[c + j - 1] ~= ch then found = false end
      end
      if found then
        cols[i] = c - 1 - pos[2]
        break
      end
    end
  end
  return cols
end

T['open()']['marks projects with a server but no agents idle'] = function()
  setup({ beta = true })
  open()
  eq(glyphs(), { '  ', '· ', '  ' })
end

T['open()']['marks a project idle when only a workspace server is running'] = function()
  setup({ ['gamma/feature'] = true })
  open()
  eq(glyphs(), { '  ', '  ', '· ' })
end

T['open()']['focuses the pane when already open'] = function()
  setup({})
  open()
  local win = child.api.nvim_get_current_win()
  open()
  eq(#child.api.nvim_list_wins(), 2)
  eq(child.api.nvim_get_current_win(), win)
end

T['keys'] = new_set()

T['keys']['<CR> connects to the project under the cursor'] = function()
  setup({})
  open()
  press('j<CR>')
  eq(child.lua_get('_G.connected'), { 'beta' })
  eq(is_float(), false)
end

T['keys']['l on a project in no repo stays put'] = function()
  setup({})
  open()
  local win = child.api.nvim_get_current_win()
  press('l')
  eq(child.api.nvim_get_current_win(), win)
  eq(#child.api.nvim_list_wins(), 2)
  eq(child.lua_get('_G.connected'), {})
end

T['keys']['<CR> on the current project only closes'] = function()
  setup({}, 'beta')
  open()
  press('<CR>')
  eq(child.lua_get('_G.connected'), {})
  eq(is_float(), false)
end

T['keys']['q and <Esc> close'] = function()
  setup({})
  open()
  press('q')
  eq(is_float(), false)
  open()
  press('<Esc>')
  eq(is_float(), false)
  eq(child.lua_get('_G.connected'), {})
end

T['keys']['leaving the pane closes it'] = function()
  setup({})
  open()
  child.cmd('wincmd p')
  child.poke_eventloop()
  eq(#child.api.nvim_list_wins(), 1)
end

T['projects'] = new_set()

--- Like `setup()`, with confirm prompts answering `answer` (1 is yes) and
--- recording their message in `_G.prompts`, and notifications recorded in
--- `_G.notes`.
--- @param answer integer?
--- @return string root
local setup_prompts = function(answer)
  local root = setup({})
  child.lua(
    [[
    local answer = ...
    _G.prompts, _G.notes = {}, {}
    vim.notify = function(msg) table.insert(_G.notes, msg) end
    vim.fn.confirm = function(msg)
      table.insert(_G.prompts, msg)
      return answer
    end
  ]],
    { answer or 1 }
  )
  return root
end

--- Project names in the store at `root`.
local stored_names = function(root)
  local list =
    vim.json.decode(table.concat(vim.fn.readfile(root .. '/projects.json'), '\n'))
  return vim.tbl_map(function(p) return p.name end, list)
end

T['projects']['= removes a project from the list, not from disk'] = function()
  local root = setup_prompts()
  open()
  press('jdd=')
  eq(stored_names(root), { 'alpha', 'gamma' })
  eq(child.get_lines(), { 'alpha', 'gamma' })
  eq(vim.fn.isdirectory(root .. '/beta'), 1)
  eq(
    child.lua_get('_G.prompts[1]'):find('Remove project │ beta', 1, true) ~= nil,
    true
  )
end

T['projects']['a deleted line takes its marks with it'] = function()
  setup({ beta = true })
  open()
  press('jdd')
  eq(child.get_lines(), { 'alpha', 'gamma' })
  eq(glyphs(), { '  ', '  ' })
  eq(#details(), 2)
end

T['projects']['= keeps a project whose line was edited'] = function()
  local root = setup_prompts()
  open()
  press('jAx<Esc>=')
  eq(stored_names(root), project_names)
  eq(child.lua_get('#_G.prompts'), 0)
  eq(
    child.lua_get('_G.notes[1]'):find('renaming projects is not supported', 1, true)
      ~= nil,
    true
  )
end

T['projects']['= keeps a project whose line was moved'] = function()
  local root = setup_prompts()
  open()
  press('ddp=')
  eq(stored_names(root), project_names)
  eq(child.lua_get('#_G.prompts'), 0)
end

T['projects']['= keeps the current project'] = function()
  local root = setup_prompts()
  child.fn.chdir(root .. '/beta')
  open()
  press('dd=')
  eq(stored_names(root), project_names)
  eq(child.lua_get('#_G.prompts'), 0)
  eq(
    child.lua_get('_G.notes'),
    { "explorer: can't remove the current project; kept beta" }
  )
end

T['projects']['= removes nothing when declined'] = function()
  local root = setup_prompts(2)
  open()
  press('jdd=')
  eq(stored_names(root), project_names)
  -- the edit stays, to fix or confirm again
  eq(child.get_lines(), { 'alpha', 'gamma' })
end

T['projects']['= ignores a new line'] = function()
  local root = setup_prompts()
  open()
  press('onew<Esc>=')
  eq(stored_names(root), project_names)
  eq(child.lua_get('#_G.prompts'), 0)
  eq(child.get_lines(), project_names)
  eq(child.lua_get('_G.notes'), {
    'explorer: adding projects is not supported, use :PlexProjectAdd; ignored new',
  })
end

T['projects']['<CR> on an edited line does nothing'] = function()
  setup({})
  open()
  press('ccbet<Esc><CR>')
  eq(child.lua_get('_G.connected'), {})
  eq(is_float(), true)
end

T['workspaces'] = new_set()

--- Like `setup()`, with project `beta` at a fresh jj repo. Confirm prompts
--- answer `answer` (1 is yes) and record their message in `_G.prompts`;
--- notifications are recorded in `_G.notes` rather than shown.
--- @param answer integer?
--- @param running table<string, boolean>? as for `setup()`
--- @param more string[]? other projects to put at fresh jj repos too
--- @return string root, string repo, table<string, string> paths jj repo of each project
local setup_jj = function(answer, running, more)
  helpers.skip_if_no_jj()
  local repo = helpers.new_jj_repo({ ['a.txt'] = { 'a' } })
  table.insert(repos, repo)
  local paths = { beta = repo }
  for _, name in ipairs(more or {}) do
    paths[name] = helpers.new_jj_repo({ ['a.txt'] = { 'a' } })
    table.insert(repos, paths[name])
  end
  local root = setup(running or {}, nil, paths)
  child.lua(
    [[
    local answer = ...
    _G.prompts, _G.notes = {}, {}
    vim.notify = function(msg) table.insert(_G.notes, msg) end
    vim.fn.confirm = function(msg)
      table.insert(_G.prompts, msg)
      return answer
    end
  ]],
    { answer or 1 }
  )
  return root, repo, paths
end

--- Opens the workspace pane of `beta`.
local open_beta = function()
  open()
  press('jl')
end

--- Workspace names jj itself knows about in `repo`, sorted.
local jj_workspaces = function(repo)
  local out = helpers.jj(repo, 'workspace', 'list', '-T', 'name ++ "\\n"')
  local names = vim.split(vim.trim(out), '\n')
  table.sort(names)
  return names
end

T['workspaces']['l opens the default workspace right of the projects'] = function()
  setup_jj()
  -- room for both panes and their long temp paths
  child.o.columns = 400
  open()
  local left = child.api.nvim_win_get_config(0)
  press('jl')
  eq(is_float(), true)
  eq(#child.api.nvim_list_wins(), 3)
  eq(child.get_lines(), { 'default' })
  eq(child.bo.modifiable, true)
  eq(child.api.nvim_win_get_config(0).col, left.col + left.width + 2)
end

T['workspaces']['= creates a workspace for a new line'] = function()
  local root, repo = setup_jj()
  open_beta()
  press('ofeature<Esc>=')
  eq(jj_workspaces(repo), { 'default', 'feature' })
  local path = root .. '/workspaces/beta/feature'
  eq(vim.fn.filereadable(path .. '/a.txt'), 1)
  eq(child.get_lines(), { 'default', 'feature' })
  eq(
    child.lua_get('_G.prompts[1]'):find('Create workspace │ feature', 1, true)
      ~= nil,
    true
  )
end

T['workspaces']['a new line keeps the first line in view'] = function()
  setup_jj()
  open_beta()
  press('o')
  eq(child.fn.line('w0'), 1)
  eq(child.api.nvim_win_get_height(0), 2)
end

T['workspaces']['= creates nothing when declined'] = function()
  local _, repo = setup_jj(2)
  open_beta()
  press('ofeature<Esc>=')
  eq(jj_workspaces(repo), { 'default' })
  -- the edit stays, to fix or confirm again
  eq(child.get_lines(), { 'default', 'feature' })
end

T['workspaces']['= keeps the default workspace'] = function()
  local _, repo = setup_jj()
  open_beta()
  press('dd=')
  eq(jj_workspaces(repo), { 'default' })
  eq(child.get_lines(), { 'default' })
  eq(child.lua_get('#_G.prompts'), 0)
  eq(
    child.lua_get('_G.notes'),
    { "explorer: can't remove the default or current workspace; kept default" }
  )
end

T['workspaces']['= keeps the current workspace'] = function()
  local root, repo = setup_jj()
  vim.fn.mkdir(root .. '/workspaces/beta', 'p')
  helpers.jj(
    repo,
    'workspace',
    'add',
    '--name',
    'aaa',
    root .. '/workspaces/beta/aaa'
  )
  child.fn.chdir(root .. '/workspaces/beta/aaa')
  -- opens on beta, the current project
  open()
  press('ljdd=')
  eq(jj_workspaces(repo), { 'aaa', 'default' })
  eq(child.lua_get('#_G.prompts'), 0)
end

T['workspaces']['= deletes a workspace whose line was deleted'] = function()
  local root, repo = setup_jj()
  local path = root .. '/aaa'
  helpers.jj(repo, 'workspace', 'add', '--name', 'aaa', path)
  open_beta()
  press('jdd=')
  eq(jj_workspaces(repo), { 'default' })
  eq(vim.fn.isdirectory(path), 0)
  eq(child.get_lines(), { 'default' })
  eq(
    child.lua_get('_G.prompts[1]'):find('Delete workspace │ aaa', 1, true) ~= nil,
    true
  )
end

T['workspaces']['= deletes nothing when declined'] = function()
  local root, repo = setup_jj(2)
  helpers.jj(repo, 'workspace', 'add', '--name', 'aaa', root .. '/aaa')
  open_beta()
  press('jdd=')
  eq(jj_workspaces(repo), { 'aaa', 'default' })
  eq(vim.fn.isdirectory(root .. '/aaa'), 1)
end

T['workspaces']['= creates and deletes in one go'] = function()
  local root, repo = setup_jj()
  helpers.jj(repo, 'workspace', 'add', '--name', 'aaa', root .. '/aaa')
  open_beta()
  press('jccfeature<Esc>=')
  eq(jj_workspaces(repo), { 'default', 'feature' })
  local prompt = child.lua_get('_G.prompts[1]')
  eq(
    prompt:find('Delete workspace │ aaa\n  Create workspace │ feature', 1, true)
      ~= nil,
    true
  )
end

T['workspaces']['= rejects a name that is not a folder name'] = function()
  local _, repo = setup_jj()
  open_beta()
  press('o.hidden<Esc>=')
  eq(jj_workspaces(repo), { 'default' })
  eq(child.get_lines(), { 'default' })
  eq(child.lua_get('_G.notes'), {
    "projects: '.hidden' is not a valid workspace name: use a name with no '/' that doesn't start with '.' and isn't 'default'",
  })
end

T['workspaces']['lists other workspaces after the default one'] = function()
  local root, repo = setup_jj()
  helpers.jj(repo, 'workspace', 'add', '--name', 'aaa', root .. '/aaa')
  open_beta()
  eq(child.get_lines(), { 'default', 'aaa' })
end

T['workspaces']['marks workspaces with a server but no agents idle'] = function()
  local root, repo = setup_jj(1, { ['beta/aaa'] = true })
  helpers.jj(repo, 'workspace', 'add', '--name', 'aaa', root .. '/aaa')
  open_beta()
  eq(glyphs(), { '  ', '· ' })
end

T['workspaces']['<CR> connects to the server of the workspace under the cursor'] = function()
  local root, repo = setup_jj()
  helpers.jj(repo, 'workspace', 'add', '--name', 'aaa', root .. '/aaa')
  open_beta()
  press('j<CR>')
  eq(child.lua_get('_G.connected'), { 'beta/aaa' })
  eq(#child.api.nvim_list_wins(), 1)
end

T['workspaces']['<CR> on the default workspace connects to the project'] = function()
  setup_jj()
  open_beta()
  press('<CR>')
  eq(child.lua_get('_G.connected'), { 'beta' })
  eq(#child.api.nvim_list_wins(), 1)
end

T['workspaces']['<CR> on the current workspace only closes'] = function()
  local _, repo = setup_jj()
  child.fn.chdir(repo)
  open()
  press('l<CR>')
  eq(child.lua_get('_G.connected'), {})
  eq(#child.api.nvim_list_wins(), 1)
end

T['workspaces']['<CR> on an unsynced line does nothing'] = function()
  setup_jj()
  open_beta()
  press('ofeature<Esc><CR>')
  eq(child.lua_get('_G.connected'), {})
  eq(#child.api.nvim_list_wins(), 3)
end

T['workspaces']['h goes back to the projects'] = function()
  setup_jj()
  open_beta()
  press('h')
  eq(#child.api.nvim_list_wins(), 2)
  eq(child.api.nvim_buf_get_name(0), 'plex://projects')
  eq(cursor_line(), 2)
end

T['workspaces']['leaving for another window closes both panes'] = function()
  setup_jj()
  open_beta()
  child.cmd('wincmd t')
  child.poke_eventloop()
  eq(#child.api.nvim_list_wins(), 1)
end

T['agents'] = new_set()

local columns

--- Like `setup_jj()`, with the functions of 'plex.agents' stubbed over
--- `_G.agents`, a list of agents per server label. `list` goes through
--- the labels in sorted order. `add` appends one that shows its prompt
--- and records `{ label, prompt }` in `_G.added`; `open` records
--- `{ label, bufnr }` in `_G.opened`; `remove` drops one and records
--- `{ label, bufnr }` in `_G.removed`.
--- @param agents table<string, table[]>? initial agents per label
--- @param answer integer? confirm answer, 1 is yes
local setup_agents = function(agents, answer)
  local root, repo = setup_jj(answer)
  -- room for the long temp paths in the panes
  child.o.columns = 400
  child.lua(
    [[
    local projects = require('plex.projects')
    local agents = require('plex.agents')
    _G.agents, _G.added, _G.opened, _G.removed = ..., {}, {}, {}
    local server = function(label)
      local name, ws = label:match('^([^/]+)/(.+)$')
      return { project = name or label, workspace = ws or 'default', addr = 'sock:' .. label, label = label }
    end
    -- fixtures give the status fields flat, as they read best; agents nest them
    local status_keys = { 'state', 'kind', 'progress', 'msg', 'app', 'started', 'changed' }
    local rows = function(label)
      return vim.tbl_map(function(g)
        local row = { server = server(label), bufnr = g.bufnr, icon = g.icon, text = g.text, prompt = g.prompt }
        if g.state then
          row.status = {}
          for _, k in ipairs(status_keys) do row.status[k] = g[k] end
        end
        return row
      end, _G.agents[label] or {})
    end
    -- starts no server: the address names the workspace
    projects.ensure = function(name, ws) return 'sock:' .. projects.label(name, ws) end
    agents.list = function(on_done, servers)
      local labels = vim.tbl_keys(_G.agents)
      table.sort(labels)
      local out = {}
      for _, label in ipairs(labels) do
        vim.list_extend(out, rows(label))
      end
      local answered = _G.answering(servers)
      if not on_done then return out, answered end
      vim.schedule(function() on_done(out, answered) end)
    end
    agents.add = function(addr, prompt)
      local label = addr:gsub('^sock:', '')
      _G.agents[label] = _G.agents[label] or {}
      local buf = 100 + #_G.added
      table.insert(_G.agents[label], { bufnr = buf, icon = '·', state = 'idle', text = prompt, prompt = prompt })
      table.insert(_G.added, { label, prompt })
      return buf
    end
    agents.remove = function(g)
      local label = g.server.label
      _G.agents[label] = vim.tbl_filter(function(x) return x.bufnr ~= g.bufnr end, _G.agents[label])
      table.insert(_G.removed, { label, g.bufnr })
      return true
    end
    agents.open = function(g)
      table.insert(_G.opened, { g.server.label, g.bufnr })
    end
  ]],
    { agents or {} }
  )
  return root, repo
end

local working = {
  bufnr = 7,
  icon = '∿',
  state = 'working',
  text = 'Fixing the bug',
  prompt = 'fix the bug',
}
local idle = {
  bufnr = 9,
  icon = '·',
  state = 'idle',
  text = 'review the diff',
  prompt = 'review the diff',
}

--- Opens the agent pane of beta's default workspace.
local open_beta_agents = function()
  open_beta()
  press('l')
end

T['agents']['l opens the agents of the workspace'] = function()
  setup_agents({ beta = { working, idle } })
  open_beta()
  press('l')
  eq(child.api.nvim_buf_get_name(0), 'plex://agents/beta')
  eq(child.get_lines(), { 'Fixing the bug', 'review the diff' })
  eq(glyphs(), { '∿ ', '· ' })
  -- projects, workspaces, agents
  eq(#child.api.nvim_list_wins(), 4)
end

--- Text of the current pane's title. A float drops its title without a
--- border, so open the panes after `with_border()`.
local with_border = function() child.o.winborder = 'single' end
local title = function()
  return child.lua_get([[table.concat(vim.tbl_map(function(c)
    return c[1]
  end, vim.api.nvim_win_get_config(0).title))]])
end

T['agents']['titles the pane with the workspace it lists'] = function()
  setup_agents({ beta = { working } })
  with_border()
  open_beta_agents()
  eq(title(), ' Agents - beta/default ')
end

T['agents']['titles the pane of every workspace with the project'] = function()
  setup_agents({ beta = { working } })
  with_border()
  open_beta()
  press('<Tab>')
  eq(title(), ' Agents - beta/* ')
end

T['agents']['titles the pane of every project plainly'] = function()
  setup_agents({ beta = { working } })
  with_border()
  open()
  press('<Tab>')
  eq(title(), ' Agents ')
end

--- Chunks of the columns ahead of line `lnum` (0-based) of the current pane.
columns = function(lnum)
  return child.lua_get(
    [[vim.tbl_filter(function(m)
      return m[4].virt_text_pos == 'inline'
    end, vim.api.nvim_buf_get_extmarks(0, -1, { ..., 0 }, { ..., -1 }, { details = true }))[1][4].virt_text]],
    { lnum }
  )
end

T['agents']['shows the state of each agent and how long it has been in it'] = function()
  local now = os.time()
  setup_agents({
    beta = {
      vim.tbl_extend('force', working, {
        icon = '◑',
        state = 'working',
        progress = 40,
        changed = now - 90,
        started = now - 7200,
      }),
      vim.tbl_extend('force', idle, {
        icon = '⏸',
        state = 'blocked',
        kind = 'permission',
        msg = 'run\nrm?',
        changed = now,
        started = now,
      }),
      { bufnr = 12, icon = '·', text = 'just started', prompt = 'just started' },
    },
  })
  open_beta_agents()
  eq(columns(0), {
    { '◑ ', 'DiagnosticInfo' },
    { 'working 40%         ', 'DiagnosticInfo' },
    { ' 1m  2h  ', 'Comment' },
  })
  eq(columns(1)[2], { 'blocked(permission) ', 'DiagnosticWarn' })
  eq(columns(2), {
    { '· ', 'Comment' },
    { '                    ', 'Comment' },
    { '         ', 'Comment' },
  })
  -- why it is blocked comes after the line
  eq(details(), { { 0, 'fix the bug' }, { 1, 'run rm?' } })
end

T['agents']['keeps up with the agents while open'] = function()
  setup_agents({ beta = { working, idle } })
  open_beta_agents()
  press('j')
  child.lua([[
    table.insert(_G.agents.beta, 1, { bufnr = 20, icon = '∿', text = 'new one' })
    _G.agents.beta[3].icon = '●'
  ]])
  eq(child.wait_for([[vim.api.nvim_buf_line_count(0) == 3]]), true)
  eq(child.get_lines(), { 'new one', 'Fixing the bug', 'review the diff' })
  eq(glyphs(), { '∿ ', '∿ ', '● ' })
  -- still on the agent it was on
  eq(cursor_line(), 3)
  -- a re-list is not an edit to undo
  press('u')
  eq(child.get_lines(), { 'new one', 'Fixing the bug', 'review the diff' })
end

T['agents']['leaves unsynced edits alone'] = function()
  setup_agents({ beta = { working } })
  open_beta_agents()
  press('oadd tests<Esc>')
  child.lua([[_G.agents.beta[1].text = 'Changed']])
  vim.uv.sleep(1500)
  child.poke_eventloop()
  eq(child.get_lines(), { 'Fixing the bug', 'add tests' })
end

local wordy = {
  bufnr = 13,
  icon = '∿',
  text = ('a'):rep(60),
  prompt = ('b'):rep(40),
}

T['agents']['cuts long lines and prompts short'] = function()
  setup_agents({ beta = { wordy } })
  open_beta_agents()
  eq(child.get_lines(), { ('a'):rep(49) .. '…' })
  eq(details(), { { 0, ('b'):rep(29) .. '…' } })
end

T['agents']['a cut line still names its agent'] = function()
  setup_agents({ beta = { wordy, idle } })
  open_beta_agents()
  press('<CR>')
  eq(child.lua_get('_G.opened'), { { 'beta', 13 } })
end

T['agents']['= leaves an unchanged cut line alone and stops a deleted one'] = function()
  setup_agents({ beta = { idle, wordy } })
  open_beta_agents()
  press('=')
  eq(child.lua_get('#_G.prompts'), 0)
  press('jdd=')
  eq(child.lua_get('_G.added'), {})
  eq(child.lua_get('_G.removed'), { { 'beta', 13 } })
end

--- Config of every pane window, in the order the panes were opened.
local pane_configs = function()
  return child.lua_get([[(function()
    local wins = vim.tbl_filter(function(win)
      return vim.api.nvim_win_get_config(win).relative ~= ''
    end, vim.api.nvim_list_wins())
    -- window ids grow as windows open
    table.sort(wins)
    return vim.tbl_map(function(win)
      local c = vim.api.nvim_win_get_config(win)
      return { col = c.col, width = c.width, hide = c.hide }
    end, wins)
  end)()]])
end

T['agents']['hides the panes left of it however wide the screen'] = function()
  setup_agents({ beta = { working, idle } })
  child.o.columns = 400
  open_beta_agents()
  local projects, workspaces, agents = unpack(pane_configs())
  eq({ projects.hide, workspaces.hide }, { true, true })
  eq({ agents.hide, agents.col }, { false, 0 })
end

T['agents']['h shows the left panes again'] = function()
  setup_agents({ beta = { working, idle } })
  open_beta_agents()
  press('h')
  local projects, workspaces = unpack(pane_configs())
  eq({ projects.hide, projects.col }, { false, 0 })
  eq({ workspaces.hide, workspaces.col }, { false, projects.width + 2 })
end

T['agents']['keeps the left panes hidden when the screen is resized'] = function()
  setup_agents({ beta = { working, idle } })
  open_beta_agents()
  child.o.columns = 400
  child.poke_eventloop()
  local projects, workspaces, agents = unpack(pane_configs())
  eq({ projects.hide, workspaces.hide }, { true, true })
  eq({ agents.hide, agents.col }, { false, 0 })
end

T['agents']['opening the explorer again goes back to the projects'] = function()
  setup_agents({ beta = { working, idle } })
  open_beta_agents()
  open()
  eq(child.api.nvim_buf_get_name(0), 'plex://projects')
  local projects, workspaces = unpack(pane_configs())
  eq({ projects.hide, projects.col }, { false, 0 })
  eq({ workspaces.hide, workspaces.col }, { false, projects.width + 2 })
end

--- Sets the screen just one column too narrow for the project and workspace
--- panes of beta, then opens them again.
local open_beta_squeezed = function()
  open_beta()
  local total = 0
  for _, c in ipairs(pane_configs()) do
    total = total + c.width + 2
  end
  press('h')
  child.o.columns = total - 1
  press('l')
end

T['workspaces']['hide the project pane when they no longer fit'] = function()
  setup_agents({ beta = { working, idle } })
  open_beta_squeezed()
  local projects, workspaces = unpack(pane_configs())
  eq(projects.hide, true)
  eq({ workspaces.hide, workspaces.col }, { false, 0 })
  child.o.columns = 400
  child.poke_eventloop()
  projects, workspaces = unpack(pane_configs())
  eq({ projects.hide, projects.col }, { false, 0 })
  eq(workspaces.col, projects.width + 2)
end

T['agents']['shows the prompt after a line once the title differs'] = function()
  setup_agents({ beta = { working, idle } })
  open_beta_agents()
  eq(details(), { { 0, 'fix the bug' } })
end

T['agents']['blocked reasons and prompts line up in columns'] = function()
  setup_agents({
    beta = {
      working,
      {
        bufnr = 3,
        icon = '⏸',
        state = 'blocked',
        msg = 'run rm?',
        text = 'needs input',
        prompt = 'ask me',
      },
      {
        bufnr = 11,
        icon = '∿',
        state = 'working',
        text = 'Hi',
        prompt = 'say hi',
      },
    },
  })
  open_beta_agents()
  eq(child.get_lines(), { 'Fixing the bug', 'needs input', 'Hi' })
  local prompts = screen_cols({ 'fix the bug', 'ask me', 'say hi' })
  eq(#prompts, 3)
  eq(prompts[2], prompts[1])
  eq(prompts[3], prompts[1])
  -- the reason sits between the line and the prompt
  local reason = screen_cols({ [2] = 'run rm?' })[2]
  eq(reason > vim.fn.strdisplaywidth('Fixing the bug'), true)
  eq(reason < prompts[1], true)
end

T['agents']['an empty pane is ready for a prompt'] = function()
  setup_agents()
  open_beta_agents()
  eq(child.get_lines(), { '' })
  eq(child.bo.modifiable, true)
end

T['agents']['= starts an agent for a new line'] = function()
  setup_agents({ beta = { working } })
  open_beta_agents()
  press('oadd tests<Esc>=')
  eq(child.lua_get('_G.added'), { { 'beta', 'add tests' } })
  eq(child.get_lines(), { 'Fixing the bug', 'add tests' })
  eq(
    child.lua_get('_G.prompts[1]'):find('Synchronize agents of beta?', 1, true)
      ~= nil,
    true
  )
  eq(
    child.lua_get('_G.prompts[1]'):find('Start agent │ add tests', 1, true) ~= nil,
    true
  )
end

T['agents']['= starts an agent in a workspace that is not default'] = function()
  local root, repo = setup_agents()
  helpers.jj(repo, 'workspace', 'add', '--name', 'aaa', root .. '/aaa')
  open_beta()
  press('jl')
  eq(child.api.nvim_buf_get_name(0), 'plex://agents/beta/aaa')
  press('ifix it<Esc>=')
  eq(child.lua_get('_G.added'), { { 'beta/aaa', 'fix it' } })
end

T['agents']['= starts nothing when declined'] = function()
  setup_agents({}, 2)
  open_beta_agents()
  press('ifix it<Esc>=')
  eq(child.lua_get('_G.added'), {})
  -- the edit stays, to fix or confirm again
  eq(child.get_lines(), { 'fix it' })
end

T['agents']['= stops an agent whose line was deleted'] = function()
  setup_agents({ beta = { working, idle } })
  open_beta_agents()
  press('dd=')
  eq(child.lua_get('_G.removed'), { { 'beta', 7 } })
  eq(child.get_lines(), { 'review the diff' })
  eq(
    child.lua_get('_G.prompts[1]'):find('Stop agent │ Fixing the bug', 1, true)
      ~= nil,
    true
  )
end

T['agents']['a deleted line takes its marks with it'] = function()
  setup_agents({ beta = { working, idle } })
  open_beta_agents()
  press('dd')
  eq(child.get_lines(), { 'review the diff' })
  eq(glyphs(), { '· ' })
  eq(details(), {})
end

T['agents']['= stops nothing when declined'] = function()
  setup_agents({ beta = { working } }, 2)
  open_beta_agents()
  press('dd=')
  eq(child.lua_get('_G.removed'), {})
  eq(child.get_lines(), { '' })
end

T['agents']['= stops the agent whose line was deleted, of two with the same line'] = function()
  local twin = vim.tbl_extend('force', idle, { bufnr = 11 })
  setup_agents({ beta = { idle, twin } })
  open_beta_agents()
  press('dd=')
  eq(child.lua_get('_G.removed'), { { 'beta', 9 } })
  eq(child.get_lines(), { 'review the diff' })
end

T['agents']['= stops the second of two agents with the same line'] = function()
  local twin = vim.tbl_extend('force', idle, { bufnr = 11 })
  setup_agents({ beta = { idle, twin } })
  open_beta_agents()
  press('jdd=')
  eq(child.lua_get('_G.removed'), { { 'beta', 11 } })
end

T['agents']['= changes nothing for a line moved with ddp'] = function()
  setup_agents({ beta = { working, idle } })
  open_beta_agents()
  press('ddp=')
  eq(child.lua_get('_G.removed'), {})
  eq(child.lua_get('_G.added'), {})
end

T['agents']['= keeps an agent whose line was edited'] = function()
  setup_agents({ beta = { working, idle } })
  open_beta_agents()
  press('A more<Esc>=')
  eq(child.lua_get('_G.removed'), {})
  eq(child.lua_get('_G.added'), {})
end

T['agents']['<CR> opens the agent under the cursor'] = function()
  setup_agents({ beta = { working, idle } })
  open_beta_agents()
  press('j<CR>')
  eq(child.lua_get('_G.opened'), { { 'beta', 9 } })
  eq(#child.api.nvim_list_wins(), 1)
end

T['agents']['<CR> on an unsynced line does nothing'] = function()
  setup_agents({ beta = { working } })
  open_beta_agents()
  press('ofix it<Esc><CR>')
  eq(child.lua_get('_G.opened'), {})
  -- projects, workspaces, agents
  eq(#child.api.nvim_list_wins(), 4)
end

T['agents']['l on an unsynced workspace does nothing'] = function()
  setup_agents()
  open_beta()
  press('ofeature<Esc>l')
  eq(child.api.nvim_buf_get_name(0), 'plex://workspaces/beta')
  eq(#child.api.nvim_list_wins(), 3)
end

T['agents']['h goes back to the workspaces'] = function()
  setup_agents({ beta = { working } })
  open_beta_agents()
  press('h')
  eq(child.api.nvim_buf_get_name(0), 'plex://workspaces/beta')
  eq(#child.api.nvim_list_wins(), 3)
end

T['agents']['leaving for another window closes every pane'] = function()
  setup_agents({ beta = { working } })
  open_beta_agents()
  child.cmd('wincmd t')
  child.poke_eventloop()
  eq(#child.api.nvim_list_wins(), 1)
end

T['agents']['q closes every pane'] = function()
  setup_agents({ beta = { working } })
  open_beta_agents()
  press('q')
  eq(#child.api.nvim_list_wins(), 1)
end

T['tab'] = new_set()

local other = {
  bufnr = 3,
  icon = '⏸',
  state = 'blocked',
  text = 'needs input',
  prompt = 'needs input',
}
local elsewhere = { bufnr = 4, icon = '∿', state = 'working', text = 'in alpha' }

T['tab']['in the projects pane lists the agents of every project'] = function()
  setup_agents({
    alpha = { elsewhere },
    beta = { working },
    ['beta/aaa'] = { other },
  })
  open()
  local left = child.api.nvim_win_get_config(0)
  press('<Tab>')
  eq(child.api.nvim_buf_get_name(0), 'plex://agents/*')
  eq(child.get_lines(), { 'in alpha', 'Fixing the bug', 'needs input' })
  eq(glyphs(), { '∿ ', '∿ ', '⏸ ' })
  eq(child.api.nvim_win_get_config(0).col, left.col)
  -- projects (hidden), agents
  eq(#child.api.nvim_list_wins(), 3)
end

T['tab']['in the projects pane hides it behind the agents'] = function()
  setup_agents({ beta = { working } })
  open()
  local projects_win = child.api.nvim_get_current_win()
  press('<Tab>')
  eq(child.api.nvim_win_get_config(projects_win).hide, true)
end

T['tab']['labels each agent with its workspace'] = function()
  setup_agents({ beta = { working }, ['beta/aaa'] = { other } })
  open()
  press('<Tab>')
  eq(columns(0)[4], { 'beta      ', 'Directory' })
  eq(columns(1)[4], { 'beta/aaa  ', 'Directory' })
  eq(details(), { { 0, 'fix the bug' } })
end

T['tab']['again swaps back to the projects pane'] = function()
  setup_agents({ beta = { working } })
  open()
  local projects_win = child.api.nvim_get_current_win()
  press('<Tab><Tab>')
  eq(child.api.nvim_get_current_win(), projects_win)
  eq(child.api.nvim_win_get_config(projects_win).hide, false)
  eq(#child.api.nvim_list_wins(), 2)
end

T['tab']['in the workspace pane lists the agents of the project'] = function()
  setup_agents({
    alpha = { elsewhere },
    beta = { working },
    ['beta/aaa'] = { other },
  })
  open_beta()
  press('<Tab>')
  eq(child.api.nvim_buf_get_name(0), 'plex://agents/beta/*')
  eq(child.get_lines(), { 'Fixing the bug', 'needs input' })
  -- projects, workspaces (hidden), agents
  eq(#child.api.nvim_list_wins(), 4)
end

T['tab']['in the workspace pane takes its place'] = function()
  setup_agents({ beta = { working } })
  open_beta()
  local ws_win = child.api.nvim_get_current_win()
  local ws = child.api.nvim_win_get_config(ws_win)
  press('<Tab>')
  local agents = child.api.nvim_win_get_config(0)
  eq({ agents.row, agents.col }, { ws.row, 0 })
  eq(child.api.nvim_win_get_config(ws_win).hide, true)
  press('<Tab>')
  eq(child.api.nvim_get_current_win(), ws_win)
  eq(child.api.nvim_win_get_config(ws_win).hide, false)
  eq(#child.api.nvim_list_wins(), 3)
end

T['tab']['in the workspace pane replaces the agents of a workspace'] = function()
  setup_agents({ beta = { working }, ['beta/aaa'] = { other } })
  open_beta()
  local ws_win = child.api.nvim_get_current_win()
  press('l')
  eq(child.get_lines(), { 'Fixing the bug' })
  child.api.nvim_set_current_win(ws_win)
  child.poke_eventloop()
  press('<Tab>')
  eq(child.get_lines(), { 'Fixing the bug', 'needs input' })
  eq(#child.api.nvim_list_wins(), 4)
end

T['tab']['in the agent pane of one workspace does nothing'] = function()
  setup_agents({ beta = { working } })
  open_beta_agents()
  local win = child.api.nvim_get_current_win()
  press('<Tab>')
  eq(child.api.nvim_get_current_win(), win)
  eq(child.api.nvim_buf_get_name(0), 'plex://agents/beta')
  eq(#child.api.nvim_list_wins(), 4)
end

T['tab']['<CR> opens the agent in its own workspace'] = function()
  setup_agents({ beta = { working }, ['beta/aaa'] = { other } })
  open()
  press('<Tab>j<CR>')
  eq(child.lua_get('_G.opened'), { { 'beta/aaa', 3 } })
  eq(#child.api.nvim_list_wins(), 1)
end

T['tab']['says so when no agent is running'] = function()
  setup_agents()
  open()
  press('<Tab>')
  eq(child.get_lines(), { '' })
  eq(details(), { { 0, 'no agents running' } })
end

T['tab']['= stops an agent in its own workspace'] = function()
  setup_agents({ beta = { working }, ['beta/aaa'] = { other } })
  open()
  press('<Tab>jdd=')
  eq(child.lua_get('_G.removed'), { { 'beta/aaa', 3 } })
  eq(child.get_lines(), { 'Fixing the bug' })
  eq(
    child
      .lua_get('_G.prompts[1]')
      :find('Stop agent │ needs input  (in beta/aaa)', 1, true) ~= nil,
    true
  )
end

T['tab']['= starts no agent for a new line'] = function()
  setup_agents({ beta = { working } })
  open()
  press('<Tab>ofix it<Esc>=')
  eq(child.lua_get('_G.added'), {})
  eq(child.lua_get('#_G.prompts'), 0)
  eq(child.get_lines(), { 'Fixing the bug' })
  eq(child.lua_get('_G.notes'), {
    'explorer: agents start in one workspace, open its agents with l; ignored fix it',
  })
end

T['tab']['h goes back to the pane it opened from'] = function()
  setup_agents({ beta = { working } })
  open_beta()
  press('<Tab>h')
  eq(child.api.nvim_buf_get_name(0), 'plex://workspaces/beta')
  eq(child.api.nvim_win_get_config(0).hide, false)
  eq(#child.api.nvim_list_wins(), 3)
end

T['open_agents()'] = new_set()

T['open_agents()']['opens the agents of every project inside one'] = function()
  local _, repo = setup_agents({ alpha = { elsewhere }, beta = { working } })
  child.fn.chdir(repo)
  child.lua('_G.explorer.open_agents()')
  eq(child.api.nvim_buf_get_name(0), 'plex://agents/*')
  eq(child.get_lines(), { 'in alpha', 'Fixing the bug' })
  -- projects (hidden), agents
  eq(#child.api.nvim_list_wins(), 3)
  press('h')
  eq(child.api.nvim_buf_get_name(0), 'plex://projects')
end

T['open_agents()']['opens the agents of every project outside one'] = function()
  setup_agents({ alpha = { elsewhere }, beta = { working } })
  child.lua('_G.explorer.open_agents()')
  eq(child.api.nvim_buf_get_name(0), 'plex://agents/*')
  eq(child.get_lines(), { 'in alpha', 'Fixing the bug' })
  -- projects (hidden), agents
  eq(#child.api.nvim_list_wins(), 3)
end

T['open_agents()']['reopens an open explorer'] = function()
  setup_agents({ beta = { working } })
  open_beta()
  child.lua('_G.explorer.open_agents()')
  eq(child.api.nvim_buf_get_name(0), 'plex://agents/*')
  eq(#child.api.nvim_list_wins(), 3)
end

T['open_workspaces()'] = new_set()

T['open_workspaces()']['opens on the current workspace'] = function()
  local root, repo = setup_jj()
  vim.fn.mkdir(root .. '/workspaces/beta', 'p')
  helpers.jj(
    repo,
    'workspace',
    'add',
    '--name',
    'aaa',
    root .. '/workspaces/beta/aaa'
  )
  child.fn.chdir(root .. '/workspaces/beta/aaa')
  child.lua('_G.explorer.open_workspaces()')
  eq(child.api.nvim_buf_get_name(0), 'plex://workspaces/beta')
  eq(child.get_lines(), { 'default', 'aaa' })
  eq(child.api.nvim_win_get_cursor(0), { 2, 0 })
  press('h')
  eq(child.api.nvim_buf_get_name(0), 'plex://projects')
end

T['open_workspaces()']['does nothing outside a project'] = function()
  setup_jj()
  child.lua('_G.explorer.open_workspaces()')
  eq(#child.api.nvim_list_wins(), 1)
  eq(child.lua_get('_G.notes'), {
    'explorer: not in a project: start nvim in a project folder, or add this one with :PlexProjectAdd',
  })
end

T['open_workspaces()']['reopens an open explorer'] = function()
  local _, repo = setup_jj()
  child.fn.chdir(repo)
  open()
  child.lua('_G.explorer.open_workspaces()')
  eq(child.api.nvim_buf_get_name(0), 'plex://workspaces/beta')
  eq(child.api.nvim_win_get_cursor(0), { 1, 0 })
  -- projects, workspaces
  eq(#child.api.nvim_list_wins(), 3)
end

T['status'] = new_set()

--- Agent tally on each line of the current pane, without the path after it
--- or the padding that lines it up. A state the line has none of is left out.
local tallies = function()
  return child.lua_get([[vim.tbl_map(function(m)
    local chunks = vim.deepcopy(m[4].virt_text)
    table.remove(chunks)
    return vim.iter(chunks)
      :map(function(c) return { vim.trim(c[1]), c[2] } end)
      :filter(function(c) return c[1] ~= '' end)
      :totable()
  end, vim.tbl_filter(function(m)
    return m[4].virt_text_pos == 'eol'
  end, vim.api.nvim_buf_get_extmarks(0, -1, 0, -1, { details = true })))]])
end

--- Highlight of each agent's icon in the current pane.
local icon_hls = function()
  return child.lua_get([[vim.tbl_map(function(m)
    return m[4].virt_text[1][2]
  end, vim.tbl_filter(function(m)
    return m[4].virt_text_pos == 'inline'
  end, vim.api.nvim_buf_get_extmarks(0, -1, 0, -1, { details = true })))]])
end

--- Sets the state and icon of agent `bufnr` in server `label`.
local set_state = function(label, bufnr, state, icon)
  child.lua(
    [[
    local label, bufnr, state, icon = ...
    for _, g in ipairs(_G.agents[label]) do
      if g.bufnr == bufnr then g.state, g.icon = state, icon end
    end
  ]],
    { label, bufnr, state, icon }
  )
end

-- The read is async: let its answer arrive
local refresh = function()
  child.lua('require("plex.internal.census").poll()')
  child.poke_eventloop()
end

T['status']['projects count their agents by state, most urgent first'] = function()
  setup_agents({
    alpha = { elsewhere },
    beta = { working, idle },
    ['beta/aaa'] = { other },
  })
  open()
  eq(tallies(), {
    { { '∿1', 'DiagnosticInfo' } },
    {
      { '⏸1', 'DiagnosticWarn' },
      { '∿1', 'DiagnosticInfo' },
      { '·1', 'Comment' },
    },
    {},
  })
end

--- Glyph and its highlight ahead of each line of the current pane.
local glyph_chunks = function()
  return child.lua_get([[vim.tbl_map(function(m)
    return m[4].virt_text[1]
  end, vim.tbl_filter(function(m)
    return m[4].virt_text_pos == 'inline' and not m[4].invalid
  end, vim.api.nvim_buf_get_extmarks(0, -1, 0, -1, { details = true })))]])
end

T['status']['projects show the state of their most urgent agent'] = function()
  setup_agents({
    alpha = { elsewhere },
    beta = { working, idle },
    ['beta/aaa'] = { other },
  })
  open()
  eq(glyph_chunks(), {
    { '∿ ', 'DiagnosticInfo' },
    { '⏸ ', 'DiagnosticWarn' },
    { '  ', 'Comment' },
  })
end

T['status']['project tallies and paths line up in columns'] = function()
  setup_agents({
    alpha = { elsewhere },
    beta = { working, idle },
    ['beta/aaa'] = { other },
  })
  open()
  -- beta is shorter than alpha and gamma, and only beta has a blocked agent
  local working_cols = screen_cols({ '∿1', '∿1' })
  eq(working_cols[1], working_cols[2])
  local paths = child.lua_get(
    [[vim.tbl_map(function(p) return vim.fn.fnamemodify(p, ':~') end, vim.tbl_map(function(r) return r.item.path end, _G.explorer.H.panes.projects.rows))]]
  )
  local path_cols = screen_cols(paths)
  eq(#path_cols, 3)
  eq(path_cols[2], path_cols[1])
  eq(path_cols[3], path_cols[1])
  eq(path_cols[1] > working_cols[1], true)
end

T['status']['a project with one working agent shows working, not its server'] = function()
  setup_agents({ beta = { working } })
  child.lua([[_G.running = { alpha = true, beta = true, gamma = true }]])
  open()
  eq(glyph_chunks()[2], { '∿ ', 'DiagnosticInfo' })
end

T['status']['workspaces show the state of their own agents'] = function()
  setup_agents({ beta = { working }, ['beta/aaa'] = { other } })
  open_beta()
  eq(glyph_chunks(), { { '∿ ', 'DiagnosticInfo' } })
end

T['status']['workspaces count their own agents'] = function()
  setup_agents({ beta = { working }, ['beta/aaa'] = { other } })
  open_beta()
  eq(tallies(), { { { '∿1', 'DiagnosticInfo' } } })
end

T['status']['agent icons are colored by state'] = function()
  setup_agents({ beta = { working, idle }, ['beta/aaa'] = { other } })
  open()
  press('<Tab>')
  eq(icon_hls(), { 'DiagnosticInfo', 'Comment', 'DiagnosticWarn' })
end

T['status']['every pane follows an agent that starts waiting on the user'] = function()
  setup_agents({ beta = { working, idle } })
  open_beta_agents()
  press('j')
  set_state('beta', 7, 'blocked', '⏸')
  refresh()
  eq(glyphs(), { '⏸ ', '· ' })
  eq(icon_hls()[1], 'DiagnosticWarn')
  -- the cursor stays on the agent it was on
  eq(cursor_line(), 2)

  child.api.nvim_set_current_win(child.lua_get('_G.explorer.H.panes.projects.win'))
  eq(tallies()[2], { { '⏸1', 'DiagnosticWarn' }, { '·1', 'Comment' } })
end

T['status']['refreshing keeps unsynced edits'] = function()
  setup_agents({ beta = { working } })
  open_beta_agents()
  press('onew prompt<Esc>')
  set_state('beta', 7, 'blocked', '⏸')
  refresh()
  eq(child.get_lines(), { 'Fixing the bug', 'new prompt' })
end

T['status']['refreshes on its own while open'] = function()
  setup_agents({ beta = { working } })
  open_beta_agents()
  set_state('beta', 7, 'blocked', '⏸')
  vim.uv.sleep(1200)
  child.poke_eventloop()
  eq(glyphs(), { '⏸ ' })
end

T['status']['refreshing never waits on the servers, nor stacks up reads'] = function()
  setup_agents({ beta = { working } })
  open()
  child.lua([[
    _G.reads = 0
    -- a server that never answers
    require('plex.agents').list = function(on_done)
      assert(on_done, 'refresh waited on the servers')
      _G.reads = _G.reads + 1
    end
  ]])
  refresh()
  refresh()
  eq(child.lua_get('_G.reads'), 1)
end

T['status']['looks in the servers of projects, whatever agents says'] = function()
  setup_agents({ beta = { working } })
  child.lua([[
    local projects, agents = require('plex.projects'), require('plex.agents')
    projects.servers = function()
      return { { project = 'beta', workspace = 'default', addr = 'sock:beta', label = 'beta' } }
    end
    agents.setup({ servers = function() return { { addr = 'elsewhere' } } end })
    _G.looked = {}
    local list = agents.list
    agents.list = function(on_done, servers)
      table.insert(_G.looked, vim.tbl_map(function(s) return s.addr end, servers or agents.servers()))
      return list(on_done, servers)
    end
  ]])
  open()
  refresh()
  child.lua('require("plex.explorer").statusline()')
  child.poke_eventloop()
  local looked = child.lua_get('_G.looked')
  eq(#looked >= 3, true)
  for _, addrs in ipairs(looked) do
    eq(addrs, { 'sock:beta' })
  end
end

T['workspace with agent'] = new_set()

--- True when the last confirm prompt lists `text`.
local prompted = function(text)
  return child.lua_get('_G.prompts[#_G.prompts]'):find(text, 1, true) ~= nil
end

T['workspace with agent']['= creates the workspace and starts an agent in it'] = function()
  local root, repo = setup_agents()
  open_beta()
  press('ofeature/fix the bug<Esc>=')
  eq(jj_workspaces(repo), { 'default', 'feature' })
  eq(vim.fn.filereadable(root .. '/workspaces/beta/feature/a.txt'), 1)
  eq(child.lua_get('_G.added'), { { 'beta/feature', 'fix the bug' } })
  eq(child.get_lines(), { 'default', 'feature' })
  eq(
    prompted(
      'Create workspace │ feature\n  Start agent      │ fix the bug  (in feature)'
    ),
    true
  )
end

T['workspace with agent']['= sends a slash command after the first / to the agent'] = function()
  local _, repo = setup_agents()
  open_beta()
  press('ofeature//code-review high<Esc>=')
  eq(jj_workspaces(repo), { 'default', 'feature' })
  eq(child.lua_get('_G.added'), { { 'beta/feature', '/code-review high' } })
end

T['workspace with agent']['= keeps every later / in the prompt'] = function()
  local _, repo = setup_agents()
  open_beta()
  press('ofeature/ /simplify lua/a.lua then /review <Esc>=')
  eq(jj_workspaces(repo), { 'default', 'feature' })
  eq(
    child.lua_get('_G.added'),
    { { 'beta/feature', '/simplify lua/a.lua then /review' } }
  )
end

T['workspace with agent']['= with nothing after the / only creates the workspace'] = function()
  local _, repo = setup_agents()
  open_beta()
  press('ofeature/ <Esc>=')
  eq(jj_workspaces(repo), { 'default', 'feature' })
  eq(child.lua_get('_G.added'), {})
end

T['workspace with agent']['= starts an agent in a workspace that already exists'] = function()
  local _, repo = setup_agents()
  open_beta()
  press('odefault/fix it<Esc>=')
  eq(jj_workspaces(repo), { 'default' })
  eq(child.lua_get('_G.added'), { { 'beta', 'fix it' } })
  eq(prompted('Create workspace'), false)
  eq(child.get_lines(), { 'default' })
end

T['workspace with agent']['= starts an agent from a prompt added to a workspace line'] = function()
  local root, repo = setup_agents()
  helpers.jj(repo, 'workspace', 'add', '--name', 'aaa', root .. '/aaa')
  open_beta()
  press('jA/fix it<Esc>=')
  eq(jj_workspaces(repo), { 'aaa', 'default' })
  eq(child.lua_get('_G.added'), { { 'beta/aaa', 'fix it' } })
  eq(prompted('Delete workspace'), false)
  eq(prompted('Create workspace'), false)
end

T['workspace with agent']['= creates a workspace once for several agents'] = function()
  local _, repo = setup_agents()
  open_beta()
  press('ofeature/one<CR>feature/two<CR>feature<Esc>=')
  eq(jj_workspaces(repo), { 'default', 'feature' })
  eq(
    child.lua_get('_G.added'),
    { { 'beta/feature', 'one' }, { 'beta/feature', 'two' } }
  )
end

T['workspace with agent']['= creates and starts nothing when declined'] = function()
  local _, repo = setup_agents({}, 2)
  open_beta()
  press('ofeature/fix it<Esc>=')
  eq(jj_workspaces(repo), { 'default' })
  eq(child.lua_get('_G.added'), {})
  -- the edit stays, to fix or confirm again
  eq(child.get_lines(), { 'default', 'feature/fix it' })
end

T['workspace with agent']['= starts no agent when the workspace is not created'] = function()
  local _, repo = setup_agents()
  open_beta()
  press('o.hidden/fix it<Esc>=')
  eq(jj_workspaces(repo), { 'default' })
  eq(child.lua_get('_G.added'), {})
  eq(child.lua_get('_G.notes'), {
    "projects: '.hidden' is not a valid workspace name: use a name with no '/' that doesn't start with '.' and isn't 'default'",
  })
end

T['workspace with agent']['the new agents count on the workspace line'] = function()
  setup_agents()
  open_beta()
  press('ofeature/fix it<Esc>=')
  -- default, then feature with one idle agent
  eq(child.lua_get('_G.agents["beta/feature"][1].prompt'), 'fix it')
  local tally = child.lua_get(
    [[vim.tbl_map(function(m)
    return m[4].virt_text and m[4].virt_text[1][1]
  end, vim.api.nvim_buf_get_extmarks(0, -1, { 1, 0 }, { 1, -1 }, { details = true }))]]
  )
  eq(
    vim.tbl_contains(
      tally,
      '  ' .. child.lua_get([[require('plex.internal.status').icon('idle')]]) .. '1'
    ),
    true
  )
end

T['edits across panes'] = new_set()

--- Like `setup_jj()`, with `alpha` a jj repo too, holding workspace `aaa`
--- while `beta` holds `bbb`.
--- @param answer integer? confirm answer, 1 is yes
--- @return table<string, string> paths jj repo of each project
local setup_two = function(answer)
  local root, _, paths = setup_jj(answer, nil, { 'alpha' })
  helpers.jj(paths.alpha, 'workspace', 'add', '--name', 'aaa', root .. '/aaa')
  helpers.jj(paths.beta, 'workspace', 'add', '--name', 'bbb', root .. '/bbb')
  return paths
end

--- Deletes `aaa` in alpha's pane and `bbb` in beta's, going back to the
--- projects after each.
local delete_in_both = function()
  open()
  press('ljddh')
  press('jljddh')
end

T['edits across panes']['= in the project pane applies the edits of every workspace pane'] = function()
  local paths = setup_two()
  delete_in_both()
  eq(child.api.nvim_buf_get_name(0), 'plex://projects')
  press('=')
  eq(jj_workspaces(paths.alpha), { 'default' })
  eq(jj_workspaces(paths.beta), { 'default' })
  eq(child.lua_get('#_G.prompts'), 1)
  local prompt = child.lua_get('_G.prompts[1]')
  eq(vim.startswith(prompt, 'Synchronize?'), true)
  eq(
    prompt:find('workspaces of alpha\n  Delete workspace │ aaa', 1, true) ~= nil,
    true
  )
  eq(
    prompt:find('workspaces of beta\n  Delete workspace │ bbb', 1, true) ~= nil,
    true
  )
end

T['edits across panes']['= in a workspace pane applies the edits of another'] = function()
  local paths = setup_two()
  open()
  press('ljddh')
  press('jljdd=')
  eq(jj_workspaces(paths.alpha), { 'default' })
  eq(jj_workspaces(paths.beta), { 'default' })
  eq(child.get_lines(), { 'default' })
end

T['edits across panes']['a workspace pane opened again keeps its edits'] = function()
  setup_two()
  open()
  press('ljddh')
  press('l')
  eq(child.get_lines(), { 'default' })
end

T['edits across panes']['declining keeps the edits of every pane'] = function()
  local paths = setup_two(2)
  delete_in_both()
  press('=')
  eq(jj_workspaces(paths.alpha), { 'aaa', 'default' })
  eq(jj_workspaces(paths.beta), { 'bbb', 'default' })
  press('kl')
  eq(child.get_lines(), { 'default' })
end

T['edits across panes']['a workspace pane without edits lists afresh'] = function()
  local root, _, paths = setup_jj(nil, nil, { 'alpha' })
  open()
  press('lh')
  helpers.jj(paths.alpha, 'workspace', 'add', '--name', 'aaa', root .. '/aaa')
  press('l')
  eq(child.get_lines(), { 'default', 'aaa' })
end

T['edits across panes']['closing the explorer drops every edit'] = function()
  local paths = setup_two()
  delete_in_both()
  press('q')
  open()
  press('l')
  eq(child.get_lines(), { 'default', 'aaa' })
  press('h=')
  eq(jj_workspaces(paths.alpha), { 'aaa', 'default' })
  eq(child.lua_get('#_G.prompts'), 0)
end

T['edits across panes']['= in the workspace pane stops an agent deleted in its pane'] = function()
  setup_agents({ beta = { working, idle } })
  open_beta_agents()
  press('ddh')
  eq(child.api.nvim_buf_get_name(0), 'plex://workspaces/beta')
  press('=')
  eq(child.lua_get('_G.removed'), { { 'beta', 7 } })
  eq(
    child.lua_get('_G.prompts[1]'):find('Synchronize agents of beta?', 1, true)
      ~= nil,
    true
  )
end

T['statusline()'] = new_set()

T['statusline()']['shows an icon and the agent count, nothing when there are none'] = function()
  setup_agents({})
  -- the first read starts at once, in the background
  eq(child.lua_get('_G.explorer.statusline()'), '')
  child.lua('_G.agents = { alpha = { ... } }', { working, idle })
  -- let the next read's answer come back
  refresh()
  eq(child.lua_get('_G.explorer.statusline()'), '󰚩 2')
end

T['statusline()']['shares the reads of the open explorer'] = function()
  setup_agents({ alpha = { working } })
  child.lua('_G.explorer.statusline()')
  open()
  child.lua('_G.agents = { alpha = { ... } }', { working, idle })
  -- the explorer reads for what you just did; the statusline sees it
  child.lua('require("plex.internal.census").read()')
  eq(child.lua_get('_G.explorer.statusline()'), '󰚩 2')
end

return T
