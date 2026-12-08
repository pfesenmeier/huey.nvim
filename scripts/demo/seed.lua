local P, A = PlexProjects, PlexAgents
local seed = {
  { 'webapp', 'login', 'fix the login bug' },
  { 'webapp', 'signup', 'add an email check to signup' },
  { 'webapp', 'tests', 'write tests for the session store' },
  { 'api', 'default', 'update the readme' },
  { 'api', 'rate-limit', 'add rate limiting to the public routes' },
}
for _, s in ipairs(seed) do
  if s[2] ~= 'default' then P.add_workspace(s[1], s[2]) end
end
for _, s in ipairs(seed) do
  local addr = P.ensure(s[1], s[2])
  A.add(addr, s[3])
end
-- Let every agent reach the state it stays in
vim.wait(9000, function() return false end)
vim.cmd('qa!')
