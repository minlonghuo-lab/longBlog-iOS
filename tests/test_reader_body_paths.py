"""Exercise the reader's compiled path check on canonical file paths."""
import ctypes
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

SRC = Path(__file__).resolve().parents[1] / 'src'

class ReaderBodyPaths(unittest.TestCase):
    def test_store_layouts_and_root_boundary(self):
        with tempfile.TemporaryDirectory() as d:
            lib = Path(d) / 'check.so'
            subprocess.run(['cc', '-shared', '-fPIC', '-I', str(SRC), '-x', 'c', '-', '-o', str(lib)], input='#include "LBReaderBodyPath.h"\nint check(const char*r,const char*f){return LBReaderBodyInsideRoot(r,f);}', text=True, check=True)
            check = ctypes.CDLL(str(lib)).check
            check.argtypes = [ctypes.c_char_p, ctypes.c_char_p]
            root = Path(d) / 'longNotes'
            for rel, expected in [('id.md', 1), ('已发布/文章_id/index.md', 1), ('草稿/草稿_id/index.md', 1), ('../longNotes-copy/id.md', 0), ('.', 0)]:
                self.assertEqual(check(os.fsencode(root.resolve()), os.fsencode((root / rel).resolve())), expected, rel)
            root.mkdir(); (root/'escape').symlink_to(Path(d))
            self.assertFalse(check(os.fsencode(root.resolve()), os.fsencode((root/'escape'/'outside.md').resolve())))
            self.assertFalse(check(os.fsencode(root), None))
