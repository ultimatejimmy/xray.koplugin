"""Answers docs/model-cases.json with a program of its own, written from docs/model-cases.md alone.
A trial that the file is enough for somebody who has never seen the plugin. python check_cases.py"""
import json, os, re, sys
from functools import cmp_to_key

D = json.load(open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "model-cases.json"), encoding="utf-8"))
RULES = D["rules"]
RANK = {s: i for i, s in enumerate(RULES["sources"])}
FIXED = set(RULES["fixed_fields"])
fold = lambda t: "".join("i" if c == "İ" else c.lower() for c in t.strip(" \t\r\n\v\f"))

class View:
    def __init__(self, rows, at):
        self.r, self.at = rows, at
        books = {b["id"]: b for b in rows.get("book", [])}
        reading = {x["story_id"]: (x["chapter"], x["at"]) for x in rows.get("reading", [])}
        stories = {s["id"]: s for s in rows["story"]}
        here = stories[at["story"]]; hb = books[here["book_id"]]
        self.limit, self.scopes, self.order = {}, {}, {}
        for sid, s in stories.items():
            b = books[s["book_id"]]; series = hb.get("series_id") and b.get("series_id") == hb.get("series_id")
            if sid == at["story"]: self.limit[sid] = (9e9, 1) if at.get("whole") else (at["chapter"], at["at"])
            elif s["book_id"] == here["book_id"]:
                if sid in reading: self.limit[sid], self.scopes[sid] = reading[sid], {"book", "series", "library"}
            elif series:
                if b["series_number"] < hb["series_number"]: self.limit[sid] = (9e9, 1)
            elif sid in reading: self.limit[sid], self.scopes[sid] = reading[sid], {"library"}
            self.order[sid] = (3 if sid == at["story"] else 2 if series else 1 if s["book_id"] == here["book_id"] else 0, b.get("series_number", 0), s["number"])
        self.scope = {e["id"]: e["scope_kind"] for e in rows.get("entity", [])}
        self.withdrawn = {x["subject"] for x in rows.get("decision", []) if x["kind"] == "withdrawn"}
        self.taken = {}
        for x in rows.get("replaces", []): self.taken.setdefault(x["old_id"], []).append(x["new_id"])
        # joined
        self.above, self.parted, self.leaves = {}, [], set()
        for l in self.rows("link"):
            if l["kind"] != "same": continue
            if l["nature"] == "not": self.parted.append((l["from_id"], l["to_id"])); continue
            self.leaves.add(l["from_id"]); a, b = self.one(l["from_id"]), self.one(l["to_id"])
            if a != b: self.above[max(a, b)] = min(a, b)
        self.called = {}
        for n in self.rows("name"):
            if not n.get("named_as") and n["kind"] != "refused": self.called.setdefault(n["entity_id"], set()).add(fold(n["text"]))
        for n in self.rows("name"):
            if n["kind"] == "refused": self.called.get(n["entity_id"], set()).discard(fold(n["text"]))
        self.gone = {self.one(d["subject"]) for d in self.rows("decision") if d["kind"] == "deleted"}
    def place(self, r): return (self.order[r["known_story"]], r["known_chapter"], r["known_at"])
    def made(self, r): return (r["made_on"], r["number"])
    def rows(self, table):
        ends = {"name": ["entity_id"], "fact": ["entity_id"], "link": ["from_id", "to_id"], "event_entity": ["entity_id"]}.get(table)
        def reached(r):
            s = r["known_story"]
            if s not in self.limit or (r["known_chapter"], r["known_at"]) > tuple(self.limit[s]): return False
            return s not in self.scopes or bool(ends) and all(self.scope.get(r.get(e)) in self.scopes[s] for e in ends)
        inside = [r for r in self.r.get(table, []) if reached(r)]; ids = {r["id"] for r in inside}
        return sorted((r for r in inside if r["id"] not in self.withdrawn and not any(n in ids for n in self.taken.get(r["id"], []))), key=lambda r: (self.place(r), self.made(r)))
    def one(self, e):
        while e in self.above: e = self.above[e]
        return e
    def owner(self, r, col="entity_id"):
        e = r.get(col); said = r.get("named_as") and fold(r["named_as"])
        for pair in self.parted if said else []:
            for mine, other in (pair, pair[::-1]):
                if e == mine and self.one(mine) != self.one(other) and said in self.called.get(other, ()) and said not in self.called.get(mine, ()): return self.one(other)
        return self.one(e)
    def names(self, e):
        e = self.one(e)
        if e in self.gone: return []
        rows = [n for n in self.rows("name") if self.owner(n) == e]; refused = {fold(n["text"]) for n in rows if n["kind"] == "refused"} | {fold(d["other"]) for d in self.rows("decision") if d["kind"] == "name_hidden" and self.one(d["subject"]) == e}
        mains = [n for n in rows if n["kind"] == "main"]; main = None
        for n in mains:
            if main is None or (n["entity_id"] in self.leaves, 0) < (main["entity_id"] in self.leaves, 0) or ((n["entity_id"] in self.leaves) == (main["entity_id"] in self.leaves) and RANK[n["source"]] >= RANK[main["source"]]): main = n
        main = main or (rows[0] if rows else None); out, seen = [], set()
        for n in ([main] if main else []) + rows:
            k = fold(n["text"])
            if n is main and not out or (n["kind"] != "refused" and k not in refused and k not in seen): out.append(n["text"]); seen.add(k)
        return out
    def known(self, e): return bool(self.names(e))
    def name(self, e): return (self.names(e) or [None])[0]
    def of(self, e, field): return [f for f in self.rows("fact") if f["field"] == field and self.owner(f) == self.one(e)] if self.known(e) else []
    def fact(self, e, field, story=None, row=False):
        rows = [f for f in self.of(e, field) if not story or f["known_story"] == story]
        key = (lambda f: (RANK[f["source"]], self.place(f), self.made(f))) if field in FIXED else (lambda f: (self.place(f), RANK[f["source"]], self.made(f)))
        return max(rows, key=key)["id" if row else "value"] if rows else None
    def entities(self, kind=None):
        ids = {self.owner(n) for n in self.rows("name")}
        return [e for e in ids if self.known(e) and (not kind or self.fact(e, "kind") == kind)]
    def links(self, kind=None, e=None):
        out = []
        for l in self.rows("link"):
            if l["kind"] == "same": continue
            a, b = self.owner(l, "from_id"), self.one(l["to_id"])
            if a != b and self.known(a) and self.known(b) and (not kind or l["kind"] == kind) and (not e or self.one(e) in (a, b)): out.append((l, a, b))
        return out
    def may_link(self, kind, a, b, nature=None, degree=None):
        rule = RULES["links"].get(kind)
        if not rule: return "unknown_link"
        if a == b: return "to_itself"
        if nature and rule.get("natures") and nature not in rule["natures"]: return "unknown_nature"
        for need in rule.get("needs", []):
            if not {"degree": degree}.get(need): return "missing_" + need
        ka, kb = self.fact(a, "kind"), self.fact(b, "kind")
        if not ka or not kb: return "unknown_entity"
        if ka not in rule.get("from", [ka]) or kb not in rule.get("to", [kb]): return "wrong_kind"
        if rule.get("same_kind") and nature != "not" and ka != kb: return "different_kinds"
        most, circle = rule.get("most", {}).get(nature), nature in rule.get("no_circle", [])
        if most or circle:
            up = {}
            for l, x, y in self.links(kind):
                if l.get("nature") == nature:
                    if (x, y) == (a, b): return "already_there"
                    up.setdefault(x, []).append(y)
            if most and len(up.get(a, [])) >= most: return "too_many"
            seen, todo = set(), [b]
            while circle and todo:
                x = todo.pop()
                if x == a: return "circle"
                if x not in seen: seen.add(x); todo += up.get(x, [])
        return "yes"

SAYS = ("nature", "degree", "word_from", "word_to", "word_both", "since", "until", "note", "passage")

def conflicts(v):
    """What the reader said in two ways on two devices, neither knowing of the other."""
    old = {}
    for r in v.r.get("replaces", []): old.setdefault(r["new_id"], []).append(r["old_id"])
    def roots(i): return set().union(*[roots(o) if o in old else {o} for o in old.get(i, [])]) if i in old else set()
    def apart(a, b, linked):
        x, y = roots(a["id"]), roots(b["id"])
        return a["made_on"] != b["made_on"] and (bool(x & y) if x or y else not linked)
    out, groups = [], {}
    def add(key, row, differ, linked=False): groups.setdefault(json.dumps(key), (differ, linked, []))[2].append(row)
    for f in v.rows("fact"):
        if f["source"] == "reader" and f["field"] not in ("quote", "first_mention") and v.known(v.owner(f)):
            same_place = (lambda a, b: True) if f["field"] in FIXED else (lambda a, b: v.place(a) == v.place(b))
            add({"entity": v.owner(f), "field": f["field"]}, f, lambda a, b, s=same_place: a["value"] != b["value"] and s(a, b))
    for n in v.rows("name"):
        if n["source"] == "reader" and n["kind"] == "main" and v.known(v.owner(n)): add({"entity": v.owner(n), "field": "name"}, n, lambda a, b: a["text"] != b["text"])
    for l, a, b in v.links():
        if l["source"] != "reader" or "part_of" in l: continue
        if RULES["links"][l["kind"]].get("both_ways") or l["kind"] == "kin": a, b = sorted((a, b))
        add({"entity": a, "other": b, "link": l["kind"]}, l, lambda x, y: any(x.get(c) != y.get(c) for c in SAYS), l["kind"] in ("tie", "word"))
    for key, (differ, linked, rows) in groups.items():
        ids = sorted(a["id"] for a in rows if any(differ(a, b) and apart(a, b, linked) for b in rows if b is not a))
        if ids: out.append({**json.loads(key), "rows": ids})
    facts = {f["id"]: f for f in v.r.get("fact", [])}
    for d in v.rows("decision"):
        gone = d["kind"] == "withdrawn" and d.get("other") == "reader" and facts.get(d["subject"])
        if not gone: continue
        first = roots(gone["id"]) or {gone["id"]}
        ids = sorted(f["id"] for f in v.rows("fact") if f["source"] == "reader" and f["field"] == gone["field"] and f["made_on"] != d["made_on"] and v.owner(f) == v.owner(gone) and roots(f["id"]) & first)
        if ids: out.append({"entity": v.owner(gone), "field": gone["field"], "emptied": d["id"], "rows": ids})
    for d in v.rows("decision"):
        if d["kind"] != "deleted": continue
        held = {k: int(n) for k, n in (x.rsplit(":", 1) for x in d.get("other", "").split())}
        ids = sorted({r["id"] for t, cols in (("name", ["entity_id"]), ("fact", ["entity_id"]), ("link", ["from_id", "to_id"])) for r in v.rows(t)
                      if r["source"] == "reader" and r["made_on"] != d["made_on"] and r["number"] > held.get(r["made_on"], 0) and any(v.one(r[c]) == v.one(d["subject"]) for c in cols)})
        if ids: out.append({"entity": v.one(d["subject"]), "deleted": d["id"], "rows": ids})
    for x in out:
        for c in ("entity", "other"):
            if c in x: x[c] = v.name(x[c]) or x[c]
    return sorted(out, key=lambda x: json.dumps(x, sort_keys=True))

def tree(v):
    pick = lambda kind: [(l, a, b) for l, a, b in v.links(kind)]
    wed = {frozenset((a, b)) for _, a, b in pick("union")}
    fam, parents = {w: set() for w in wed}, {}
    for _, child, parent in pick("parent"): parents.setdefault(child, set()).add(parent)
    for child, ps in parents.items():
        couples = [w for w in wed if w <= ps]
        for g in couples + [frozenset([p]) for p in ps if not any(p in w for w in couples)]: fam.setdefault(g, set()).add(child)
    groups = []
    for l, a, b in pick("kin"):
        if l["degree"] != "sibling": continue
        touched = [g for g in groups if a in g or b in g]
        groups = [g for g in groups if g not in touched] + [set().union({a, b}, *touched)]
    show = lambda ps, cs: " + ".join(sorted(map(v.name, ps))) + " > " + ", ".join(sorted(map(v.name, cs)))
    def more(l):
        said = [x["word_from"] for x, _, _ in pick("tie") if x.get("part_of") == l["id"]]
        return f" ({', '.join(said)})" if said else ""
    order = lambda items: sorted(items, key=lambda t: t.encode())
    return {"families": order([show(p, c) for p, c in fam.items()] + [show([], g) for g in groups]),
            "ties": order(f"{v.name(a)} > {v.name(b)}: {l.get('word_from') or l['word_both']}" + more(l) for l, a, b in pick("tie") if "part_of" not in l),
            "words": order(f"{' + '.join(sorted((v.name(a), v.name(b))))}: {l['word_both']}" for l, a, b in pick("word"))}

def answer(rows, q):
    if q["ask"] == "tree": return tree(View(rows, q["at"]))
    if q["ask"] == "conflicts": return conflicts(View(rows, q["at"]))
    v, e = View(rows, q["at"]), q.get("entity"); a = q["ask"]
    if a == "known": return v.known(e)
    if a == "entities": return sorted((v.name(x) for x in v.entities(q.get("kind"))), key=lambda t: t.encode())
    if a == "main_name": return v.name(e)
    if a == "names": return v.names(e)
    if a == "stands_for": return v.one(e)
    if a == "one": return v.one(e) == v.one(q["other"])
    if a == "fact": return v.fact(e, q["field"], q.get("story"))
    if a == "facts": return sorted(f["value"] for f in v.of(e, q["field"]))
    if a == "by_story":
        stories = sorted({f["known_story"] for f in v.of(e, q["field"])}, key=lambda s: v.order[s], reverse=True)
        return [{"story": s, "value": v.fact(e, q["field"], s)} for s in stories]
    if a == "links":
        keys = ("id", "kind", "nature", "degree", "word_from", "word_to", "word_both", "since", "until", "part_of")
        return sorted(({**{k: l[k] for k in keys if k in l}, "from": v.name(x), "to": v.name(y)} for l, x, y in v.links(q.get("kind"), e)), key=lambda l: l["id"])
    events = [x for x in v.rows("event")]
    if a == "events": return [{"id": x["id"], "summary": x["summary"]} for x in events if x["known_story"] == q["at"]["story"] and "part_of" not in x]
    if a == "parts": return [x["summary"] for x in sorted((x for x in events if x.get("part_of") == q["event"]), key=lambda x: (x.get("position", 0), x["id"]))]
    who = [x for x in v.rows("event_entity") if x["event_id"] == q.get("event") and x["role"] == q.get("role")]
    if a == "took_part": return sorted({v.name(x["entity_id"]) for x in who if x.get("entity_id") and v.known(x["entity_id"])})
    if a == "said_in": return sorted(x.get("named_as") or v.name(x["entity_id"]) for x in who)
    if a == "may_link": return v.may_link(q["kind"], q["from"], q["to"], q.get("nature"), q.get("degree"))
    raise SystemExit("unknown question " + a)

wrong = total = 0
for case in D["cases"]:
    for i, q in enumerate(case["questions"]):
        total += 1; got = answer(case["rows"], q)
        if q.get("row") and View(case["rows"], q["at"]).fact(q["entity"], q["field"], q.get("story"), row=True) != q["row"]: got = "another row"
        if q["ask"] == "conflicts": q["answer"].sort(key=lambda x: json.dumps(x, sort_keys=True))
        if got != q.get("answer"):
            wrong += 1
            if wrong < 12: print(f"{case['name']}, question {i + 1} ({q['ask']} {q.get('at')}):\n   file  {q.get('answer')}\n   here  {got}")
print(f"{total} questions, {wrong} answered otherwise"); sys.exit(wrong > 0)
