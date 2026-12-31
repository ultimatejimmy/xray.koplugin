# Knowledge graph or objects?

*Asked by the reader on 31 December 2026. Analysis only. It completes [data-model.md](data-model.md).*

> **Decided the same day.** The graph model is kept. **No chat, no local model, no link to Wikidata.** While reading, touching a name is faster than typing a question. What is kept is in section 7. Sections 4c, 4e and 5 stay here for the record.

**Short answer.** SQLite is not a knowledge graph. **The data model is one, kept in SQLite.** The difference matters, and the first version of this page did not say it clearly.

## 0. What makes a knowledge graph

It is a way of organising knowledge, not a kind of database. The reader's definition is the right one: entities joined by links that are **typed, explicit and first-class**. An ordinary relational database does not do that:

| | Ordinary tables | This model |
|---|---|---|
| "Tom is the banker of Hugo" | A column `banker_id` in the table of people. The link has no name, no attributes, and cannot be listed | **A row of `link`**: kind, both ends, words, dates, source, proof, position |
| A new kind of link | A new column, and new code | A new value of `kind` |
| "Everything that joins these two" | One question for each column | One question |

What makes the links explicit is that `link` is a table of its own, where the rows are the edges. Many knowledge graphs are stored this way. A graph database adds a more comfortable language (`MATCH (a)-[*1..3]-(b)`) and speed on millions of links.

**What is still missing** to deserve the name fully:

| Missing | What it brings | Where |
|---|---|---|
| The meaning of each kind of link, written as data | A program, or an AI, can know that `parent` joins two people and `member` a person and a group | 4a |
| Identifiers that mean something outside this program | Others can link to our data, and we to theirs | 4c |
| An export in a common form | The rest of the web can read it | 4e |

## 1. The two families of graphs

| | Property graph (Neo4j, Kuzu) | Triples (RDF, SPARQL) | Our model |
|---|---|---|---|
| Unit | Node or link, with attributes | Subject, predicate, object | Entity, name, fact or link, with attributes |
| "Known from chapter 20, proved by this passage, believed only" | Attributes of the link | About ten more triples, or statements about statements (RDF 1.2) | Columns of the row |
| Two statements that contradict each other | To be designed | To be designed | Built in: source, position, `replaces` |
| Works on the tablet | No | No | Yes, SQLite is in KOReader |
| Joins data of the whole web | No | **Its strength** | Through an export |

The closest known model is **Wikidata's**: a statement with qualifiers, references and a rank. Ours is the same idea, with the position in the book as the qualifier that matters most. That is a good sign: it is the design found by a very large knowledge graph that also has to hold uncertain and contradictory claims.

## 2. Speed, on the real data

353 links between 166 people of the series, in SQLite, on a computer:

| Question | Time |
|---|---|
| Links of one person at this page | 0.007 ms |
| Everybody within 2 steps | 0.6 ms |
| Everybody within 3 steps (65 rows) | 0.9 ms |
| Shortest way between two people, links in memory | 0.03 ms |

A graph database pays off with millions of links and long walks. A book has hundreds. Even a hundred books stay far below that. **Speed is no reason to change.**

## 3. The risk of a graph database

Kuzu was the natural choice for a small graph database inside a program. It was [abandoned in October 2025](https://www.theregister.com/2025/10/14/kuzudb_abandoned/), and its users had to move to a copy kept by others. For data meant to last, plain tables and a text package are the safer base. The graph can always be rebuilt from them.

## 4. What to take from knowledge graphs

### a. Say what each kind of link means, as data

Graph people call it an ontology. Here it is one small table that replaces rules scattered in the code:

| Kind | From | To | Same in both directions | Limits |
|---|---|---|---|---|
| parent | person | person | no | two by birth |
| union | person | person | yes | |
| member | person or group | group | no | |
| tie | person or group | person or group | depends on its words | |
| same | any | same kind | yes | |

The editor of the website, the checks at typing and the instructions to the AI can all be made from it.

#### Ontologies: looked at again on 31 December, in the afternoon

*Asked by the reader, on a friend's advice: the ontology is the keystone.*

**In one sentence:** the graph says "this person is the father of that one". The ontology says what "father" means: between two people, two by birth at most, never one's own ancestor, and from it follow uncles and cousins.

**The friend is right about the idea, and most of it is already in the model**: four kinds of entities, six kinds of links, what each allows, what is worked out. What was missing is to have it **written in one place**, and to give a meaning to the free words.

Rules tried on the real graph of the series (235 people, 45 families, 271 other links):

| Rule | Found |
|---|---|
| Two parents at most, nobody their own ancestor, nobody linked to oneself, both ends are people, 58 ages of parents and children | **No fault.** The plugin already repairs these, with code spread over many functions |
| One name under two kinds | 3 |
| **The word of a link** | **142 different words for 271 links, 108 of them used only once** |
| A direction or a shared word | Missing for 229 of 271 links |

The last two lines are where an ontology brings something new. With 142 words the graph cannot colour, filter or group anything, nor see that an ally has become an enemy.

**Adopted: a family for each tie, beside its free word.**

| Family | Examples of words |
|---|---|
| `alliance` | ally, accomplice, supporter |
| `conflict` | enemy, rival, betrayed by |
| `authority` | lord and vassal, employer, commander |
| `service` | valet, adviser, physician |
| `affection` | friend, lover, protector |
| `learning` | teacher, mentor, apprentice |
| `business` | banker, debtor, customer |
| `other` | anything else: never forced |

The word stays the book's own and is what the reader sees. The family is a code, the same in every language, given by the AI in the same answer. Links already there get theirs in one small request, only if the reader agrees, or stay `other`.

**Adopted: one file of rules, read by both programs.** `model_rules.json` lists kinds, links, what they may join, limits, families, and which fields are fixed or change. The checks, the choices in the editors and the instructions to the AI are made from it. A new kind of link is then one entry in one file.

**Not adopted:**

| | Why |
|---|---|
| OWL, RDF and programs that reason on them | No such program for KOReader. They hold that what is not said may still be true, whereas "not known at chapter 5" is our whole subject. The rules needed are about ten |
| A ready-made ontology (family, museums, bibliography) | Thousands of notions for a few needed, and none knows what a spoiler is |
| A tree of kinds: king, noble, person | A novel changes people. "King" is a role with a position, not a kind |

### b. Give the AI what the chapter needs, not everything

**The most useful finding of this analysis.** For one chapter of volume 4:

1,174 entries are sent, 75,600 characters of a request of 144,000. The chapter names a few dozen of them.

**Checked without AI on 17 chapters already analysed:** does a shorter list hold every known entry the analysis used?

| List sent | Entries used that are in it | Size, on average |
|---|---|---|
| Everything, as today | 100 % | 66,000 characters |
| Named by a whole name | 79 % | 5,000 |
| Named by a whole name or one telling word | 93 % | 17,000 |
| The same, with their neighbours in the graph | 95 % | 25,000 |
| **Named ones in full, and the bare name of all the others** | **100 %** | **33,000** |

The neighbours of the graph bring little: names do the work. The last line is the one to keep, as the AI still knows who exists. A request becomes **about a quarter shorter**, not half as first thought here.

**Tried with the AI on three new chapters, on 31 December, and adopted.** Each chapter was asked twice, with the long and the short list:

| | Long list | Short list |
|---|---|---|
| Request | about 154,000 characters | 94,000 to 119,000 |
| Known entries made a second time | 0 | 0 |
| Links found, all with a passage that is in the book | 9 | 9, of which 4 are the same |
| New entries | 3 | 5 |
| Sheets completed | 15 | 19 |

The links differ from one answer to the other, in both directions: seven against three in the first chapter, none against three in the second. Three chapters show that the short list does no visible harm, not that it is better.

Since then every scan sends the short list (`xray_named_entries.lua`, `buildCompactEntityManifest` with the text). The code of the trial is gone.

### c. A bridge to open data

Real people and places can carry an identifier of Wikidata, as one more fact. It would help to recognise one person in two series, and to place a town on the map.

**With great care:** Wikidata knows how everybody dies. Nothing from it is shown without a position, and a novel may differ from history on purpose.

### d. Questions only a graph can answer

"What links these two people?", "Who stands between the two leagues?", "Whom does everybody know?" They are walks through `link`, at the reader's page. The website can offer them without any new data.

### e. An export in triples, later

The package can be turned into JSON-LD, a form of triples written in JSON. It makes the shared library readable by other tools. An export like `.ged`, never the master.

## 5. GraphRAG and a chat about the book

*Asked by the reader on 31 December: a chat on the companion, perhaps with a local model (Ollama), that answers only from our data. Analysis only.*

### It works on SQLite

GraphRAG means: find the part of the graph that concerns the question, write it out as text, give it to the model with the question. Finding that part is a walk through the links, whatever stores them. Tried on the real data, in plain SQL, limited to the page being read:

| Question | Found |
|---|---|
| What links these two people, who have no link of their own? | The banker who is the uncle of one and the creditor of the other, with the chapter of each link |
| Who knows the most people? | Five names, with 26 to 18 links each |
| What happened in 1316? | 78 events, with day and place |

The first took 0.6 s in unpolished SQL; with the links in memory it is well under a millisecond. No AI took part.

### Two levels

1. **Questions with a sure answer, without any AI:** the way between two people or two groups, the members of a group, who is related to whom, what happened in a year or a place, who took part. A window with a few choices is enough. It is exact, free and immediate, and useful by itself.
2. **The chat** understands the question in ordinary words, calls the same functions, and writes the answer. The model does not search: it chooses the function and words the result.

```mermaid
flowchart LR
    Q[Question] --> M1[Model: which function?]
    M1 --> F[Functions on the graph]
    F --> V{{View<br/>at the page read}}
    V --> T[A few facts, with chapter and passage]
    T --> M2[Model: writes the answer]
    M2 --> C[Check: every name is in the facts]
    C --> A[Answer, with its sources]
```

### Two leaks, two locks

**1. Our own data: closed by gates.** Every link, fact, name and event already carries the position from which it is known (the `known_` columns, section 5 of [data-model.md](data-model.md)). They are the gates of today's plugin, made part of every row.

- The search opens a row only if the reader has reached it. A closed row is not found, not counted, and not mentioned.
- **The position comes from the server, never from the model.** It is not a parameter the model can fill in, so no question can talk it into opening a gate.
- A way between two people goes through open links only.
- An earlier answer belongs to its position: going back to chapter 5 does not bring back what was said at chapter 16.

This lock is complete: what the search does not return cannot be repeated.

**2. The memory of the model: gates cannot reach it.** It may know a famous novel by heart, and add the end to our facts without noticing. Several measures, from the surest:

| Measure | Effect |
|---|---|
| Questions without AI (level 1) | No risk |
| **Names replaced by codes** before the model sees them, and put back afterwards: "P12 is the uncle of P7 and the creditor of P3" | It has little to recognise the novel by. Titles, dates and places still say something |
| Every name, date and place of the answer is looked up in the facts given | An addition is noticed, and the answer is not shown |
| Each sentence carries its chapter | The reader can check |
| "Answer from these facts, or say: not known at this page" | Helps, proves nothing |

Codes and checks together leave little room, but not none.

### A local model

- The server of this PC has a graphics card with 16 GB, enough for a middle-sized model. Nothing leaves the house, and nothing is paid.
- It must be good at French and at calling functions. To be tried with twenty questions whose answers are known, before choosing.
- Without such a computer: the reader's own key, as for the scans, or the first level alone.

### What the trial showed about the data

Many events have no usable date: some say "Matin", others nothing. "What happened in 1316?" can only find the others. An event needs **a date to sort by**, and beside it the words of the book.

## 6. When to look again

If the shared library holds thousands of books and people search across all of them, a graph database on the server could hold a **copy for searching**, filled from the packages. It would still not be the master.

## 7. Conclusion, decided with the reader

**Kept:** the model, a knowledge graph of statements in SQLite, with the table of link kinds (4a) and a sortable date for events. The shorter list for the AI (4b): adopted.

**To build after January's work, by touch, without AI and without typing:**

1. **"What links them?"** On a sheet, touch the button, then a second person: the way between the two is shown, each step with its proof and chapter. Today the sheets have to be opened one after the other.
2. **How a link has changed:** "allies in chapter 2, enemies since chapter 11", with the proof of each step.
3. **Groups on the graph.**

**Dropped:**

| What | Why |
|---|---|
| The chat, and a local model | Three touches answer most questions. Typing on a reader is slow, and the model may tell the end of a book it has read |
| Wikidata | It adds little to most novels, and nearly everything in it is a spoiler |

Nothing in the model stands in the way of either, should the wish come back.
