COLS, ROWS = 140, 18
CMD = ['nvim', 'src/index.ts']
STEPS = [
  ('sleep', 1.5), ('type', ' ep'), ('sleep', 2.5),   # projects
  ('type', 'l'), ('sleep', 2.5),                     # workspaces of webapp
  ('type', 'j'), ('sleep', 0.6), ('type', 'l'), ('sleep', 3.0),  # agents in login
  ('type', 'h'), ('sleep', 0.8), ('type', 'h'), ('sleep', 0.8),
  ('keys', '\t'), ('sleep', 3.5),                    # agents of every project
  ('type', 'jj'), ('sleep', 0.8), ('keys', '\r'), ('sleep', 3.5),  # jump to its terminal
]
