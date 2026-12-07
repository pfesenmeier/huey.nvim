local helpers = dofile('tests/helpers.lua')

local child = helpers.new_child_neovim()
local eq = helpers.expect.equality
local new_set = MiniTest.new_set

-- Statuses come from real OSC 7501 sequences a real terminal job prints, so the
-- TermRequest/TermClose wiring is exercised end to end.
local T = new_set({ hooks = { pre_case = child.setup, post_once = child.stop } })

--- Sets up the module and runs `cmd` in a terminal buffer. `_G.closed` turns
--- true once the module's own TermClose handler has run.
--- @param cmd string shell command
local start_term = function(cmd)
  child.lua(
    [[
    require('plex.term').setup()
    _G.job = vim.fn.jobstart({ 'sh', '-c', ... }, { term = true })
    _G.term_buf = vim.api.nvim_get_current_buf()
    -- registered after the module's, so it runs after it
    vim.api.nvim_create_autocmd('TermClose', {
      callback = function() _G.closed = true end,
    })
  ]],
    { cmd }
  )
end

--- A shell `printf` that sends one OSC 7501 record.
--- @param body string e.g. 'state=working:progress=50'
local osc = function(body) return ([[printf '\033]7501;%s\033\\']]):format(body) end

local icon = function() return child.lua_get('PlexTerm.get_icon(_G.term_buf)') end
local status = function() return child.lua_get('PlexTerm.get_status(_G.term_buf)') end
local wait_icon = function(want)
  local expr = ('PlexTerm.get_icon(_G.term_buf) == %s'):format(vim.inspect(want))
  eq(child.wait_for(expr), true)
end
--- Lets the script past its next `read`.
local advance = function() child.lua([[vim.fn.chansend(_G.job, '\n')]]) end

T['shows the tabline icon, and clears it on state=clear'] = function()
  start_term(
    osc('state=working') .. '; read x; ' .. osc('state=clear') .. '; sleep 30'
  )
  wait_icon('∿')
  advance()
  wait_icon(nil)
end

T['shows progress as a moon that is never full'] = new_set({
  parametrize = { { '0', '○' }, { '50', '◑' }, { '100', '◕' } },
}, {
  test = function(progress, shown)
    start_term(osc('state=working:progress=' .. progress) .. '; sleep 30')
    wait_icon(shown)
  end,
})

--- Prints status `body`, then exits once advanced.
--- @param body string
--- @param shown string icon expected while the process lives
local exit_after = function(body, shown)
  start_term(osc(body) .. '; read x')
  wait_icon(shown)
  advance()
  eq(child.wait_for('_G.closed'), true)
end

T['TermClose drops a status a dead process cannot hold'] = new_set({
  parametrize = {
    { 'state=working', '∿' },
    { 'state=working:progress=50', '◑' },
    { 'state=blocked:kind=permission', '⏸' },
    { 'state=idle', '·' },
  },
}, {
  test = function(body, shown)
    exit_after(body, shown)
    eq(icon(), vim.NIL)
  end,
})

T['TermClose keeps an outcome'] = new_set({
  parametrize = { { 'state=error', '⊘' }, { 'state=done', '●' } },
}, {
  test = function(body, shown)
    exit_after(body, shown)
    eq(icon(), shown)
  end,
})

T['decodes title and msg'] = function()
  local title = vim.base64.encode('Fix the parser')
  local msg = vim.base64.encode('Run rm -rf build?')
  start_term(
    osc(
      ('state=blocked:app=claude-code:kind=permission:title=%s:msg=%s'):format(
        title,
        msg
      )
    ) .. '; sleep 30'
  )
  wait_icon('⏸')
  local s = status()
  eq({ s.state, s.kind, s.app, s.title, s.msg }, {
    'blocked',
    'permission',
    'claude-code',
    'Fix the parser',
    'Run rm -rf build?',
  })
end

T['keeps the last title when a record has none'] = function()
  local title = vim.base64.encode('Fix the parser')
  start_term(
    osc('state=working:title=' .. title)
      .. '; read x; '
      .. osc('state=idle')
      .. '; sleep 30'
  )
  wait_icon('∿')
  advance()
  wait_icon('·')
  eq(status().title, 'Fix the parser')
end

T['ignores sub-records'] = function()
  start_term(
    osc('state=blocked:id=sub1') .. '; ' .. osc('state=working') .. '; sleep 30'
  )
  wait_icon('∿')
end

T['answers the probe'] = function()
  local out = child.lua_get('vim.fn.tempname()')
  -- raw so the reply arrives without waiting for a newline
  start_term(
    ([[stty raw -echo; printf '\033]7501;?\033\\'; head -c 10 > %s; sleep 30]]):format(
      out
    )
  )
  eq(
    child.wait_for(
      ('vim.uv.fs_stat(%q) and vim.uv.fs_stat(%q).size == 10'):format(out, out)
    ),
    true
  )
  eq(child.lua_get('vim.fn.readblob(...)', { out }), '\27]7501;?\27\\')
end

local is_agent = function() return child.lua_get('PlexTerm.is_agent(_G.term_buf)') end

T['keeps a status when the buffer is visited'] = function()
  start_term(osc('state=done') .. '; sleep 30')
  wait_icon('●')
  child.cmd('enew')
  child.cmd('buffer ' .. child.lua_get('_G.term_buf'))
  eq(icon(), '●')
end

T['stays an agent after state=clear'] = function()
  start_term(
    osc('state=working') .. '; read x; ' .. osc('state=clear') .. '; sleep 30'
  )
  wait_icon('∿')
  advance()
  wait_icon(nil)
  eq(is_agent(), true)
end

T['a plain terminal is no agent'] = function()
  start_term('sleep 30')
  eq(is_agent(), false)
end

T['stops being an agent when its process exits'] = function()
  start_term(osc('state=done') .. '; read x')
  wait_icon('●')
  advance()
  eq(child.wait_for('_G.closed'), true)
  eq(is_agent(), false)
end

T['forgets a wiped buffer'] = function()
  start_term(osc('state=working') .. '; sleep 30')
  wait_icon('∿')
  child.lua('_G.wiped = _G.term_buf; vim.cmd.bwipeout({ bang = true })')
  eq(child.lua_get('PlexTerm.get_icon(_G.wiped)'), vim.NIL)
end

-- The outer terminal hears one status for all the terminals: the most urgent.

--- Records what is sent to the outer terminal in `_G.sent`.
local record_sent = function()
  child.lua([[
    _G.sent = {}
    vim.api.nvim_ui_send = function(s) table.insert(_G.sent, s) end
  ]])
end
local sent = function() return child.lua_get('_G.sent') end

--- Runs `cmd` in a second terminal buffer, kept in `_G.other_buf`, and waits
--- for it to show `shown`.
local start_other = function(cmd, shown)
  child.lua(
    [[
    vim.cmd.enew()
    vim.fn.jobstart({ 'sh', '-c', ... }, { term = true })
    _G.other_buf = vim.api.nvim_get_current_buf()
  ]],
    { cmd }
  )
  eq(child.wait_for(('PlexTerm.get_icon(_G.other_buf) == %q'):format(shown)), true)
end

T['the outer terminal'] = new_set()

T['the outer terminal']['hears it again when a UI moves here'] = function()
  record_sent()
  start_term(osc('state=working') .. '; sleep 30')
  wait_icon('∿')
  eq(sent(), { '\27]7501;state=working\27\\' })
  -- as when `:connect` attaches a UI that showed another nvim's status
  child.lua([[vim.api.nvim_exec_autocmds('UIEnter', {})]])
  eq(sent(), { '\27]7501;state=working\27\\', '\27]7501;state=working\27\\' })
end

T['the outer terminal']['hears working over done'] = function()
  record_sent()
  start_term(osc('state=working') .. '; sleep 30')
  wait_icon('∿')
  start_other(osc('state=done') .. '; sleep 30', '●')
  eq(sent(), { '\27]7501;state=working\27\\' })
end

T['the outer terminal']['hears blocked over working'] = function()
  record_sent()
  start_term(osc('state=working:progress=50') .. '; sleep 30')
  wait_icon('◑')
  start_other(osc('state=blocked:kind=permission') .. '; sleep 30', '⏸')
  eq(sent(), {
    '\27]7501;state=working:progress=50\27\\',
    '\27]7501;state=blocked:kind=permission\27\\',
  })
end

T['the outer terminal']['hears done once nothing is still working'] = function()
  record_sent()
  start_term(
    osc('state=working') .. '; read x; ' .. osc('state=done') .. '; sleep 30'
  )
  wait_icon('∿')
  start_other(osc('state=done') .. '; sleep 30', '●')
  advance()
  wait_icon('●')
  eq(sent(), { '\27]7501;state=working\27\\', '\27]7501;state=done\27\\' })
end

T['the outer terminal']['hears a clear once no terminal has a status'] = function()
  record_sent()
  start_term(
    osc('state=working') .. '; read x; ' .. osc('state=clear') .. '; sleep 30'
  )
  wait_icon('∿')
  advance()
  wait_icon(nil)
  eq(sent(), { '\27]7501;state=working\27\\', '\27]7501;state=clear\27\\' })
end

T['the outer terminal']['hears the title and why it is blocked'] = function()
  record_sent()
  local title = vim.base64.encode('Fix the parser')
  local msg = vim.base64.encode('Run rm?')
  start_term(
    osc(
      ('state=blocked:app=claude-code:kind=permission:title=%s:msg=%s'):format(
        title,
        msg
      )
    ) .. '; sleep 30'
  )
  wait_icon('⏸')
  eq(sent(), {
    ('\27]7501;state=blocked:kind=permission:app=claude-code:title=%s:msg=%s\27\\'):format(
      title,
      msg
    ),
  })
end

T['the outer terminal']['hears the next most urgent once a terminal is wiped'] = function()
  record_sent()
  start_term(osc('state=working') .. '; sleep 30')
  wait_icon('∿')
  start_other(osc('state=blocked') .. '; sleep 30', '⏸')
  child.cmd('bwipeout! ' .. child.lua_get('_G.other_buf'))
  eq(sent(), {
    '\27]7501;state=working\27\\',
    '\27]7501;state=blocked\27\\',
    '\27]7501;state=working\27\\',
  })
end

-- OSC 9;4 progress bars, as build tools and package managers print them

--- A shell `printf` that sends one OSC 9;4 record.
--- @param body string e.g. '1;50'
local progress = function(body) return ([[printf '\033]9;4;%s\033\\']]):format(body) end

T['progress bars'] = new_set()

T['progress bars']['become a status'] = new_set({
  parametrize = {
    { '1;0', '○' },
    { '1;50', '◑' },
    { '1;100', '◕' },
    { '1;250', '◕' },
    { '1', '∿' },
    { '3', '∿' },
    { '2;40', '⊘' },
    { '4;40', '⏸' },
  },
}, {
  test = function(body, shown)
    start_term(progress(body) .. '; sleep 30')
    wait_icon(shown)
  end,
})

T['progress bars']['paused is blocked with kind paused, and drops progress'] = function()
  start_term(progress('4;40') .. '; sleep 30')
  wait_icon('⏸')
  local s = status()
  eq({ s.state, s.kind, s.progress }, { 'blocked', 'paused', nil })
end

T['progress bars']['clear on 0'] = function()
  start_term(progress('1;50') .. '; read x; ' .. progress('0') .. '; sleep 30')
  wait_icon('◑')
  advance()
  wait_icon(nil)
end

T['progress bars']['do not make an agent'] = function()
  start_term(progress('1;50') .. '; sleep 30')
  wait_icon('◑')
  eq(is_agent(), false)
end

T['progress bars']['ignore other OSC 9 sequences'] = function()
  -- a notification, then an unknown progress state, then a known one
  start_term(
    [[printf '\033]9;build done\033\\'; ]]
      .. progress('7;50')
      .. '; '
      .. progress('3')
      .. '; sleep 30'
  )
  wait_icon('∿')
  eq(status().progress, nil)
end

T['progress bars']['are ignored once the terminal sends OSC 7501'] = function()
  start_term(
    'read x; '
      .. osc('state=blocked:kind=permission')
      .. '; '
      .. progress('1;50')
      .. '; sleep 30'
  )
  -- registered after the module's, so it runs after it, sequence by sequence
  child.lua([[
    _G.seen = 0
    vim.api.nvim_create_autocmd('TermRequest', {
      callback = function() _G.seen = _G.seen + 1 end,
    })
  ]])
  advance()
  eq(child.wait_for('_G.seen == 2'), true)
  eq(icon(), '⏸')
end

T['progress bars']['hold until OSC 7501 arrives'] = function()
  start_term(
    progress('1;50')
      .. '; read x; '
      .. osc('state=working')
      .. '; '
      .. progress('2')
      .. '; sleep 30'
  )
  wait_icon('◑')
  advance()
  wait_icon('∿')
  eq(is_agent(), true)
end

T['progress bars']['give way to report_buf'] = function()
  start_term(progress('1;50') .. '; sleep 30')
  wait_icon('◑')
  eq(child.lua_get([[PlexTerm.report_buf(_G.term_buf, { state = 'done' })]]), true)
  eq(icon(), '●')
end

T['progress bars']['notify paused and error once each'] = function()
  child.lua([[
    _G.notified = {}
    vim.notify = function(msg) table.insert(_G.notified, msg) end
  ]])
  start_term(
    progress('4;10')
      .. '; '
      .. progress('4;20')
      .. '; read x; '
      .. progress('2;30')
      .. '; '
      .. progress('2;40')
      .. '; sleep 30'
  )
  wait_icon('⏸')
  advance()
  wait_icon('⊘')
  local name = child.lua_get(
    [[vim.fn.fnamemodify(vim.api.nvim_buf_get_name(_G.term_buf), ':t')]]
  )
  eq(
    child.lua_get('_G.notified'),
    { name .. ' is paused.', name .. ' has errored.' }
  )
end

-- Statuses reported by buffer, e.g. by a task runner

T['ignores reports once the terminal sends OSC 7501 itself'] = function()
  start_term(osc('state=working') .. '; sleep 30')
  wait_icon('∿')
  eq(child.lua_get([[PlexTerm.report_buf(_G.term_buf, { state = 'done' })]]), false)
  eq(icon(), '∿')
end

T['takes a status by buffer after the job has exited'] = function()
  start_term('exit 4')
  eq(child.wait_for('_G.closed'), true)
  eq(
    child.lua_get(
      [[PlexTerm.report_buf(_G.term_buf, { state = 'error', msg = 'exit 4', app = 'nvim-run' })]]
    ),
    true
  )
  eq(icon(), '⊘')
  eq(status().msg, 'exit 4')
  -- an exited terminal is not an agent
  eq(is_agent(), false)
end

T['does not notify for a terminal nvim-run marked as its own'] = function()
  start_term('sleep 30')
  child.lua([[
    _G.notified = {}
    vim.notify = function(msg) table.insert(_G.notified, msg) end
    vim.b[_G.term_buf].nvim_run = { argv = { 'make' } }
  ]])
  child.lua(
    -- the marker alone decides, whoever reports
    [[PlexTerm.report_buf(_G.term_buf, { state = 'error', msg = 'exit 1' })]]
  )
  eq(icon(), '⊘')
  eq(child.lua_get('#_G.notified'), 0)
  child.lua('vim.b[_G.term_buf].nvim_run = nil')
  child.lua(
    [[PlexTerm.report_buf(_G.term_buf, { state = 'done', app = 'claude-code' })]]
  )
  eq(child.lua_get('#_G.notified'), 1)
end

T['report_buf ignores a buffer that is not a terminal'] = function()
  child.lua([[require('plex.term').setup()]])
  eq(
    child.lua_get(
      [[PlexTerm.report_buf(vim.api.nvim_get_current_buf(), { state = 'done' })]]
    ),
    false
  )
end

T['statuses are copies'] = function()
  start_term(osc('state=working') .. '; sleep 30')
  wait_icon('∿')
  child.lua([[
    PlexTerm.statuses()[_G.term_buf].state = 'done'
    PlexTerm.get_status(_G.term_buf).state = 'done'
    PlexTerm.get_editor_icon().state = 'done'
  ]])
  eq(status().state, 'working')
  eq(icon(), '∿')
end

return T
