# First step of making Resources/names.bin: python3 -I unpack.py <folder with the downloaded files> <empty folder for the raw data>
# The downloaded files are numpy archives of the MaaPetit project (AGPL-3.0, https://github.com/architect9331/MaaPetit). Only pictures, names and
# numbers are read, nothing in them is ever run. Where they come from: SOURCES.md. The second step is pack.swift.
import glob, json, os, struct, sys, unicodedata
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from npz import arrays, text
D, R = sys.argv[1] + '/', sys.argv[2] + '/'
os.makedirs(R, exist_ok=True)
def save(name, data, about): open(R + name + '.bin', 'wb').write(data); json.dump(about, open(R + name + '.json', 'w'), ensure_ascii=False)
old, more = [], []
[living] = glob.glob(D + 'living-icons-*.npz') # exactly one
a = arrays(living); names = text(a['names']); pictures, ends, section = bytes(a['pictures'][3]), list(struct.unpack('<%dq' % len(names), a['ends'][3])), list(a['section'][3]) # furniture, clothes and, new in this one, the other items; each picture is a small WebP file
for f in sorted(glob.glob(D + 'corrections/*.png')): # single pictures, the file's name is the item's. One that is there already is replaced
    name, data = unicodedata.normalize('NFC', os.path.basename(f)[:-4]), open(f, 'rb').read()
    more.append(name)
    kind = section[names.index(name)] if name in names else 2 # it stays where it was
    if name in names: names[names.index(name)] = name + ' (old)'; old.append(name + ' (old)')
    pictures += data; ends.append(len(pictures)); section.append(kind); names.append(name)
for n in old: # taken out, with its picture
    i = names.index(n); start = ends[i - 1] if i else 0; long = ends[i] - start; pictures = pictures[:start] + pictures[ends[i]:]; ends = ends[:i] + [e - long for e in ends[i + 1:]]; del names[i], section[i]
save('living', pictures, dict(names=names, ends=ends, section=section, more=more))
for file, short in (('cuisine_ingredient_icons', 'ing'), ('cuisine_dish_icons', 'dish'), ('flower_inventory', 'flower')):
    a = arrays(D + file + '.npz'); save(short, a['icons'][3], dict(names=text(a['names']), shape=a['icons'][1]))
a = arrays(D + 'flower_ui.npz'); save('digits', a['digits'][3], dict(digits=struct.unpack('<%di' % a['labels'][1][0], a['labels'][3]), shape=a['digits'][1]))
items = json.load(open(D + 'material_prices.json'))['items']; json.dump({i['name']: [i['category'], i['quality']] for i in items}, open(R + 'quality.json', 'w'), ensure_ascii=False)
print('unpacked', len(names), 'items')
