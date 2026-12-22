"""Every piece of our metal over an SRAM must sit on the right pin.

Magic's DRC and extraction only see CF_SRAM_1024x32's LEF abstract, whose metal-2
obstruction covers its own pins, so they flag every connection and could not tell
a good one from a short; KLayout's DRC sees the real layout but merged (touching)
metal is legal there. This check uses the real macro GDS:
  1. our met1/met2/met3 over a macro, minus the macro's own pin shapes (LEF),
     must not touch any other macro metal of that layer;
  2. for met2 supplies, the pin's supply must be the one our strap carries.
     Straps are identified from the DEF (met4 stripes of vccd1/vssd1);
  3. no piece of our met2 touches two different supplies' pins.
Also reports merged-met2 holes under 0.14um2 (rule m2.7) at the macros.

Usage: klayout -b -r check_macro_contacts.py -rd run=<run dir> -rd here=<this dir>
       (exit 1 on a finding; -rd plant=1 plants errors that must be found)
"""
import glob, re, sys
import pya
run = globals()["run"]
here = globals().get("here", ".")
MACRO = "CF_SRAM_1024x32"
LAYER = {"met1": (68, 20), "met2": (69, 20), "met3": (70, 20)}
ly = pya.Layout(); ly.read(sorted(glob.glob(run + "/*-magic-streamout/user_project_wrapper.gds"))[-1])
top = ly.top_cell(); dbu = ly.dbu
mc = [c for c in ly.each_cell() if c.name == MACRO][0]
lef = open(here + "/../cf_sram/vendor/lef/%s.lef" % MACRO).read()
pins = {}
for m in re.finditer(r"PIN (\S+)\n(.*?)END \1", lef, re.S):
    lay = None
    for a, b in re.findall(r"LAYER (\w+) ;|RECT ([\d. -]+)", m[2]):
        if a: lay = a
        else: pins.setdefault(lay, []).append((m[1], pya.DBox(*map(float, b.split())).to_itype(dbu)))
SUP = {"vgnd": "vssd1", "vnb": "vssd1", "vpwra": "vccd1", "vpwrp": "vccd1", "vpwrm": "vccd1", "vpb": "vccd1"}
d = open(glob.glob(run + "/*fillinsertion/user_project_wrapper.def")[0]).read()
s = d[d.index("SPECIALNETS"):d.index("END SPECIALNETS")]
straps = {}
for n in re.split(r"\n\s*- ", s)[1:]:
    r = pya.Region()
    for m in re.finditer(r"met4 (\d+) \+ SHAPE STRIPE \( (-?\d+) (-?\d+) \) \( (-?\d+|\*) (-?\d+|\*) \)", n):
        w, x, y0, y1 = int(m[1]), int(m[2]), int(m[3]), m[5]
        if y1 != "*": r.insert(pya.DBox((x - w/2)/1000, y0/1000, (x + w/2)/1000, int(y1)/1000).to_itype(dbu))
    straps[n.split()[0]] = r
if globals().get("plant"):   # self-test: swap the supplies, and lay metal 2 across one macro
    straps["vccd1"], straps["vssd1"] = straps["vssd1"], straps["vccd1"]
    top.shapes(ly.layer(69, 20)).insert(pya.DBox(700, 500, 701, 520))
insts = []
def walk(cell, t):
    for i in cell.each_inst():
        for a in i.cell_inst.each_trans() if i.is_regular_array() else [i.trans]:
            if i.cell.name == MACRO: insts.append(t * a)
walk(top, pya.Trans())
print(len(insts), "macros; dbu", dbu, "; straps", {k: v.count() for k, v in straps.items() if k in ("vccd1", "vssd1")})
bad = 0; contacts = 0
mreg = {l: pya.Region(mc.begin_shapes_rec(ly.layer(*n))).merged() for l, n in LAYER.items()}
print("macro metal polygons", {l: r.count() for l, r in mreg.items()})
for t in insts:
    box = t * pya.Box(0, 0, int(387.87/dbu), int(306.775/dbu))
    for l, n in LAYER.items():
        it = pya.RecursiveShapeIterator(ly, top, ly.layer(*n), box, True)
        it.unselect_cells([mc.cell_index()])
        ours = pya.Region(it).merged() & pya.Region(box)
        pinr = pya.Region([t * b for _, b in pins.get(l, [])])
        other = (mreg[l].transformed(t) - pinr)
        hit = (ours - pinr).interacting(other) & (ours - pinr)
        # metal we add beside a pin may only touch the macro's metal through that pin
        real = hit & other
        if not real.is_empty():
            bad += real.count(); print("OVERLAP", l, t, real.count(), [str(p.bbox().to_dtype(dbu)) for _, p in zip(range(3), real.each())])
        if l == "met2":
            groups = {}
            for name, b in pins["met2"]:
                groups.setdefault(SUP.get(name, name), pya.Region()).insert(t * b)
            for a in groups:
                for c2 in groups:
                    if a < c2:
                        sh = ours.interacting(groups[a]).interacting(groups[c2])
                        if not sh.is_empty() and {a, c2} != {"vpwrac", "vpwrpc"}:   # both tied high
                            bad += 1; print("BRIDGE", a, c2, t, [str(p.bbox().to_dtype(dbu)) for _, p in zip(range(2), sh.each())])
            for name, b in pins["met2"]:
                want = SUP.get(name)
                if not want: continue
                c = ours & pya.Region(t * b)
                contacts += c.count()
                wrong = c.interacting(straps["vssd1" if want == "vccd1" else "vccd1"])
                on = c.interacting(straps[want])
                if not wrong.is_empty() or on.count() != c.count():
                    bad += 1; print("WRONG SUPPLY", name, t, c.count(), on.count(), wrong.count())
holes = 0
allm2 = pya.Region(top.begin_shapes_rec(ly.layer(69, 20))); near = pya.Region([(t * pya.Box(0, 0, 387870, 306775).to_dtype(0.001).to_itype(dbu)).enlarged(2000, 2000) for t in insts])
h = (allm2 & near).merged().holes(); small = [p for p in h.each() if p.area() * dbu * dbu < 0.14]
print("merged met2 holes under 0.14um2 at the macros:", len(small), [str(p.bbox().to_dtype(dbu)) for p in small[:4]])
print("supply contacts checked:", contacts, " findings:", bad)
sys.exit(1 if bad else 0)
