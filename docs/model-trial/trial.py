"""Paper trial of the data model (docs/data-model.md). Throw-away: not part of the plugin.
Each case fills a small SQLite base, then asks what the reader sees at several positions.
Run: python trial.py            all cases on the corrected model
     python trial.py --draft    the same on the first draft, to see where it failed"""
import sqlite3, sys

DRAFT = "--draft" in sys.argv
STABLE = {"sex", "birth_date", "birth_place"}          # a correction by the reader holds for good
SOURCE = {"reader": 3, "verified": 2, "import": 1, "ai": 0}

COMMON = """id INTEGER PRIMARY KEY, story TEXT NOT NULL, chapter INTEGER NOT NULL, at REAL NOT NULL,
 source TEXT NOT NULL DEFAULT 'ai', replaces INTEGER, named_as TEXT"""
SCHEMA = f"""
CREATE TABLE entity(id TEXT PRIMARY KEY, kind TEXT NOT NULL, scope TEXT);
CREATE TABLE name({COMMON}, entity TEXT NOT NULL, text TEXT NOT NULL);
CREATE TABLE fact({COMMON}, entity TEXT NOT NULL, field TEXT NOT NULL, value TEXT);
CREATE TABLE link({COMMON}, kind TEXT NOT NULL, a TEXT NOT NULL, b TEXT NOT NULL, nature TEXT, degree TEXT,
 word_a TEXT, word_b TEXT, word_both TEXT, since TEXT, until TEXT);
CREATE TABLE event({COMMON}, summary TEXT NOT NULL);
CREATE TABLE event_entity({COMMON}, event INTEGER NOT NULL, entity TEXT NOT NULL, role TEXT);
"""

class Book:
    def __init__(self):
        self.db = sqlite3.connect(":memory:"); self.db.row_factory = sqlite3.Row; self.db.executescript(SCHEMA)
    def put(self, table, at, **values):
        story, chapter, part = at if isinstance(at, tuple) else ("novel", at, 0.0)
        values.update(story=story, chapter=chapter, at=part)
        cols = ",".join(values)
        return self.db.execute(f"INSERT INTO {table}({cols}) VALUES({','.join('?' * len(values))})", list(values.values())).lastrowid
    def person(self, id, at=1, sex=None, name=None, kind="person", scope="novel"):
        self.db.execute("INSERT INTO entity VALUES(?,?,?)", (id, kind, scope)); self.put("name", at, entity=id, text=name or id)
        if sex: self.put("fact", at, entity=id, field="sex", value=sex)
        return id
    def link(self, kind, a, b, at, **more): return self.put("link", at, kind=kind, a=a, b=b, **more)

class View:
    """What is known at a position. `reached` = {story: (chapter, part)}: a story not listed is unknown."""
    def __init__(self, book, reached):
        self.book, self.reached = book, reached if isinstance(reached, dict) else {"novel": (reached, 1.0)}
        rows = [r for r in book.db.execute("SELECT * FROM link WHERE kind='same'")]
        self.same = {}
        for r in self.live("link", rows):
            if r["nature"] != "not": self.same[r["a"]] = r["b"]
    def who(self, id):
        while id in self.same: id = self.same[id]
        return id
    def known(self, r):
        limit = self.reached.get(r["story"])
        return limit is not None and (r["chapter"], r["at"]) <= limit
    def live(self, table, rows=None):
        rows = [r for r in (rows if rows is not None else self.book.db.execute(f"SELECT * FROM {table}"))]
        gone = {r["replaces"] for r in rows if r["replaces"] and (DRAFT or self.known(r))}
        return [r for r in rows if self.known(r) and r["id"] not in gone]
    def names(self, id):
        rows = [r for r in self.live("name") if self.who(r["entity"]) == self.who(id)]
        rows.sort(key=lambda r: (r["entity"] == self.who(id), r["chapter"], r["at"]))
        return [r["text"] for r in rows]
    def fact(self, id, field):
        rows = [r for r in self.live("fact") if self.who(r["entity"]) == self.who(id) and r["field"] == field]
        if not rows: return None
        place = lambda r: (r["chapter"], r["at"])
        if DRAFT or field in STABLE: best = max(rows, key=lambda r: (SOURCE[r["source"]], place(r)))
        else: best = max(rows, key=lambda r: (place(r), SOURCE[r["source"]]))
        return best["value"]
    def links(self, kind):
        out = []
        for r in self.live("link"):
            if r["kind"] == kind and self.names(r["a"]) and self.names(r["b"]): out.append(r)
        return out
    def parents(self, id):
        rows = [r for r in self.links("parent") if self.who(r["a"]) == self.who(id)]
        birth = [r for r in rows if r["nature"] == "birth"]
        # Believed parents count only while no parent by birth of the same sex is known
        sexes = {self.fact(r["b"], "sex") for r in birth}
        return [(self.who(r["b"]), r["nature"]) for r in rows if r["nature"] != "believed" or self.fact(r["b"], "sex") not in sexes]
    def children(self, id): return [self.who(r["a"]) for r in self.links("parent") if (self.who(id), r["nature"]) in self.parents(r["a"])]
    def spouses(self, id):
        out = {}
        for r in self.links("union"):
            pair = [self.who(r["a"]), self.who(r["b"])]
            if self.who(id) in pair and r["nature"] == "marriage": out[pair[1 - pair.index(self.who(id))]] = "former " if r["until"] else ""
        return out
    def kin(self, me, other):
        """What `other` is to `me`."""
        me, other, said = self.who(me), self.who(other), []
        woman = self.fact(other, "sex") == "F"
        w = lambda m, f: f if woman else m
        up = dict(self.parents(me))
        for p, nature in up.items():
            tag = "adoptive " if nature == "adopted" else "believed " if nature == "believed" else ""
            if p == other: said.append(tag + w("father", "mother"))
            grand = dict(self.parents(p))
            if other in grand: said.append(tag + w("grandfather", "grandmother"))
            for g in grand:
                for u in self.children(g):
                    if u != p:
                        if u == other: said.append(tag + w("uncle", "aunt"))
                        if other in self.children(u): said.append(tag + "cousin")
        if other in self.children(me) and me != other: said.append(w("son", "daughter"))
        shared = set(up) & set(dict(self.parents(other)))
        if shared and me != other: said.append(("" if len(shared) > 1 else "half-") + w("brother", "sister"))
        for s, former in self.spouses(me).items():
            if s == other: said.append(former + w("husband", "wife"))
            if other in dict(self.parents(s)): said.append(former + w("father", "mother") + "-in-law")
            if set(dict(self.parents(s))) & set(dict(self.parents(other))) and other not in (s, me): said.append(former + w("brother", "sister") + "-in-law")
        said = list(dict.fromkeys(said))
        for r in self.links("kin"):
            if self.who(r["a"]) == me and self.who(r["b"]) == other and not any(r["degree"] in x for x in said):
                said.append(r["degree"] + (" (said)" if not said else " (SAID, BUT THE TREE DISAGREES)"))
        return sorted(said)
    def tie(self, a, b):
        return [r["word_both"] or f'{r["word_a"]} / {r["word_b"]}' for r in self.links("tie") if {self.who(r["a"]), self.who(r["b"])} == {self.who(a), self.who(b)}]
    def members(self, group):
        return sorted(f'{self.names(r["a"])[-1]}{" (believed)" if r["nature"] == "believed" else ""}' for r in self.links("member") if self.who(r["b"]) == group and not r["until"])
    def took_part(self, event):
        return sorted({self.names(r["entity"])[-1] for r in self.live("event_entity") if r["event"] == event and self.names(r["entity"])})
    def everyone(self): return sorted({self.names(e["id"])[-1] for e in self.book.db.execute("SELECT id FROM entity") if self.names(e["id"])})

CASES, results = [], []
def case(title):
    def add(work): CASES.append((title, work)); return work
    return add
def expect(what, got, wanted): results.append((what, got, wanted, got == wanted))

@case("1. Half-brothers")
def _(b):
    for n, s in (("Hugo", "M"), ("Tom", "M"), ("Mark", "M"), ("Clara", "F"), ("Ruth", "F")): b.person(n, 1, s)
    b.link("parent", "Tom", "Hugo", 1, nature="birth"); b.link("parent", "Tom", "Clara", 1, nature="birth")
    b.link("parent", "Mark", "Hugo", 4, nature="birth"); b.link("parent", "Mark", "Ruth", 4, nature="birth")
    expect("ch.2 Mark to Tom", View(b, 2).kin("Tom", "Mark"), [])
    expect("ch.4 Mark to Tom", View(b, 4).kin("Tom", "Mark"), ["half-brother"])

@case("2. A father revealed later")
def _(b):
    for n, s in (("Paul", "M"), ("Anna", "F"), ("Hugo", "M"), ("Duke", "M"), ("Leo", "M")): b.person(n, 1, s)
    b.link("parent", "Paul", "Anna", 1, nature="birth"); b.link("parent", "Paul", "Hugo", 1, nature="believed")
    b.link("parent", "Paul", "Duke", 20, nature="birth"); b.link("parent", "Leo", "Duke", 2, nature="birth")
    expect("ch.5 Hugo to Paul", View(b, 5).kin("Paul", "Hugo"), ["believed father"])
    expect("ch.5 Leo to Paul", View(b, 5).kin("Paul", "Leo"), [])
    expect("ch.20 Duke to Paul", View(b, 20).kin("Paul", "Duke"), ["father"])
    expect("ch.20 Hugo to Paul", View(b, 20).kin("Paul", "Hugo"), [])
    expect("ch.20 Leo to Paul", View(b, 20).kin("Paul", "Leo"), ["half-brother"])

@case("3. A marriage annulled, then a second one")
def _(b):
    for n, s in (("Tom", "M"), ("Clara", "F"), ("Ruth", "F"), ("Earl", "M")): b.person(n, 1, s)
    b.link("parent", "Clara", "Earl", 1, nature="birth")
    first = b.link("union", "Tom", "Clara", 2, nature="marriage", since="1310")
    b.link("union", "Tom", "Clara", 9, nature="marriage", since="1310", until="1322", replaces=first)
    b.link("union", "Tom", "Ruth", 12, nature="marriage", since="1323")
    expect("ch.5 Clara to Tom", View(b, 5).kin("Tom", "Clara"), ["wife"])
    expect("ch.9 Clara to Tom", View(b, 9).kin("Tom", "Clara"), ["former wife"])
    expect("ch.9 Earl to Tom", View(b, 9).kin("Tom", "Earl"), ["former father-in-law"])
    expect("ch.12 Ruth to Tom", View(b, 12).kin("Tom", "Ruth"), ["wife"])

@case("4. Cousins who marry")
def _(b):
    for n, s in (("Old", "M"), ("Hugo", "M"), ("Clara", "F"), ("Tom", "M"), ("Anna", "F")): b.person(n, 1, s)
    for c, p in (("Hugo", "Old"), ("Clara", "Old"), ("Tom", "Hugo"), ("Anna", "Clara")): b.link("parent", c, p, 1, nature="birth")
    b.link("union", "Tom", "Anna", 6, nature="marriage")
    expect("ch.6 Anna to Tom", View(b, 6).kin("Tom", "Anna"), ["cousin", "wife"])
    expect("ch.6 Clara to Tom", View(b, 6).kin("Tom", "Clara"), ["aunt", "mother-in-law"])

@case("5. An adopted heir")
def _(b):
    for n, s in (("Lord", "M"), ("Nils", "M"), ("Miller", "M"), ("Eve", "F")): b.person(n, 1, s)
    b.link("parent", "Nils", "Lord", 1, nature="adopted"); b.link("parent", "Eve", "Lord", 1, nature="birth"); b.link("parent", "Nils", "Miller", 7, nature="birth")
    expect("ch.3 Lord to Nils", View(b, 3).kin("Nils", "Lord"), ["adoptive father"])
    expect("ch.7 Miller to Nils", View(b, 7).kin("Nils", "Miller"), ["father"])
    expect("ch.7 Lord to Nils", View(b, 7).kin("Nils", "Lord"), ["adoptive father"])

@case("6. A godfather")
def _(b):
    b.person("Hugo"); b.person("Tom"); b.link("tie", "Hugo", "Tom", 1, word_a="godfather", word_b="godson", word_both="godfather and godson")
    expect("on the graph", View(b, 1).tie("Tom", "Hugo"), ["godfather and godson"]); expect("no family link", View(b, 1).kin("Tom", "Hugo"), [])

@case("7. Two people of one name in two stories")
def _(b):
    b.person("arthur-1", ("storm", 1, 0.0), "M", "Arthur", scope="storm"); b.person("arthur-8", ("mask", 1, 0.0), "M", "Arthur", scope="mask")
    v = View(b, {"mask": (1, 1.0)})
    expect("reading the eighth story only", [bool(v.names("arthur-1")), bool(v.names("arthur-8"))], [False, True])

@case("8. 'His uncle', explained three volumes later")
def _(b):
    for n, s in (("Tom", "M"), ("Karl", "M"), ("Hugo", "M"), ("Old", "M")): b.person(n, ("vol1", 1, 0.0), s)
    b.link("kin", "Tom", "Karl", ("vol1", 2, 0.0), degree="uncle")
    b.link("parent", "Tom", "Hugo", ("vol1", 3, 0.0), nature="birth"); b.link("parent", "Hugo", "Old", ("vol4", 5, 0.0), nature="birth"); b.link("parent", "Karl", "Old", ("vol4", 5, 0.5), nature="birth")
    one, four = {"vol1": (99, 1.0)}, {"vol1": (99, 1.0), "vol2": (99, 1.0), "vol3": (99, 1.0), "vol4": (5, 1.0)}
    expect("end of volume 1", View(b, one).kin("Tom", "Karl"), ["uncle (said)"]); expect("volume 4, ch.5", View(b, four).kin("Tom", "Karl"), ["uncle"])

@case("9. An ally who becomes an enemy")
def _(b):
    b.person("Hugo"); b.person("Karl")
    t = b.link("tie", "Hugo", "Karl", 2, word_a="ally", word_b="ally", word_both="allies"); b.link("tie", "Hugo", "Karl", 11, word_a="enemy", word_b="enemy", word_both="enemies", replaces=t)
    expect("ch.5", View(b, 5).tie("Hugo", "Karl"), ["allies"]); expect("ch.11", View(b, 11).tie("Hugo", "Karl"), ["enemies"])

@case("10. A spy in the opposite camp, two leagues at war")
def _(b):
    b.person("Iris"); b.person("North", kind="group"); b.person("South", kind="group")
    b.link("tie", "North", "South", 1, word_both="at war"); b.link("member", "Iris", "North", 3, nature="believed"); b.link("member", "Iris", "South", 15, nature="real")
    expect("ch.5 South", View(b, 5).members("South"), []); expect("ch.15 South", View(b, 15).members("South"), ["Iris"]); expect("ch.15 North", View(b, 15).members("North"), ["Iris (believed)"])
    expect("ch.1 the two leagues", View(b, 1).tie("North", "South"), ["at war"])

@case("11. A wrong merge undone")
def _(b):
    b.person("Count"); b.person("Baron")
    b.put("fact", 1, entity="Count", field="role", value="lord of the north"); m = b.link("same", "Baron", "Count", 1)
    b.put("fact", 6, entity="Count", field="role", value="ruined", named_as="Baron")
    expect("merged, ch.6", View(b, 6).fact("Baron", "role"), "ruined")
    b.link("same", "Baron", "Count", 1, nature="not", source="reader", replaces=m)
    if not DRAFT: b.db.execute("UPDATE fact SET entity=(SELECT entity FROM name WHERE text=fact.named_as) WHERE named_as IS NOT NULL")
    v = View(b, 6); expect("undone, the count", v.fact("Count", "role"), "lord of the north"); expect("undone, the baron", v.fact("Baron", "role"), "ruined")

@case("12. The stranger is the king")
def _(b):
    b.person("Stranger", 2); b.person("King", 1); b.put("fact", 2, entity="Stranger", field="role", value="guest at the inn"); b.link("same", "Stranger", "King", 20)
    expect("ch.10 people", View(b, 10).everyone(), ["King", "Stranger"]); expect("ch.20 people", View(b, 20).everyone(), ["King"]); expect("ch.20 names", View(b, 20).names("King"), ["Stranger", "King"])

@case("13. The murderer behind the mask")
def _(b):
    b.person("Victim"); b.person("Karl"); e = b.put("event", 4, summary="A masked man kills the victim.")
    b.put("event_entity", 4, event=e, entity="Victim"); b.put("event_entity", 14, event=e, entity="Karl", role="murderer")
    expect("ch.4", View(b, 4).took_part(e), ["Victim"]); expect("ch.14", View(b, 14).took_part(e), ["Karl", "Victim"])

@case("14. A correction by the reader, then a new chapter")
def _(b):
    b.person("Hugo"); r = b.put("fact", 2, entity="Hugo", field="role", value="banker"); b.put("fact", 2, entity="Hugo", field="role", value="notary", source="reader", replaces=r)
    b.put("fact", 9, entity="Hugo", field="role", value="prisoner")
    b.put("fact", 2, entity="Hugo", field="birth_date", value="1280", source="reader"); b.put("fact", 9, entity="Hugo", field="birth_date", value="1290")
    expect("ch.5 role", View(b, 5).fact("Hugo", "role"), "notary"); expect("ch.9 role", View(b, 9).fact("Hugo", "role"), "prisoner"); expect("ch.9 birth", View(b, 9).fact("Hugo", "birth_date"), "1280")

@case("15. One historical person in two series")
def _(b):
    b.person("Queen", ("saga-1", 1, 0.0), "F", scope="library"); b.put("fact", ("saga-1", 3, 0.0), entity="Queen", field="role", value="regent")
    b.put("name", ("other-1", 2, 0.0), entity="Queen", text="Queen"); b.put("fact", ("other-1", 8, 0.0), entity="Queen", field="role", value="exile")
    expect("saga read, other at ch.2", View(b, {"saga-1": (9, 1.0), "other-1": (2, 1.0)}).fact("Queen", "role"), "regent")
    expect("only the other, ch.2", View(b, {"other-1": (2, 1.0)}).fact("Queen", "role"), None)

bad = 0
for title, work in CASES:
    results.clear(); work(Book()); print(title)
    for what, got, wanted, fine in results:
        bad += not fine; print(f"   {'ok  ' if fine else 'FAIL'} {what}: {got}" + ("" if fine else f"   (wanted {wanted})"))
print(f"\n{len(CASES)} cases, {bad} wrong answers")
