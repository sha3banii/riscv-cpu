"""Summary of signoff_sta.sh; exit 1 if wires are missing from the timing."""
import re, sys

out, period = sys.argv[1], float(sys.argv[2])
bad = 0
for c in "ss_n40C_1v60", "ss_100C_1v60", "tt_025C_1v80", "ff_n40C_1v95":
    s = open(f"{out}/{c}.txt").read()
    if not s.rstrip().endswith("DONE"):
        print(c, "did not finish:", s[-300:]); bad = 1; continue
    nf = len(re.findall(r"(?:net|pin|instance) \S+ not found", s))
    un = [l.split()[0] for l in s.split("ANNOTATION")[1].splitlines() if re.match(r" \S+/\S+", l)]
    lim = s.split("LIMITS")[1]
    slew, cap = (len(re.findall("VIOL", p)) for p in (lim.split("max cap")[0], "".join(lim.split("max cap")[1:])))
    for tag in "RESULT", "AFTER_ECO":
        m = re.search(tag + r" setup (\S+) tns (\S+) hold (\S+) holdtns (\S+)", s)
        if m:
            su, tns, ho, htns = map(float, m.groups())
            smin = f"{period - su:.2f}ns" if su < 0 else f"<{period}ns"
            print(f"{c:13} {tag:9} min period {smin:8} setup {su:7.3f} ({tns:8.1f}) hold {ho:7.3f} ({htns:7.2f}) slew {slew} cap {cap} no wire {len(un)} not found {nf}")
    if un: print("   e.g.", un[:4])
    bad |= bool(nf)
sys.exit(bad)
