COLS, ROWS = 120, 16
CMD = ['nvim', 'src/index.ts']
STEPS = [
  ('sleep', 1.2),
  ('typef', ":lua PlexAgents.add(nil, 'update the docs')"), ('keys', '\r'), ('sleep', 0.6),
  ('typef', ":lua PlexAgents.add(nil, 'fix the login bug')"), ('keys', '\r'),
  ('sleep', 9.0),
  ('type', ':b3'), ('keys', '\r'), ('sleep', 3.0),
]
