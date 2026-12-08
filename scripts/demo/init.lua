-- Demo config for the README recordings
vim.opt.rtp:prepend(vim.env.PLEX_REPO)
vim.opt.rtp:append(vim.env.PLEX_REPO .. '/deps/mini.nvim')
vim.g.mapleader = ' '
vim.o.termguicolors = true
vim.o.showtabline = 2
vim.o.laststatus = 3
vim.o.number = true
vim.o.shortmess = vim.o.shortmess .. 'I'
vim.o.swapfile = false

require('plex.projects').setup({ workspace_dir = vim.env.HOME .. '/workspaces' })
require('plex.term').setup()
require('plex.termlink').setup()
require('plex.agents').setup({ agent_cmd = { 'agent' } })

require('mini.notify').setup({ lsp_progress = { enable = false } })
vim.notify = MiniNotify.make_notify()
require('mini.statusline').setup()
require('mini.tabline').setup({
  format = function(buf_id, label)
    -- terminals: the title the agent sets, not the long term:// name
    local title = vim.b[buf_id].term_title
    if vim.bo[buf_id].buftype == 'terminal' and title then label = title end
    local icon = PlexTerm.get_icon(buf_id)
    return MiniTabline.default_format(buf_id, label) .. (icon and icon .. ' ' or '')
  end,
})

local explorer = require('plex.explorer')
vim.keymap.set('n', '<Leader>ep', explorer.open, { desc = 'Projects' })
vim.keymap.set('n', '<Leader>ew', explorer.open_workspaces, { desc = 'Workspaces' })
vim.keymap.set('n', '<Leader>ea', explorer.open_agents, { desc = 'Agents' })
