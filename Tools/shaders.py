# Turns the folder of faster shaders (Sources/GameLibrary/Shaders) into C text for swaps.h.
#   python3 -I Tools/shaders.py Sources/GameLibrary/Shaders build/work/swaps_files.h
# common.metal stands before every *.metal file. A file that is not well-formed is left out and named on the output (one line each); the rest goes on.
#   <name>.metal   line 1 "// replaces <full name of the game's shader>", line 2 if wanted "// math: relaxed" (the default) or "// math: fast", and a function with exactly that name.
#   <name>.patch   line 1 "; patches <full name>", then blocks: a line "<<<<<<<", the old lines, a line "=======", the new lines, a line ">>>>>>>".
#                  Between the blocks: only empty lines and lines that begin with ";".
import os, re, sys

NAME = r'(?:ps|vs|cs|hs|ds|gs)_[0-9a-f]{8}_[0-9a-f]{40}'

def text(path):
    with open(path, encoding='utf-8') as f: s = f.read().replace('\r\n', '\n')
    if '\0' in s: raise ValueError('it holds a zero byte')
    return s if s.endswith('\n') else s + '\n'

def quoted(s): # C text, one line per line; a question mark is escaped because of C's old trigraphs
    out = []
    for line in s.splitlines(True):
        b = ''.join({'\\': '\\\\', '"': '\\"', '\n': '\\n', '\t': '\\t', '?': '\\?'}.get(chr(c)) or (chr(c) if 32 <= c < 127 else '\\%03o' % c) for c in line.encode())
        out.append('"' + b + '"')
    return '\n  '.join(out) or '""'

def metal(s):
    lines = s.split('\n'); m = re.fullmatch(r'// replaces (' + NAME + r')\s*', lines[0])
    if not m: raise ValueError('line 1 must be "// replaces <full name of the shader>"')
    math = re.fullmatch(r'//\s*math:\s*(\S+)\s*', lines[1]) if len(lines) > 1 else None
    if math and math[1] not in ('relaxed', 'fast'): raise ValueError('"math: %s" is not known, only relaxed and fast' % math[1])
    if not re.search(r'\b' + m[1] + r'\s*\(', re.sub(r'//[^\n]*|/\*.*?\*/', ' ', s, flags=re.S)): raise ValueError('there is no function ' + m[1])
    return m[1], bool(math and math[1] == 'fast')

def patch(s):
    lines = s.split('\n')[:-1]; m = re.fullmatch(r'; patches (' + NAME + r')\s*', lines[0] if lines else '')
    if not m: raise ValueError('line 1 must be "; patches <full name of the shader>"')
    blocks, where, old, new = [], 0, [], [] # where: 0 between blocks, 1 in the old lines, 2 in the new lines
    for i, line in enumerate(lines[1:], 2):
        mark = line.rstrip()
        if mark == '<<<<<<<' and where == 0: where, old, new = 1, [], []
        elif mark == '=======' and where == 1: where = 2
        elif mark == '>>>>>>>' and where == 2:
            if not any(x.strip() for x in old): raise ValueError('line %d: a block without old lines' % i)
            blocks.append(tuple(''.join(x + '\n' for x in part) for part in (old, new))); where = 0
        elif mark in ('<<<<<<<', '=======', '>>>>>>>'): raise ValueError('line %d: "%s" is not expected here' % (i, mark))
        elif where: (old if where == 1 else new).append(line)
        elif mark and not mark.startswith(';'): raise ValueError('line %d: text outside of the blocks' % i)
    if where: raise ValueError('the last block has no end')
    if not blocks: raise ValueError('it has no blocks')
    return m[1], blocks

def main(folder, to):
    entries, texts, seen, left = [], [], {}, []
    files = sorted(f for f in os.listdir(folder) if f.endswith(('.metal', '.patch')) and not f.startswith('.') and f != 'common.metal')
    for f in files:
        name, kind = os.path.splitext(f)
        try:
            if not re.fullmatch(r'[A-Za-z0-9_-]{1,60}', name): raise ValueError('its name may hold only letters, digits, - and _')
            s = text(os.path.join(folder, f)); shader, rest = metal(s) if kind == '.metal' else patch(s)
            if (kind, shader) in seen: raise ValueError('%s is for the same shader' % seen[kind, shader])
            seen[kind, shader] = f; n = len(entries)
            if kind == '.metal': entries.append('{.name = "%s", .shader = "%s", .fast = %d, .source = swapsText%d}' % (name, shader, rest, n)); texts.append('static const char swapsText%d[] =\n  %s;' % (n, quoted(s)))
            else: entries.append('{.name = "%s", .shader = "%s", .many = %d, .lines = swapsText%d}' % (name, shader, len(rest), n)); texts.append('static const SwapsLines swapsText%d[] = {%s};' % (n, ',\n '.join('{%s,\n  %s}' % (quoted(a), quoted(b)) for a, b in rest)))
        except (ValueError, OSError) as e: left.append('the shader file %s is left out: %s' % (f, e))
    try: common = text(os.path.join(folder, 'common.metal'))
    except (ValueError, OSError) as e: common = '#include <metal_stdlib>\nusing namespace metal;\n'; left.append('common.metal: %s' % e)
    out = ['// Made by Tools/shaders.py out of Sources/GameLibrary/Shaders. Changes belong there.', 'static const char swapsCommon[] =\n  %s;' % quoted(common), *texts,
           '#define SWAPS_FILES %d' % len(entries), 'static SwapsFile swapsFiles[SWAPS_FILES + 1] = {\n  %s{0}};' % ''.join(e + ',\n  ' for e in entries)]
    with open(to, 'w', encoding='ascii') as h: h.write('\n'.join(out) + '\n')
    for line in left: print(line)

if __name__ == '__main__':
    if len(sys.argv) != 3: sys.exit('usage: shaders.py <folder with the shaders> <header to write>')
    main(sys.argv[1], sys.argv[2])
