"""Prints why the app stopped in the simulator: exception and the top of the stopped thread. No app data."""
import glob, json, os
for f in sorted(glob.glob(os.path.expanduser("~/Library/Logs/DiagnosticReports/Switchback*.ips")))[-3:]:
    try:
        d = json.loads(open(f).read().split("\n", 1)[1])
    except Exception as e:
        print("CRASH unreadable", type(e).__name__); continue
    img = d.get("usedImages", [])
    def show(fr): return [f"{img[x['imageIndex']].get('name')} {x.get('symbol', '?')[:110]} {x.get('sourceFile', '')}:{x.get('sourceLine', '')}" for x in fr]
    print("CRASH", os.path.basename(f), d.get("exception", {}).get("type"), d.get("termination", {}).get("indicator"), str(d.get("asi", ""))[:600])
    for s in show(d.get("lastExceptionBacktrace", [])[:14]): print("  EXC", s)
    t = next((t for t in d.get("threads", []) if t.get("triggered")), {})
    for s in show(t.get("frames", [])[:16]): print("  TOP", s)
