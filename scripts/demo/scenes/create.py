COLS, ROWS = 140, 18
CMD = ['nvim', 'src/index.ts']
STEPS = [
  ('sleep', 1.5), ('type', ' ew'), ('sleep', 2.0),
  ('type', 'Go'), ('sleep', 0.3), ('type', 'navbar/fix the navbar on mobile'), ('sleep', 0.5),
  ('keys', '\x1b'), ('sleep', 0.8), ('type', '='), ('sleep', 1.5), ('type', 'y'),
  ('sleep', 8.0),
  ('type', '3G'), ('sleep', 0.8), ('type', 'l'), ('sleep', 2.5), ('keys', '\r'), ('sleep', 4.0),
]
