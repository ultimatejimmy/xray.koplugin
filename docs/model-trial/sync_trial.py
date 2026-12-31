"""Trial of the sync rules of docs/data-model.md, with simulated devices. Throw-away.
Rows are only ever added. A row's id is "who made it : its number there", so the rows are the journal."""
import json, random, sqlite3

SCHEMA = """
CREATE TABLE row(made_on TEXT NOT NULL, number INTEGER NOT NULL, made_at INTEGER, source TEXT, kind TEXT NOT NULL,
  entity TEXT, field TEXT, value TEXT, other TEXT, scan TEXT, PRIMARY KEY(made_on, number)) WITHOUT ROWID;
CREATE TABLE replaces(new TEXT NOT NULL, old TEXT NOT NULL, PRIMARY KEY(new, old)) WITHOUT ROWID;
"""
COLS = "made_on number made_at source kind entity field value other scan".split()
VERSION = 1

class Lost(Exception): pass

class Device:
    def __init__(self, name, clock=1000, version=VERSION):
        self.name, self.clock, self.version = name, clock, version
        self.db = sqlite3.connect(":memory:", isolation_level=None); self.db.row_factory = sqlite3.Row; self.db.executescript(SCHEMA)
    # -- writing
    def add(self, kind, replaces=(), source="reader", **values):
        number = self.db.execute("SELECT COALESCE(MAX(number),0)+1 FROM row WHERE made_on=?", (self.name,)).fetchone()[0]
        self.clock += 1; id = f"{self.name}:{number}"
        data = dict(made_on=self.name, number=number, made_at=self.clock, source=source, kind=kind, **values)
        self.db.execute("BEGIN"); self.db.execute(f"INSERT INTO row({','.join(data)}) VALUES({','.join('?' * len(data))})", list(data.values()))
        self.db.executemany("INSERT INTO replaces VALUES(?,?)", [(id, old) for old in replaces]); self.db.execute("COMMIT")
        return id
    def set(self, entity, field, value): return self.add("fact", [r["id"] for r in self.live(entity, field)], entity=entity, field=field, value=value)
    def delete(self, entity): return self.add("deleted", [r["id"] for r in self.live(entity)], entity=entity)
    # -- exchanging
    def holds(self): return {r[0]: r[1] for r in self.db.execute("SELECT made_on, MAX(number) FROM row GROUP BY made_on")}
    def rows_after(self, held, most=10**9):
        out = []
        for r in self.db.execute("SELECT * FROM row ORDER BY made_on, number"):
            if r["number"] > held.get(r["made_on"], 0):
                id = f'{r["made_on"]}:{r["number"]}'
                out.append((dict(r), [x[0] for x in self.db.execute("SELECT old FROM replaces WHERE new=?", (id,))]))
        return json.dumps(out[:most])
    def receive(self, text, fail_after=None):
        self.db.execute("BEGIN")
        try:
            for i, (r, old) in enumerate(json.loads(text)):
                if fail_after is not None and i == fail_after: raise Lost()
                self.db.execute(f"INSERT OR IGNORE INTO row VALUES({','.join('?' * len(COLS))})", [r[c] for c in COLS])
                self.db.executemany("INSERT OR IGNORE INTO replaces VALUES(?,?)", [(f'{r["made_on"]}:{r["number"]}', o) for o in old])
            self.db.execute("COMMIT")
        except Lost: self.db.execute("ROLLBACK")
    # -- reading
    def live(self, entity=None, field=None, kind=None):
        chosen = self.chosen_scans()
        out = []
        for r in self.db.execute("SELECT made_on||':'||number AS id, * FROM row WHERE made_on||':'||number NOT IN (SELECT old FROM replaces) ORDER BY made_on, number"):
            if (entity is None or r["entity"] == entity) and (field is None or r["field"] == field) and (kind is None or r["kind"] == kind) \
                and (not r["scan"] or r["scan"] in chosen): out.append(r)
        return out
    def chosen_scans(self):
        """One scan per chapter: the first by id, the same choice everywhere. A new scan replaces the old one on purpose."""
        best = {}
        for r in self.db.execute("SELECT made_on||':'||number AS id, entity FROM row WHERE kind='scan' AND made_on||':'||number NOT IN (SELECT old FROM replaces) ORDER BY id"): best.setdefault(r["entity"], r["id"])
        return set(best.values())
    def value(self, entity, field):
        rows = self.live(entity, field); rows.sort(key=lambda r: (r["source"] == "reader", r["made_at"], r["id"]))
        return rows[-1]["value"] if rows else None
    def conflicts(self):
        seen, out = {}, []
        for r in self.live(kind="fact"):
            if r["source"] == "reader": seen.setdefault((r["entity"], r["field"]), []).append(r["value"])
        for (e, f), v in seen.items():
            if len(v) > 1: out.append(f"{e}.{f}: " + " or ".join(sorted(v)))
        for d in self.live(kind="deleted"):
            if [r for r in self.live(d["entity"]) if r["kind"] != "deleted"]: out.append(f"{d['entity']}: deleted on one side, changed on the other")
        return sorted(out)
    def one(self, entity):
        """All the entities joined to this one; the smallest id stands for them, whatever the direction of the links."""
        group, todo = {entity}, [entity]; links = self.live(kind="same")
        while todo:
            x = todo.pop()
            for r in links:
                for a, b in ((r["entity"], r["other"]), (r["other"], r["entity"])):
                    if a == x and b not in group: group.add(b); todo.append(b)
        return min(group)

def sync(a, b, most=10**9):
    if a.version != b.version: return "ask for an update"
    b.receive(a.rows_after(b.holds(), most)); a.receive(b.rows_after(a.holds(), most)); return "ok"
def same(*devices): return len({d.rows_after({}) for d in devices}) == 1

bad = n = 0
def expect(what, got, wanted):
    global bad, n; n += 1; fine = got == wanted; bad += not fine
    print(f"   {'ok  ' if fine else 'FAIL'} {what}: {got}" + ("" if fine else f"   (wanted {wanted})"))
def pair():
    t, s = Device("tablet"), Device("site"); t.add("entity", entity="hugo", source="ai"); t.add("fact", entity="hugo", field="role", value="banker", source="ai"); sync(t, s); return t, s

print("1. The answer is lost, everything is sent twice")
t, s = pair(); t.set("hugo", "role", "notary"); batch = t.rows_after(s.holds()); s.receive(batch); s.receive(batch)
expect("site", s.value("hugo", "role"), "notary"); expect("both hold the same", same(t, s), True)

print("2. The connection breaks in the middle")
t, s = pair(); t.set("hugo", "role", "notary"); t.set("hugo", "born", "1280"); s.receive(t.rows_after(s.holds()), fail_after=1)
expect("site has nothing of it", s.value("hugo", "role"), "banker"); sync(t, s); expect("next time", (s.value("hugo", "role"), s.value("hugo", "born")), ("notary", "1280"))

print("3. Two fields changed, one on each side")
t, s = pair(); t.set("hugo", "role", "notary"); s.set("hugo", "born", "1280"); sync(t, s)
expect("tablet", (t.value("hugo", "role"), t.value("hugo", "born")), ("notary", "1280")); expect("conflicts", t.conflicts(), [])

print("4. The same field changed on both sides")
t, s = pair(); t.set("hugo", "role", "notary"); s.set("hugo", "role", "judge"); sync(t, s)
expect("noticed on both", [t.conflicts(), s.conflicts()], [["hugo.role: judge or notary"]] * 2); expect("both show the same meanwhile", t.value("hugo", "role") == s.value("hugo", "role"), True)
s.set("hugo", "role", "judge"); sync(t, s); expect("settled on the site", (t.value("hugo", "role"), t.conflicts()), ("judge", []))

print("5. The clock of the tablet is wrong by years")
t, s = pair(); t.clock = -999999; t.set("hugo", "role", "notary"); sync(t, s); expect("its change still counts", s.value("hugo", "role"), "notary")

print("6. Deleted on one side, changed on the other")
t, s = pair(); t.delete("hugo"); s.set("hugo", "born", "1280"); sync(t, s); expect("asked", t.conflicts(), ["hugo: deleted on one side, changed on the other"])
t, s = pair(); t.delete("hugo"); sync(t, s); expect("deleted alone: no question", (s.conflicts(), [r["kind"] for r in s.live("hugo")]), ([], ["deleted"]))

print("7. Joined in opposite directions")
t, s = Device("tablet"), Device("site"); t.add("same", entity="hugo", other="duke"); s.add("same", entity="duke", other="hugo"); sync(t, s)
expect("one person, the same on both", (t.one("hugo"), t.one("duke"), s.one("hugo")), ("duke",) * 3)

print("8. A phone that only knows the site")
t, s = pair(); p = Device("phone"); sync(p, s); p.set("hugo", "born", "1280"); sync(p, s); sync(t, s); expect("tablet", t.value("hugo", "born"), "1280"); sync(p, s); expect("all three hold the same", same(t, s, p), True)

print("9. An old copy is put back on the tablet")
t, s = pair(); old = t.rows_after({}); t.set("hugo", "role", "notary"); sync(t, s)
t2 = Device("tablet"); t2.receive(old); t2.set("hugo", "role", "smith"); sync(t2, s)
expect("same device name: the two no longer agree", t2.value("hugo", "role") == s.value("hugo", "role"), False)
t3 = Device("tablet-2"); t3.receive(old); t3.set("hugo", "role", "smith"); sync(t3, s); expect("new device name: noticed", t3.conflicts(), ["hugo.role: notary or smith"]); expect("both hold the same", same(t3, s), True)

print("10. One chapter scanned on two devices")
t, s = Device("tablet"), Device("phone")
for d in (t, s): scan = d.add("scan", entity="ch3", source="ai"); d.add("fact", entity="hugo", field="role", value=f"banker, says {d.name}", source="ai", scan=scan)
sync(t, s); expect("one scan counts, the same on both", (len(t.live("hugo", "role")), t.value("hugo", "role") == s.value("hugo", "role")), (1, True))
first = [r["id"] for r in t.live(kind="scan")]; scan = t.add("scan", first, entity="ch3", source="ai"); t.add("fact", entity="hugo", field="role", value="usurer", source="ai", scan=scan); sync(t, s)
expect("scanned again on purpose", s.value("hugo", "role"), "usurer")

print("11. Two versions of the program")
t, s = Device("tablet"), Device("site", version=2); expect("nothing is mixed", sync(t, s), "ask for an update")

print("12. 300 random changes on three devices, small batches, breaks and repeats")
random.seed(7); all3 = [Device("tablet"), Device("site"), Device("phone")]
for i in range(300):
    d = random.choice(all3); d.clock = random.randint(-10**6, 10**6); e = f"p{random.randint(1, 12)}"
    random.choice([lambda: d.set(e, random.choice(["role", "born"]), str(i)), lambda: d.add("same", entity=e, other=f"p{random.randint(1, 12)}"), lambda: d.delete(e)])()
    if random.random() < .4:
        a, b = random.sample(all3, 2)
        if random.random() < .3: b.receive(a.rows_after(b.holds()), fail_after=random.randint(0, 5))
        else: sync(a, b, random.randint(1, 9))
for _ in range(3):
    for a, b in ((0, 1), (1, 2), (0, 2)): sync(all3[a], all3[b])
expect("all three hold the same", same(*all3), True)
expect("and show the same", len({json.dumps([[d.value(f"p{i}", "role"), d.one(f"p{i}")] for i in range(1, 13)] + d.conflicts()) for d in all3}), 1)
print(f"\n12 cases, {n} checks, {bad} wrong")
