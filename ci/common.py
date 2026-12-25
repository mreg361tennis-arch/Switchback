"""Read-only helpers for the state trail data audit. Prints counts, field names and terms; saves nothing."""
import json, re, time, urllib.parse, urllib.request
UA = "Switchback-hiking-app/0.7 (personal use; https://github.com/mreg361tennis-arch/Switchback)"
def get(url, params=None, timeout=40, post=False):
    q = urllib.parse.urlencode(params) if params else None
    if q and not post: url += ("&" if "?" in url else "?") + q
    req = urllib.request.Request(url, data=q.encode() if (q and post) else None, headers={"User-Agent": UA})
    with urllib.request.urlopen(req, timeout=timeout) as r: return r.read()
def jget(url, params=None, timeout=40, post=False):
    p = dict(params or {}); p.setdefault("f", "json")
    j = json.loads(get(url, p, timeout, post).decode("utf-8", "replace"))
    if isinstance(j, dict) and j.get("error"): raise RuntimeError(str(j["error"])[:160])
    return j
def text(h): return " ".join(re.sub(r"<[^>]+>", " ", h or "").replace("&nbsp;", " ").replace("&amp;", "&").split())
def day(ms): return time.strftime("%Y-%m-%d", time.gmtime(ms / 1000)) if ms else "-"
