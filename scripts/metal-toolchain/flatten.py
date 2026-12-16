"""Flatten one Metal translation unit into a single source string.

The OS runtime compiler (MTLDevice newLibraryWithSource) has no include path, so
every quoted include is inlined in place. <metal_*> system headers are left to the
compiler. #pragma once becomes an include guard, which keeps the preprocessor
semantics of the original translation unit exactly.
"""
import re
from functools import lru_cache
from pathlib import Path

INCLUDE = re.compile(r'^\s*#\s*include\s*([<"])([^>"]+)[>"]')
PRAGMA_ONCE = re.compile(r"^\s*#\s*pragma\s+once\b")


def flatten(source, include_dirs):
    """Return (flattened source, sorted list of every file it read)."""
    include_dirs = [Path(d) for d in include_dirs]
    guards = {}
    visited = set()

    def resolve(name, here, quoted):
        candidates = ([here / name] if quoted else []) + [d / name for d in include_dirs]
        for c in candidates:
            if c.is_file():
                return c.resolve()
        return None

    @lru_cache(maxsize=None)
    def expand(path):
        visited.add(path)
        lines = path.read_text().splitlines()
        once = any(PRAGMA_ONCE.match(l) for l in lines)
        out = []
        if once:
            g = guards.setdefault(path, f"OMLX_METAL_JIT_ONCE_{len(guards)}")
            out += [f"#ifndef {g}", f"#define {g}"]
        out.append(f'#line 1 "{path}"')
        for n, line in enumerate(lines, 1):
            if PRAGMA_ONCE.match(line):
                out.append("")
                continue
            m = INCLUDE.match(line)
            target = None
            if m and not m.group(2).startswith("metal_"):
                target = resolve(m.group(2), path.parent, m.group(1) == '"')
                if target is None and m.group(1) == '"':
                    raise FileNotFoundError(f"{path}:{n}: cannot resolve {m.group(2)}")
            if target is None:
                out.append(line)
                continue
            out.append(expand(target))
            out.append(f'#line {n + 1} "{path}"')
        if once:
            out.append(f"#endif // {g}")
        return "\n".join(out)

    text = expand(Path(source).resolve()) + "\n"
    return text, sorted(str(p) for p in visited)
