# Turns the lists of numbers of the water shaders (Sources/GameLibrary/Water) into C text for water.h.
#   python3 -I Tools/water.py Sources/GameLibrary/Water build/work/water_files.h
# One that is not well-formed is left out and named on the output; the rest goes on.
#   <name>.numbers   which of the game's constants belong to the material:
#       ; numbers <full name of the game's shader>
#       text <length> <CRC-32>             of the function as DXMT writes it. The lists below fit this text and no other
#       <value> <kind> <block> <row> <components>    "%value = load": f a number, i a whole one, F and I four of them; the components in use as bits
#       row <block> <row> <components that may be written in> <those of them that decide about whole branches> <those that are only compared as whole numbers>
#       divides <block> <row> <component>  the shader divides by it: it is written in only if it is not zero
#       apart <block> <row> <component> <block> <row> <component>   the shader divides by their difference: they are written in only if they are clearly apart
#     Numbers that have a say in where a reflected ray runs, or where the depth behind the water is looked up, are left out: they stay reads, so the chip meets exactly what
#     it meets with the game's own program.
#   <name>.patch     if there is one: like the files in Sources/GameLibrary/Shaders, and used in the place of the patch there, with one look at the notes about the depth in front of the ray (see water.h). Line 2:
#       ; notes depth <n> sampler <n> pixel <n> near <n> far <n>    where the depth picture and its sampler stand in the shader's table (bytes); the rows of block 0 with the size of a pixel, the numbers that make a distance of a depth, the reach of a ray
import importlib.util, os, re, sys
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location('shaders', os.path.join(os.path.dirname(os.path.abspath(__file__)), 'shaders.py')); shaders = importlib.util.module_from_spec(spec); spec.loader.exec_module(shaders)

def numbers(s):
    lines = s.split('\n')[:-1]; form = [r'; numbers (' + shaders.NAME + ')', r'text (\d{3,8}) ([0-9a-f]{8})']
    head = [re.fullmatch(p, l) for p, l in zip(form, lines)]
    if len(head) != 2 or not all(head): raise ValueError('its first two lines are not as they should be')
    loads, rows, ends = [], {}, []
    def place(b, r, c): # of a number: its row in the list, its component
        row = rows.get((int(b), int(r)))
        if not row or not row[1] >> int(c) & 1: raise ValueError('the number %s.%s.%s is not in the list of rows' % (b, r, c))
        return row[0], int(c)
    for i, l in enumerate(lines[2:], 3):
        a, b = re.fullmatch(r'(\d+) ([fiFI]) (\d) (\d+) ([1-9a-f])', l), re.fullmatch(r'row (\d) (\d+) ([1-9a-f]) ([0-9a-f]) ([0-9a-f])', l)
        c, d = re.fullmatch(r'divides (\d) (\d+) ([0-3])', l), re.fullmatch(r'apart (\d) (\d+) ([0-3]) (\d) (\d+) ([0-3])', l)
        if b: rows[int(b[1]), int(b[2])] = (len(rows), int(b[3], 16), int(b[4], 16), int(b[5], 16))
        elif a and not rows: loads.append((int(a[1]), a[2], (int(a[3]), int(a[4])), int(a[5], 16)))
        elif c: ends.append(place(*c.groups()) + (255, 0))
        elif d: ends.append(place(*d.groups()[:3]) + place(*d.groups()[3:]))
        else: raise ValueError('line %d is not as it should be' % i)
    if not loads or len(loads) > 400 or len(rows) > 96 or list(rows) != sorted(rows): raise ValueError('too many numbers, or not in order')
    for value, kind, row, used in loads:
        if row not in rows or not used & rows[row][1] or (kind in 'fi' and used not in (1, 2, 4, 8)) or value > 65535 or row[1] > 4095: raise ValueError('the number %%%d is not in the list of rows' % value)
    return head, loads, rows, ends

def notes(s, shader): # the patch as C text, the four places
    name, blocks = shaders.patch(s); m = re.fullmatch(r'; notes depth (\d{1,4}) sampler (\d{1,4}) pixel (\d{1,4}) near (\d{1,4}) far (\d{1,4})', s.split('\n')[1])
    if name != shader: raise ValueError('it is for another shader')
    if not m or int(m[1]) % 8 or int(m[2]) % 8 or max(int(x) for x in m.groups()) > 4095: raise ValueError('its second line is not as it should be')
    return ',\n '.join('{%s,\n  %s}' % (shaders.quoted(a), shaders.quoted(b)) for a, b in blocks), len(blocks), m.groups()

def main(folder, to):
    out, files, left = ['// Made by Tools/water.py out of Sources/GameLibrary/Water. Changes belong there.'], [], []
    for f in sorted(f for f in os.listdir(folder) if f.endswith('.numbers') and not f.startswith('.')):
        name = f[:-8]
        try:
            if not re.fullmatch(r'[A-Za-z0-9_-]{1,60}', name): raise ValueError('its name may hold only letters, digits, - and _')
            head, loads, rows, ends = numbers(shaders.text(os.path.join(folder, f))); n = len(files)
            out.append('static const WaterLoad waterLoad%d[] = {%s};' % (n, ', '.join("{%d, %d, '%s', %d}" % (v, rows[r][0], k, u) for v, k, r, u in loads)))
            out.append('static const WaterRow waterRow%d[] = {%s};' % (n, ', '.join('{%d, %d, %d, %d, %d}' % (r[1], r[0], u, d, w) for r, (_, u, d, w) in rows.items())))
            out.append('static const WaterEnds waterEnds%d[] = {%s};' % (n, ', '.join('{%d, %d, %d, %d}' % e for e in ends + [(255, 0, 255, 0)])))
            gate = ''; look = os.path.join(folder, name + '.patch')
            if os.path.exists(look):
                try:
                    lines, many, at = notes(shaders.text(look), head[0][1]); gate = ', .gate = &waterGate%d' % n
                    out.append('static const SwapsLines waterLook%d[] = {%s};' % (n, lines))
                    out.append('static const WaterGate waterGate%d = {.patch = {.name = "%s", .shader = "%s", .many = %d, .lines = waterLook%d}, .depth = %s, .sampler = %s, .pixel = %s, .near = %s, .far = %s};' % ((n, name, head[0][1], many, n) + at))
                except (ValueError, OSError) as e: left.append('the look at the notes %s.patch is left out: %s' % (name, e))
            files.append('{.name = "%s", .shader = "%s", .length = %s, .sum = 0x%su, .loads = %d, .rows = %d, .ends = %d, .load = waterLoad%d, .row = waterRow%d, .end = waterEnds%d%s}' % (name, head[0][1], head[1][1], head[1][2], len(loads), len(rows), len(ends), n, n, n, gate))
        except (ValueError, OSError) as e: left.append('the list of numbers %s is left out: %s' % (f, e))
    out += ['#define WATER_FILES %d' % len(files), 'static const WaterFile waterFiles[WATER_FILES + 1] = {\n  %s{0}};' % ''.join(f + ',\n  ' for f in files)]
    with open(to, 'w', encoding='ascii') as h: h.write('\n'.join(out) + '\n')
    for line in left: print(line)

if __name__ == '__main__':
    if len(sys.argv) != 3: sys.exit('usage: water.py <folder with the lists of numbers> <header to write>')
    main(sys.argv[1], sys.argv[2])
