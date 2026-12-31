"""Paper trial: what is visible when an earlier volume, or another story, is opened again?
The draft rule compares each fact with the furthest place reached in its own story.
The corrected rule starts from the book that is open. Throw-away, not part of the plugin."""
import sys

DRAFT = "--draft" in sys.argv
END = (10**9, 1.0)

# story -> (series, number in the series). A collection: every story stands alone.
STORIES = {"v1": ("saga", 1), "v2": ("saga", 2), "v4": ("saga", 4),
           "tale1": ("tales", None), "tale8": ("tales", None), "solo": (None, None)}


def visible(fact, reading, opened, at, whole=False, shared=()):
    """fact: (story, chapter, how far). opened: the story on the page, at: the place in it."""
    story, pos = fact[0], fact[1:]
    if DRAFT:
        return story in reading and pos <= reading[story]
    if story == opened:
        return whole or pos <= at
    series, number = STORIES[story]
    open_series, open_number = STORIES[opened]
    if series and series == open_series and number and open_number:
        return number < open_number               # earlier volumes count as read, later ones do not exist
    if story in shared:                           # a sheet the reader shares with this story
        return story in reading and pos <= reading[story]
    return False


R = {"v1": END, "v2": (3, 0.0), "v4": (16, 0.4), "tale8": END, "tale1": (2, 0.5)}
CASES = [
    # name, fact, opened, at, whole book, shared stories, expected
    ("volume 4 open: a fact already reached", ("v4", 16, 0.2), "v4", (16, 0.4), False, (), True),
    ("volume 4 open: further in the same chapter", ("v4", 16, 0.9), "v4", (16, 0.4), False, (), False),
    ("volume 4 open: a scan made ahead", ("v4", 20, 0.1), "v4", (16, 0.4), False, (), False),
    ("volume 2 was left at chapter 3 on this tablet, volume 4 is open", ("v2", 9, 0.0), "v4", (16, 0.4), False, (), True),
    ("volume 3 was never opened here (read on paper): volume 1 still shows", ("v1", 8, 0.0), "v4", (16, 0.4), False, (), True),
    ("volume 1 opened again at chapter 5: its chapter 8", ("v1", 8, 0.0), "v1", (5, 0.0), False, (), False),
    ("volume 1 opened again: volume 4", ("v4", 2, 0.0), "v1", (5, 0.0), False, (), False),
    ("the same, with 'whole book' chosen: chapter 8 of volume 1", ("v1", 8, 0.0), "v1", (5, 0.0), True, (), True),
    ("the same, with 'whole book' chosen: volume 4", ("v4", 2, 0.0), "v1", (5, 0.0), True, (), False),
    ("back in volume 4 after looking into volume 1 at chapter 5", ("v1", 8, 0.0), "v4", (16, 0.4), False, (), True),
    ("collection: tale 1 open, a fact of tale 8 (read)", ("tale8", 1, 0.0), "tale1", (2, 0.5), False, (), False),
    ("collection: somebody who is in both tales, tale 8 read", ("tale8", 1, 0.0), "tale1", (2, 0.5), False, ("tale8",), True),
    ("collection: tale 8 open, somebody shared with tale 1, half read", ("tale1", 3, 0.0), "tale8", (1, 0.0), False, ("tale1",), False),
]

wrong = 0
for name, fact, opened, at, whole, shared, expected in CASES:
    reading = dict(R)
    if not DRAFT or opened != "v1":
        reading[opened] = max(reading.get(opened, (0, 0.0)), at)
    got = visible(fact, reading, opened, at, whole, shared)
    if got != expected:
        wrong += 1
        print(("SPOILER  " if got else "MISSING  ") + name)
print(f"{len(CASES)} questions, {wrong} wrong")
