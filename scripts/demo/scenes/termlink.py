COLS, ROWS = 100, 14
CMD = ['nvim', 'src/index.ts']
STEPS = [
  ('sleep', 1.2),
  ('typef', ':terminal ls -l --hyperlink=always --color=always src/routes src/auth'), ('keys', '\r'), ('sleep', 1.5),
  ('keys', '\x1c\x0e'), ('sleep', 0.5), ('type', '/session'), ('keys', '\r'), ('sleep', 1.2), ('type', 'gf'), ('sleep', 2.5),
  ('keys', '\x0f'), ('sleep', 2.0),
]
