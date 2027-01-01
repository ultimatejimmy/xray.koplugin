# Data model: classes and tables

*31 December 2026, corrected after a [trial on fifteen hard cases](model-trial/README.md). The store and the view exist (`xray_store.lua`, `xray_view.lua`); the plugin does not use them yet. The exact columns are in `xray_store_schema.lua`. The reasons are in [plan-2027-01-data-and-tree.md](plan-2027-01-data-and-tree.md).*

Four diagrams, from the widest view to the tables:

1. [The whole in one picture](#1-the-whole-in-one-picture)
2. [What a book is made of](#2-what-a-book-is-made-of): entities
3. [What is said about them](#3-what-is-said-about-them): statements and links
4. [The SQLite tables](#4-the-sqlite-tables)

## 1. The whole in one picture

```mermaid
flowchart TB
    subgraph IN[Where facts come from]
        AI[AI scan of a chapter]
        READER[The reader]
        IMPORT[Import: old data, package, .ged]
    end
    STORE[(Store<br/>facts, each written once)]
    VIEW{{View<br/>at this page, in this story}}
    KIN[Kinship<br/>works out uncles, in-laws]
    subgraph OUT[What is shown]
        SHEET[Sheets and lists]
        TREE[Tree and groups]
        MAP[Map]
        TEXT[Underlined words]
    end
    IN --> STORE --> VIEW --> KIN --> TREE
    VIEW --> SHEET & MAP & TEXT
    STORE <-->|numbered changes| SITE[(Companion<br/>same model)]
```

Nothing on the right is saved. It is asked again when needed, always through the **View**, which is the only place that decides what the reader may see.

## 2. What a book is made of

```mermaid
classDiagram
    direction LR
    class Series {
        title
    }
    class Book {
        title
        author
        language
        number in the series
    }
    class Story {
        title
        reading state
    }
    class Chapter {
        number
        title
    }
    class Entity {
        <<abstract>>
        id
        scope: story, book, series or library
        kind can change
        nameAt(position)
        sheetAt(position)
        actions()
    }
    class Person {
        relatives()
        ageAt(date)
    }
    class Place {
        coordinates()
    }
    class Group {
        kind: league, house, crew
        membersAt(position)
    }
    class Term {
        category
        todaysValue()
    }
    class Event {
        date in the story
        summary
    }
    Series "0..1" o-- "1..*" Book
    Book "1" *-- "1..*" Story
    Story "1" *-- "1..*" Chapter
    Chapter "1" *-- "*" Event
    Entity <|-- Person
    Entity <|-- Place
    Entity <|-- Group
    Entity <|-- Term
    Event "*" --> "0..1" Place : where
    Event "*" --> "*" Person : who
```

- **A novel has one story**, a collection has many. No special case is needed for either.
- **`actions()` is where kinds differ.** Each kind answers for itself, and the sheet only draws the buttons it is given:

| | Relationships | Evolution | On the map | Members | Today's value |
|---|---|---|---|---|---|
| Person | yes | yes | | | |
| Place | | yes | yes | | |
| Group | with other groups | yes | | yes | |
| Term | | | | | yes |

Today each button is decided in several places by looking at the fields of an entry. That is how "Evolution" came to be offered on the hours of prayer.

## 3. What is said about them

Everything known is a **statement**. All statements share the same five questions: since when is it known, who says so, what proves it, what older statement it replaces, and which change brought it.

```mermaid
classDiagram
    direction TB
    class Statement {
        <<abstract>>
        known from: Position
        source: reader, verified, import, AI
        passage
        named as
        replaces
        isKnownAt(position)
        winsOver(other)
    }
    class Position {
        chapter
        how far into it
        isBefore(other)
    }
    class Name {
        text
        kind: main, alias, refused
    }
    class Fact {
        field
        value
    }
    class Link {
        <<abstract>>
        from
        to
        true since
        true until
        words(): one side, other side, both
    }
    class Parent {
        nature: birth, adopted, believed
    }
    class Union {
        nature: marriage, engagement, affair
        makesInLaws()
    }
    class KinSaid {
        degree: uncle, cousin.2
        isProvenBy(tree)
    }
    class Tie {
        family: alliance, conflict, authority
        word from one side
        word from the other
        word for both
    }
    class Membership {
        role
        nature: real, believed
    }
    class Same {
        why: mistake of the scan, or revealed
    }
    Statement *-- Position
    Statement <|-- Name
    Statement <|-- Fact
    Statement <|-- Link
    Link <|-- Parent
    Link <|-- Union
    Link <|-- KinSaid
    Link <|-- Tie
    Link <|-- Membership
    Link <|-- Same
```

| Link | Between |
|---|---|
| Parent, Union, KinSaid | two people |
| Tie | two people, or two groups |
| Membership | a person or a group, and a group |
| Same | two entities that are one |

### Three words for every link

*Added by the reader on 31 December.* The graph has room for one word between two people, so it needs the word that unites them, not only one for each side.

| Link | One side | Other side | Both, on the graph |
|---|---|---|---|
| Brother and sister | brother | sister | brother and sister |
| Two brothers | brother | brother | brothers |
| Father and daughter | father | daughter | father and daughter |
| Enemies | enemy | enemy | enemies |
| Lord and vassal | lord | vassal | lord and vassal |

- **Family links: the words are not written.** They follow from the degree and the sex of both people, from the word table of the book's language.
- **Every other link: the scan gives the three words**, in the book's language. **No program ever makes a plural.** Adding an "s" gives "reys" and "brother-in-laws" (the website does it today).
- **When the word for both is missing:** two different words are joined with "/". One word is shown as it is, with an arrow for its direction. Nothing is invented.

**Never stored:** uncles, cousins, grandparents, in-laws, brothers and sisters with a known parent, ages, who is alive at this page. `Kinship` works them out.

### One book, one language

*A rule set by the reader on 31 December.* A book is analysed in its own language, and everything known about it stays in that language: descriptions, categories, words of links, family words.

- **`Book.language` is set at the first scan and does not change.** A scan in another language is refused, not mixed in.
- **The language of the screens is another matter.** Buttons and menus follow the reader's choice. What is said about the book never does. So a Spanish page about a French book says "Oncle", beside the French descriptions.
- **A translation is another book**, with its own names and its own data. Nothing passes from one to the other.
- **A series has one language.** Volumes read in two languages are two series.
- **Family words for any language:** a table of about 40 degrees, each with its forms (him, her, not known; two men, two women, one of each). French, English and Spanish are checked by hand. For another language it is asked from the AI once, kept, and can be corrected and shared. No list per language in the code.

### No language in the code

*The reader's greatest concern, 31 December: the plugin must work whatever the language of the book.*

> **The AI reads the language and answers with codes. The program only ever works on codes. The words of the book are kept and shown, never understood.**

| | Example | Who makes it | Does the program use it to decide? |
|---|---|---|---|
| **Code** | `conflict`, `parent`, `birth` | The AI, reading the text | Yes |
| **Word of the book** | "ennemi juré", "заклятый враг", "宿敵" | The AI, copying or phrasing | **Never.** It is only shown |
| **Name of a code on the screen** | "Conflit", "Конфликт" | The translations of the plugin (20 languages) | No |

- **No table from words to families,** in any language, not even to sort old links. Without a code from the AI, a link stays `other`.
- **Codes look like English and are not.** `conflict` could be `K7`. A test checks that the file of rules holds nothing but codes.
- **Names are compared in any script,** with `utf8Lower`, never with Lua's `lower()`, which only knows the letters of English.
- **Family words:** "uncle" is not one idea everywhere. Many languages have one word for the father's brother and another for the mother's, or for an elder and a younger brother. So a degree worked out from the tree is written as its **path** (parent, brother of a parent, with the sex of each step, and who is older when it is known), and the table of words is asked by path. French gives the same word to several paths; others do not.
- **When the book states a degree itself** ("his uncle"), its own word is kept beside the code.

The lists that still exist for some languages only are in [architecture-koreader-plugin.md](architecture-koreader-plugin.md), "Written in the code for some languages only". None may be added.

## 4. The SQLite tables

A database has no inheritance. The rule used here: **kinds that are read together share one table, with a `kind` column.** All links of a person then come from a single query.

```mermaid
erDiagram
    SERIES ||--o{ BOOK : has
    BOOK ||--|{ STORY : has
    STORY ||--|{ CHAPTER : has
    STORY ||--o| READING : "is read up to"
    ENTITY ||--|{ NAME : "is called"
    ENTITY ||--o{ FACT : "is described by"
    ENTITY ||--o{ LINK : "is on one side of"
    ENTITY ||--o{ LINK : "is on the other side of"
    CHAPTER ||--o{ EVENT : tells
    EVENT ||--o{ EVENT_ENTITY : involves
    ENTITY ||--o{ EVENT_ENTITY : "takes part"
    CHAPTER ||--o{ SCAN : "was read by the AI"
    EVENT ||--o{ EVENT : "is made of"
    BOOK ||--o{ HOUSEKEEPING : "keeps aside"
    FACT ||--o{ REPLACES : "takes the place of"
    KIN_WORD }o--o{ BOOK : "gives its family words"

    BOOK {
        text id PK
        text title
        text language "set once"
    }
    READING {
        text story_id PK
        integer chapter
        real at "how far into it, 0 to 1"
    }
    HOUSEKEEPING {
        text owner "a book or an entity"
        text key "type of book, layout, state of a search"
        text value
    }
    KIN_WORD {
        text language
        text degree "path: brother of the father"
        text form "him, her, unknown, both"
        text word
        text source "checked, ai, reader"
    }
    ENTITY {
        text id PK
        text scope_kind "story, book, series, library"
        text scope_id
    }
    NAME {
        text entity_id FK
        text text
        text key "plain letters, to search by"
        text kind "main, alias, refused"
        text known_story "which story"
        integer known_chapter "from which chapter"
        real known_at "how far into it, 0 to 1"
        text source "reader, verified, import, ai"
        text passage
        text named_as "the name used in the text"
        text made_on "which device, with number: the id"
        integer number "counts up on that device"
        integer made_at "clock, to show only"
        text scan_id "for what an AI scan wrote"
    }
    FACT {
        text entity_id FK
        text field
        text value
        text known_story "which story"
        integer known_chapter "from which chapter"
        real known_at "how far into it, 0 to 1"
        text source "reader, verified, import, ai"
        text passage
        text named_as "the name used in the text"
        text made_on "which device, with number: the id"
        integer number "counts up on that device"
        integer made_at "clock, to show only"
        text scan_id "for what an AI scan wrote"
    }
    LINK {
        text kind "parent, union, kin, tie, member, same"
        text from_id FK
        text to_id FK
        text nature "adopted, marriage, or family of a tie"
        text degree
        text word_from
        text word_to
        text word_both
        text since "date in the story"
        text until "date in the story"
        text known_story "which story"
        integer known_chapter "from which chapter"
        real known_at "how far into it, 0 to 1"
        text source "reader, verified, import, ai"
        text passage
        text named_as "the name used in the text"
        text made_on "which device, with number: the id"
        integer number "counts up on that device"
        integer made_at "clock, to show only"
        text scan_id "for what an AI scan wrote"
    }
    EVENT {
        text chapter_id FK
        text part_of FK "for a moment inside an event"
        text date "to sort by, as exact as known"
        text date_said "words of the book"
        text start "and until, span: the frieze"
        text summary
        text known_story "which story"
        integer known_chapter "from which chapter"
        real known_at "how far into it, 0 to 1"
        text source "reader, verified, import, ai"
        text passage
        text named_as "the name used in the text"
        text made_on "which device, with number: the id"
        integer number "counts up on that device"
        integer made_at "clock, to show only"
        text scan_id "for what an AI scan wrote"
    }
    EVENT_ENTITY {
        text event_id FK
        text entity_id FK
        text role "where, who, from, to"
        text known_story "which story"
        integer known_chapter "from which chapter"
        real known_at "how far into it, 0 to 1"
    }
    SCAN {
        text chapter_id FK
        text model
        text instructions_version
        integer at
    }
    REPLACES {
        text new_id "the row that takes the place"
        text old_id "the row it replaces"
    }
    DEVICE {
        text id PK "tablet, site, phone"
        integer received "last number held from it"
        integer version "of the data model"
    }
    DECISION {
        text kind "distinct, deleted, link refused, quiet word"
        text subject
        text known_story "which story"
        integer known_chapter "from which chapter"
        real known_at "how far into it, 0 to 1"
    }
```

To keep the drawing readable, `REPLACES` is tied to `FACT` only: it serves every table. In the same way, `made_on`, `number` and `made_at` are in **every table that is synchronised**, `ENTITY`, `EVENT_ENTITY`, `DECISION` and `SCAN` included, even where they are not drawn.

**The three `known_` columns are the protection against spoilers.** They are in every table that says something about the story: see [section 5](#5-spoilers). The next three say who claims it, what proves it, under which name the text says it, and which older row it takes the place of.

An entity has no such columns, on purpose: it exists for the reader from the first moment one of its names is known. Written twice, the two could disagree.

**`SERIES`, `BOOK`, `STORY`, `CHAPTER`, `READING`, `HOUSEKEEPING` and `KIN_WORD` hold a present state**, one row each, written over. They tell nothing of the story. All the other tables only receive new rows.

**The kind of an entity (person, place, group, term) is a fact**, not a column: it can change, and a row never does.

**`HOUSEKEEPING` is housekeeping.** It is never shown, so it needs no position, and it does not travel.

**A merge is a link of kind `same`**, and not a decision. Removing it separates the two entries again, with all their facts intact. What was learnt while they were joined finds its owner by the name the text used (`named_as`). This is worked out when reading: no row is changed.

**Indexes** answer the questions asked while reading: the names of a story, the facts of an entity, the links from and to an entity, the rows of a device after number N.

Underlined words and converted units are not here. They live in a second file that can be deleted at any time.

## 5. Spoilers

*Asked by the reader on 31 December. This is what a family tree format lacks, and what the whole model has to guarantee.*

### The rule

> **Nothing without a position can be stored. Nothing is read without giving the position of the reader.**

The first half is enforced by SQLite: the three columns may not be empty. The second half by the code: screens ask the `View`, and the `View` always adds this condition.

**What is visible depends on the book that is open**, not only on how far each book was read:

| A fact of | Visible when |
|---|---|
| The story on the page | Its position is reached, or the reader chose "whole book" |
| An earlier volume of the series | Always. Earlier volumes count as read, even if they were read on paper |
| A later volume of the series | Never, not even with "whole book" |
| Another story of a collection, or another series | Never, except for an entity shared with it: then up to the place reached there |

*Corrected on 31 December, in the afternoon.* The first rule only compared each fact with the furthest place reached in its own story. [`reading_trial.py`](model-trial/reading_trial.py) gave 5 wrong answers out of 13 with it: volume 1 opened again showed volume 4, and a volume not finished on this device disappeared from the next one.

Looking into volume 1 again never moves the place reached in volume 4.

**Rows are added, never changed.** When chapter 9 ends a marriage, a new row `replaces` the first one, and counts only from chapter 9. At chapter 5 the first row still holds. An end date is never written in the row that tells the beginning.

**Who wins:** for what does not change (birth, sex), the reader's correction is final. For what does (role, description), it holds until a later chapter brings something new.

### Why chapters, not pages

On 31 December the same book had 414, 423, 459, then 385 pages in ten minutes, as the size of the text changed. A page means nothing without its layout, and even less in another edition. "Chapter 16, 40 % into it" stays true everywhere. The plugin turns it into a page when it has to show one.

### What is hidden, case by case

| What | Known from |
|---|---|
| An entity: sheet, underlined word, dot on the graph, pin on the map | The first of its names that is known |
| A name | Its own position. Before a hidden identity is revealed, the sheet shows only the names reached |
| A field: role, age, date of death | Its own position. The one shown is the latest one reached |
| A description | The version of the last chapter reached |
| A link | Its own position **and** both people known |
| A link worked out (uncle, brother-in-law) | The latest position among all the steps it goes through |
| Belonging to a group | Its own position. The number of members counts only those known |
| Two people who turn out to be one | The position of the `same` link. Until then: two sheets, two dots |
| An event | The moment it is told |
| Who took part in it | Its own position: the one behind the mask may be named ten chapters later |

**A merge can be a spoiler.** Joining two sheets of one person because the scan made a mistake is valid from the start. Joining "the stranger" and the king because chapter 20 reveals it is valid from chapter 20 only. Both are a `same` link; only the position differs.

### Leaks that are easy to miss

- **Counts and empty places:** "12 relatives, 3 hidden", or a gap in a list.
- **Order:** a list sorted by importance puts a future hero first.
- **Search:** typing a name not yet met must find nothing, and must not say "later".
- **Dates:** an age worked out from a death not yet told, or "former husband".
- **Chapters scanned ahead:** their data is in the store already. Only the `View` keeps it away.
- **Messages:** windows about a loss or a repair give numbers, not names. The plugin does this today.
- **Going back:** at chapter 5 for a second reading, everything is hidden again, unless the reader has chosen "whole book".

### On the website

The server holds the same store, so it holds what comes later as well. **It must filter before sending**, not the page: what never reaches the browser cannot leak. The page only receives what the position allows, as today.

### In a collection of stories

Positions are compared inside one story only. Reading the eighth story first hides nothing of it, and shows nothing of the seven others.

### Data brought over without a position

The original plugin did not always note one. The import uses the first chapter in which the name is found in the text. If it is found nowhere, it is known from the end of the last chapter scanned: late is better than too early.

### The test that never goes away

For real books, at every chapter: ask for everything, and check that no text, name, link or number comes from a later position. One leak fails the test. It is run on both programs.

## 6. Sync between devices

*Asked by the reader on 31 December: where are the fields for sync, conflicts and partial changes?*

### The idea

> **Rows are only ever added, and each one carries who made it and its number there.** The rows are the journal. Two devices agree when they hold the same rows.

`tablet:1240` is the 1,240th row made on the tablet. That pair is the identity of the row, everywhere and for good. No separate journal, fingerprint or "what was sent last" file is needed.

```mermaid
sequenceDiagram
    participant T as Tablet
    participant S as Server
    T->>S: I hold tablet 1240, site 85. Model version 1
    S-->>T: Rows site 86 to 90. I hold tablet 1236
    T->>T: Write all five, or none
    T->>S: Rows tablet 1237 to 1240
    S->>S: Write all four, or none
```

### The fields

| Field | Use |
|---|---|
| `made_on` + `number` | Identity of the row, and the place to go on from after a break |
| `made_at` | Shown to the reader. **Never used to decide**: a reader's clock can be wrong by years |
| `REPLACES` | Which rows this one takes the place of. Several, when a conflict is settled |
| `scan_id` | Which scan wrote it. Two scans of one chapter complete each other: asked twice on 31 December, the AI found 9 links each time, and only 4 were the same |
| `DEVICE.received` | The last number held from each device |
| `DEVICE.version` | Two versions of the model never mix: the older side is asked to update |

### What happens when

| Situation | Result |
|---|---|
| The answer is lost, all is sent again | A row held already is ignored |
| The connection breaks in the middle | An exchange holds everything the other side lacks and is never cut: a row without its `replaces` would show two values. The whole of it is dropped. Next time starts from the same number |
| Different fields changed on both sides | Both are kept. Nothing is asked |
| **The same field changed on both sides** | Two rows replace the same one: that is how a conflict is recognised, with no date. Both devices show the same value until the reader chooses. The choice replaces both rows, and travels like any other |
| Deleted here, changed there | A deletion lists the rows it has seen. A row it had not seen raises the question |
| Links | As any field. Today the last one applied wins without a word |
| Two people joined in opposite directions | One group. The smallest id stands for it, so all devices agree |
| One chapter scanned twice, on one device or two | **Links, names and events of both are kept**, the same one only once. For a text that is rewritten (description, role), the newer scan counts. What the newer scan contradicts is shown for review |
| **An old copy is put back on a device** | The device takes a **new name**. Under the old one it would give used numbers to new rows, and the two sides would differ without anybody knowing |
| A row that breaks a rule, such as a third parent by birth | **Refused when typed, never when received.** Refusing it would make the devices differ. It is kept, and shown as a conflict |

### What does not travel this way

- **The page being read:** a message of its own, a few bytes, where only the last one counts.
- **Keys, tokens, settings,** and everything that can be rebuilt.

### Against today

| | Today | With this model |
|---|---|---|
| Tablet to website | Everything visible, about 1 MB, at each new chapter | The new rows |
| Website to tablet | Numbered edits, replayed until confirmed | The same path as the other way |
| Conflicts | One field at a time, by comparing two clocks; links and deletions not checked | All of them, without clocks |
| A third device | Not possible | As the second |

### Tried

[`sync_trial.py`](model-trial/sync_trial.py) simulates the cases above, then 300 random changes on three devices with wrong clocks and breaks. All three end with the same rows and show the same values. It says nothing about real networks or speed.

### Growth

Nothing is erased, so the store grows. A row replaced long ago, and held by every device, can be dropped once a year. A device that comes back after that starts again from a full copy.

## 7. Can Lua do this?

Yes. Lua has no `class` keyword, but its tables and metatables give the same result, and KOReader's own windows are made that way (`Widget:extend{...}`).

| Idea | In Lua | Worth it here? |
|---|---|---|
| **Polymorphism** | Each kind has its own `actions()`; the caller does not ask which kind it is | **Yes.** It is the cure for the guessing of today |
| **Encapsulation** | A module keeps its `local` functions to itself. Only `Store` knows SQL | **Yes, above all.** Screens never touch a table |
| **Inheritance** | One metatable behind another | **Two levels at most**, as in the diagrams. Deeper is hard to follow |
| Private fields | Possible, but slow and heavy | No. A naming habit is enough |

What it could look like:

```lua
local Entity = {}
Entity.__index = Entity
function Entity:actions() return {} end

local Place = setmetatable({}, { __index = Entity })
Place.__index = Place
function Place:actions() return { "evolution", "map" } end

-- The kind is chosen once, when the row is read
local KINDS = { place = Place, person = Person, group = Group, term = Term }
local entity = setmetatable(row, KINDS[kindOf(row)])
entity:actions()  --> evolution, map
```

This costs nothing on the tablet: all the entries of one kind share the same small table of functions, and a row stays a plain table.

**The website uses the same classes in JavaScript.** The two programs share the tables, the rules and a file of test cases, not the code.

### Five modules, one job each

| Module | Only it may | Must not |
|---|---|---|
| `Store` | Read and write SQLite | Know about pages or screens |
| `Model` | Say what a person, a link or a group can do | Read files |
| `View` | Decide what is known at this page, in this story | Change data |
| `Kinship` | Work out relatives | Save them |
| `Sync` | Exchange numbered changes | Decide who wins: the model does |

## 8. Decided with the reader on 31 December

### Descriptions stay compact, as today

The sheet keeps its present form: **this book first, then one short text for each earlier book.**

- A description is a fact of **one entity in one book**. When a chapter changes it, the scan writes a new compact text that takes the place of the last one. It does not add a paragraph.
- The texts it replaces are kept, each with its position. Going back to chapter 5 shows the text of chapter 5.
- For an earlier book, the last text of that book is shown. It is read, not copied, and no AI request is needed.
- A correction by the reader replaces one text. The next scan starts from the corrected one.

### An entity can change kind

"Term" to "group", "place" to "person": possible, by hand, and always reversible.

- **On the sheet:** the pencil opens the editor, whose first line is "Kind: Term". Touching it lists the four kinds. The same on the website.
- **What follows:** names, descriptions, passages and links that still make sense. A link that no longer does, such as the parents of what became a place, is put aside and comes back if the change is undone.
- **When the AI disagrees with the kind,** it proposes, in the same review window as duplicates. It never changes a kind by itself.
- The kind is stored as a decision, with its source, so a later scan does not bring the old one back.

### One historical person in two series: one sheet

- The entity belongs to the **library**, above the series. Each fact stays tied to its book.
- The sheet shows the series being read first, then a short text for each other series, as it does today for earlier books.
- **Joined by the reader only.** Two novels may give one person different parents, a different age, even a different first name. The tree of each series uses the facts of that series alone.
- **Same language only,** by the rule "one book, one language". In two languages they remain two sheets.
- Nothing is shown from the other series beyond the page reached there.
