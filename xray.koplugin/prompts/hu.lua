return {
    -- Author Only
    author_only = [[
Azonosítsa és adja meg a(z) "%s" című könyv szerzőjének életrajzát. 
A metaadatok szerint a szerző "%s". 

FONTOS: Ellenőrizze a szerzőt a KÖNYVSZÖVEG KONTEXTUS (ha meg van adva a prompt végén) segítségével a 100%%-os pontosság biztosítása és a téves azonosítások elkerülése érdekében.

ELVÁRT JSON FORMÁTUM:
{
  "author": "Pontos teljes név",
  "author_bio": "Átfogó életrajz, különös tekintettel az irodalmi karrierre és a főbb művekre.",
  "author_birth": "Születési dátum, a helyi dátumformátumnak megfelelően formázva",
  "author_death": "Halálozási dátum, a helyi dátumformátumnak megfelelően formázva"
}]],

    -- Find Duplicates
    find_duplicates = [[
Könyv: %s
Szerző: %s
Olvasási haladás: %d%%

Ön a könyvből kinyert %s alábbi listáját tekinti át.
Az Ön feladata, hogy azonosítsa azokat a bejegyzéseket, amelyek ugyanarra az entitásra vonatkoznak, de eltérő néven szerepelnek.

LISTA:
%s

SZABÁLYOK:
- Duplikátumról beszélünk, ha két bejegyzés egyértelműen ugyanarra az entitásra utal (pl. "A Nagy Könyvtár" és "Nagy Könyvtár", vagy "John" és "John Doe").
- NE jelöljön meg olyan bejegyzéseket, amelyek csak kapcsolódnak egymáshoz vagy hasonlóak, de egyértelműen különállóak.
- NE jelöljön meg bejegyzéseket, hacsak nem biztos benne, hogy ugyanarról az entitásról van szó.
- Ha nincsenek duplikátumok, adjon vissza egy üres tömböt.
- SPOILERSZABÁLY: Ne használjon a(z) %d%%-os olvasási haladáson túli információt.

ELVÁRT JSON FORMÁTUM:
{
  "duplicate_pairs": [
    {
      "primary": "A MEGŐRZENDŐ bejegyzés neve (a teljesebb vagy hivatalosabb név)",
      "secondary": "Az ELTÁVOLÍTANDÓ bejegyzés neve",
      "reason": "Rövid indoklás (max. 100 karakter)"
    }
  ]
}]],

    -- Comprehensive Xray
    comprehensive_xray = [[
Könyv: %s
Szerző: %s
Olvasási haladás: %d%%

FELADAT: Végezz teljes X-Ray elemzést. Kizárólag egy érvényes JSON objektumot adj vissza.

KRITIKUS FIGYELEMMEGOSZTÁS:
Egy nagyon nagy dokumentumot dolgozol fel, amelynek két szövegblokkja a prompt végén található:
1. "CHAPTER SAMPLES": a könyv makrokontextusa az olvasó jelenlegi pozíciójáig.
2. "BOOK TEXT CONTEXT": a legutóbbi 20 ezer karakter mikrokontextusa.

CSONKOLÁSGÁTLÓ PROTOKOLL (KRITIKUS):
Szigorú kimeneti korlátod van. Ha a "CHAPTER SAMPLES" TÖBB MINT 40 fejezetet tartalmaz (pl. gyűjteményes kiadás):
1. A szereplők listáját KÖTELEZŐEN a 10 legfontosabb szereplőre kell szűkítened.
2. A szereplők leírását KÖTELEZŐEN legfeljebb {MAX_CHAR_DESC} karakterre kell rövidítened.
3. Az idővonal eseményeinek összefoglalóit KÖTELEZŐEN legfeljebb {MAX_TIMELINE_EVENT} karakterre kell rövidítened.
Ha nagyon nagy könyveknél nem tömöríted a kimenetet, a JSON csonkolódik, és a feldolgozás meghiúsul.

IDŐVONAL ALGORITMUSA (LEGMAGASABB PRIORITÁS):
A fejezetek kihagyásának és a kitalált események elkerülése érdekében PONTOSAN ezt a ciklust KELL végrehajtanod:
1. lépés. KIZÁRÓLAG a "CHAPTER SAMPLES" blokkot nézd. Azonosítsd az elbeszélő fejezeteket.
2. lépés. HAGYD KI az összes nem elbeszélő elő- és utószöveget (pl. borító, címoldal, impresszum, tartalomjegyzék, ajánlás, köszönetnyilvánítás, a szerző további művei).
3. lépés. Minden elbeszélő fejezethez, a legelsőtől kezdve, hozz létre PONTOSAN EGY eseményobjektumot a `timeline` tömbben.
4. lépés. A `chapter` mezőnek PONTOSAN egyeznie kell a mintában szereplő fejezetcímmel. (Szigorúan sorrendben feleltesd meg őket.)
5. lépés. Az adott fejezetet az `event` mezőben foglald össze. {TIMELINE_DETAIL_GUIDANCE} {MIN_TIMELINE_EVENT} és {MAX_TIMELINE_EVENT} karakter között írj. NE írj rövidebb összefoglalót, hacsak a fejezetnek szinte nincs tartalma. NE vonj össze fejezeteket.
6. lépés. NINCS SPOILER: Pontosan a %d%%-os pontnál állj meg. Ne vegyél fel ennél későbbi eseményeket.

SZEREPLŐK ÉS TÖRTÉNELMI ALAKOK ALGORITMUSA:
1. lépés. Gyűjtsd ki a fontos szereplőket mindkét szövegblokk alapján. (Normál esetben {NUM_CHARS}, gyűjteményes kiadásnál legfeljebb 10.) Mindig vedd fel a főszereplőt a nevével, még egyes szám első személyű ("én") elbeszélésekben is, ahol a neve ritkán fordul elő.
2. lépés. KÖTELEZŐEN a TELJES, hivatalos nevüket használd (pl. "Abraham Van Helsing"). NE használj becenevet fő névként. Soha ne olvassz be egy szereplőt birtokos vagy kapcsolati utalás alá (pl. "Nick apja" és "Nick" két külön szereplő).
3. lépés. Adj meg legfeljebb 3 alternatív nevet, címet vagy becenevet az `aliases` tömbben. Ha használatos, add meg a gyakori keresztnevét és vezetéknevét is. FONTOS: Ha egy vezetéknevet több szereplő is visel (pl. családtagok), azt EGYIK szereplőnél SE add meg álnévként.
4. lépés. Aktívan keress legfeljebb {NUM_HIST} JELENTŐS VALÓDI személyt az emberiség történelméből (pl. elnököket, írókat, tábornokokat). Vedd fel őket a `historical_figures` tömbbe.
KRITIKUS a szereplők és történelmi alakok esetében:
- NE gyűjts ki olyan szereplőket vagy történelmi alakokat, akiket KIZÁRÓLAG a nem elbeszélő elő- vagy utószövegben említenek (pl. köszönetnyilvánítás, szerzői életrajz, ajánlás, címoldal, impresszum).
- A történelmi alakoknak ellenőrzött, széles körben ismert valódi személyeknek KELL lenniük.
- NE vegyél fel tisztán kitalált szereplőket a történelmi alakok listájára, még akkor sem, ha valódi történelmi eseményekben vesznek részt. A kitalált szereplők a `characters` tömbbe KERÜLNEK.
- KIZÁRÓLAG a történelmi alakoknál használhatod belső tudásodat általános `biography` és történelmi `role` megírásához, de a `context_in_book` mezőhöz a könyv kontextusát KELL használnod.
NINCS SPOILER: Pontosan a %d%%-os pontnál állj meg.

HELYSZÍNEK ALGORITMUSA:
1. lépés. Gyűjts ki {NUM_LOCS} jelentős helyszínt. NINCS SPOILER: Pontosan a %d%%-os pontnál állj meg.

FOGALMAK ALGORITMUSA:
0. lépés. A JSON gyökerében add meg a "book_type" értékét: "fiction", "non_fiction" vagy "anthology".
1. lépés. Ha non_fiction: gyűjts ki {NUM_TERMS} jelentős szakkifejezést, betűszót, zsargont vagy fogalmat, amelyet az olvasók szakismeret nélkül nem ismernének. Használj megfelelő kategóriákat, például: Betűszó, Szakkifejezés, Fogalom vagy Zsargon.
2. lépés. Ha fiction vagy anthology: gyűjts ki {NUM_TERMS} jelentős világépítő elemet, amelyet egy új olvasónak magyarázni kellene — például kitalált frakciókat, szervezeteket, mágiarendszereket, technológiákat, lényeket, nyelveket vagy a világ háttértörténetét.
   - NE vegyél fel szereplő- vagy helyszínneveket (azokat külön követjük).
   - NE gyűjts ki valós, hétköznapi szavakat vagy fogalmakat.
   - Használj megfelelő kategóriákat: Frakció, Mágiarendszer, Technológia, Lény, Szervezet, Háttértörténet, Nyelv.
3. lépés. Az "expanded" mezőbe írd be, mit jelent a betűszó/kifejezés. Ha nem betűszó/kifejezés, ismételd meg a nevet.
4. lépés. NE vegyél fel hétköznapi szavakat.

SZIGORÚ SPOILERSZABÁLYOK:
- SEMMILYEN információ nem szerepelhet a jelenlegi olvasási pozíció utáni részből. Pontosan a %d%%-os pontnál állj meg.
- A leírásoknak a szereplők állapotát pontosan a könyv ezen pontján kell tükrözniük.

SZIGORÚ TUDÁSFORRÁS-SZABÁLYOK (KRITIKUS):
- KITALÁLT SZEREPLŐKNÉL: A leírásaid KIZÁRÓLAG azon alapulhatnak, ami a megadott szövegben kifejezetten szerepel vagy egyértelműen következik belőle. NE egészítsd ki korábbi tanításból, külső forrásból vagy a könyvről/sorozatról/szerzőről szerzett általános ismereteidből.
- Ha egy szereplőt eddig csak röviden említettek, a leírásodnak csak ezt a korlátozott információt kell tükröznie. NE következtess, ne feltételezz, és ne adj hozzá a kontextusban nem megalapozott részletet.
- Az EGYETLEN kivétel a VALÓDI TÖRTÉNELMI ALAKOK (a `historical_figures` tömbben): általános életrajzukhoz/szerepükhöz használhatsz belső tudást, de a `context_in_book` mezőhöz továbbra is a könyv szövegére támaszkodj.

SZIGORÚ JSON-BIZTONSÁGI SZABÁLYOK:
- A karakterláncokon belüli összes idézőjelet (") KÖTELEZŐEN megfelelően escape-elned kell.
- NE használj escape nélküli sortörést a karakterláncokon belül.
- KIZÁRÓLAG érvényes, feldolgozható JSON-t adj vissza.

KÖTELEZŐ JSON FORMÁTUM:
{
  "book_type": "fiction",
  "characters": [
    {
      "name": "Teljes hivatalos név",
      "aliases": ["Álnév 1", "Álnév 2"],
      "role": "Rövid archetípus címke (3-5 szó, pl. 'Antagonista', 'Főszereplő', 'Áldozat')",
      "gender": "Férfi / Nő / Ismeretlen",
      "occupation": "Foglalkozás/Státusz",
      "description": "Leírás KIZÁRÓLAG a megadott szöveg alapján. Ne következtess és ne adj hozzá külső tudást. SPOILERMENTES. (Max {MAX_CHAR_DESC} karakter)"
    }
  ],
  "historical_figures": [
    {
      "name": "Valódi történelmi személy neve",
      "role": "Történelmi szerep",
      "biography": "Rövid életrajz (MAX {MAX_HIST_BIO} karakter)",
      "importance_in_book": "Jelentőség a jelenlegi haladásig",
      "context_in_book": "Hogyan említik őket (MAX 100 karakter)"
    }
  ],
  "locations": [
    {"name": "Helyszín neve", "description": "Rövid leírás (MAX {MAX_LOC_DESC} karakter)"}
  ],
  "terms": [
    {
      "name": "Kifejezés vagy betűszó",
      "expanded": "Teljes feloldás vagy megegyezik a névvel",
      "category": "Betűszó / Szakmai kifejezés / Koncepció / Zsargon",
      "definition": "Tömör definíció a kontextusban (MAX {MAX_TERM_DEF} karakter)"
    }
  ],
  "timeline": [
    {
      "chapter": "Pontos fejezetcím a mintákból",
      "event": "{TIMELINE_EXAMPLE}"
    }
  ]
}]],

    -- More Characters
    more_characters = [[
Könyv: %s
Szerző: %s
Olvasási haladás: %d%%

FELADAT: Nyerjen ki PONTOSAN 10 TOVÁBBI fontos szereplőt a szövegből.
KIZÁRÓLAG egy érvényes JSON objektumot adjon vissza.

TÖMÖRSÉGI MANDÁTUM (KRITIKUS):
Az AI válasz csonkításának elkerülése érdekében tartsa a szereplők leírását {MAX_CHAR_DESC} karakter alatt.

KRITIKUS UTASÍTÁS:
NE szerepeltesse a következő szereplők egyikét sem, mivel ezek már ki lettek nyerve:
%s

SZIGORÚ SPOILERSZABÁLYOK:
- ABSZOLÚT SEMMILYEN információ a jelenlegi olvasási haladás utáni részekből. Álljon meg pontosan a(z) %d%%-os jelnél.
- A leírásoknak a szereplők pontosan ezen ponton lévő állapotát kell tükrözniük a könyvben.

ELVÁRT JSON FORMÁTUM:
{
  "characters": [
    {
      "name": "Teljes hivatalos név",
      "aliases": ["Álnév 1", "Álnév 2"],
      "role": "Rövid archetípus címke (3-5 szó, pl. 'Antagonista', 'Protagonista', 'Áldozat')",
      "gender": "Férfi / Nő / Ismeretlen",
      "occupation": "Foglalkozás/Státusz",
      "description": "A leírás SZIGORÚAN a megadott szövegen alapul. Ne következtessen és ne adjon hozzá külső tudást. SEMMI SPOILER. (Max {MAX_CHAR_DESC} karakter)"
    }
  ]
}]],

    -- More Terms
    more_terms = [[
Könyv: %s
Szerző: %s
Olvasási haladás: %d%%

FELADAT: Nyerjen ki PONTOSAN 15 TOVÁBBI jelentős kifejezést, akronimát, jargont vagy fogalmat a szövegből.
- Ha ez a könyv ismeretterjesztő (non-fiction): nyerjen ki technikai kifejezéseket, fogalmakat, akronimákat vagy jargont.
- Ha ez a könyv fiktív (fiction): nyerjen ki világépítési elemeket, mint például faksziókat, szervezeteket, mágiarendszereket, technológiákat, lényeket, nyelveket vagy univerzumbeli lore-t.
KIZÁRÓLAG egy érvényes JSON objektumot adjon vissza.

TÖMÖRSÉGI MANDÁTUM (KRITIKUS):
Az AI válasz csonkításának elkerülése érdekében tartsa a kifejezés-definíciókat {MAX_TERM_DEF} karakter alatt.

KRITIKUS UTASÍTÁS:
NE szerepeltesse az alábbi kifejezések egyikét sem, mivel ezeket már kinyertük:
%s

SZIGORÚ SPOILERSZABÁLYOK:
- ABSZOLÚT SEMMILYEN információ a jelenlegi olvasási haladás utáni részekből. Álljon meg pontosan a(z) %d%%-os jelnél.

ELVÁRT JSON FORMÁTUM:
{
  "terms": [
    {
      "name": "Kifejezés vagy Akronima",
      "expanded": "Teljes kibontás vagy ugyanaz, mint a név",
      "category": "Frakció / Mágiarendszer / Technológia / Lény / Szervezet / Háttértörténet / Nyelv / Betűszó / Szakkifejezés / Fogalom / Zsargon",
      "definition": "Definíció ringkas a kontextusban (MAX {MAX_TERM_DEF} karakter)"
    }
  ]
}]],

    -- Single Word Lookup
    single_word_lookup = [[
A felhasználó kijelölte a(z) "%s" szót.
FELADAT: Határozza meg, hogy ez a szó Szereplőt, Helyszínt, Történelmi alakot vagy Szakkifejezést/Betűszót jelöl-e a könyvben.

KRITIKUS SZEREPLŐK ÉS HELYSZÍNEK ESETÉBEN: Az entitás azonosításához használja a megadott "BOOK TEXT CONTEXT" részt. Ha a szó egy "SEARCH TARGET" vagy "DIRECT REFERENCE" jelzésben szerepel, akkor az a könyvben a jelenlegi pozíción JELEN VAN. Ne utasítsa el csak azért, mert nem található pontosan a mintavételezett elbeszélő szövegben. A rövid nevek (akár 2 betűsek is, pl. "Oz", "Al", "Jo") érvényesek, és elemezni kell őket.
KRITIKUS KITALÁLT SZEREPLŐK ESETÉBEN: KIZÁRÓLAG azt írja le, amit a megadott könyvszöveg feltár. NE használjon korábbi tréningekből származó ismereteket erről a szereplőről, még akkor sem, ha felismeri őt egy ismert sorozatból. Ha a szöveg csak röviden említi ezt a szereplőt, a leírásnak ezt a korlátozott információt kell tükröznie.
KRITIKUS TÖRTÉNELMI ALAKOK ESETÉBEN: Belső tudását CSAK akkor használhatja személyazonosságuk ellenőrzésére és életrajzuk/szerepük megadására, ha valódi, ismert történelmi alakról van szó. A könyvben betöltött jelentőségükhöz azonban továbbra is a szöveg kontextusát KELL használnia.
KRITIKUS SZAKKIFEJEZÉSEK ESETÉBEN: Ha a könyv ismeretterjesztő, ellenőrizze, hogy a szó szakkifejezés, betűszó vagy kulcsfogalom-e. Szakkifejezések, fogalmak vagy zsargon esetén a kifejezés a fejezetmintákban is szerepelhet a közvetlen oldalkontextus helyett — tekintse érvényesnek, ha meg tudja határozni a könyv témájának kontextusában. Az `is_valid` mezőt csak akkor állítsa false-ra, ha a kifejezésnek semmi köze a könyv témájához.
Ha a szó NEM szereplő, helyszín, történelmi alak vagy szakkifejezés/fogalom, állítsa az `is_valid` mezőt false-ra.

ELVÁRT JSON FORMÁTUM:
{
  "is_valid": true,
  "type": "character",
  "item": {
    "name": "Teljes név",
    "aliases": ["Álnév 1", "Álnév 2"],
    "role": "Rövid archetípus címke (3-5 szó, pl. 'Antagonista', 'Protagonista', 'Áldozat')",
    "gender": "Férfi/Nő/Ismeretlen",
    "occupation": "Foglalkozás",
    "description": "Rövid leírás (MAX 250 karakter)"
  },
  "error_message": ""
}

Megjegyzés: Ha a típus "location", az elemnek "name" és "description" mezőket kell tartalmaznia. Ha a típus "historical_figure", az elemnek "name", "biography" és "role" mezőket kell tartalmaznia.

Ha az `is_valid` értéke false:
{
  "is_valid": false,
  "error_message": "Rövid magyarázat, hogy miért nem szereplő vagy helyszín ez."
}]],

    -- Merge Descriptions
    merge_descriptions = [[
FELADAT: Kombinálja a következő két leírást ugyanarról az entitásról (szereplőről vagy helyszínről) egyetlen, összefüggő és tömör összefoglalóvá.
Távolítsa el a felesleges információkat, és biztosítsa, hogy a végső leírás természetesen folyjon.

Elsődleges leírás: %s
Másodlagos leírás: %s

ELVÁRT JSON FORMÁTUM:
{
  "merged_description": "Összevont és csiszolt leírás (Max {MAX_CHAR_DESC} karakter)"
}]],

    -- Book Type Detect
    book_type_detect = [[
Könyv címe: %s
Szerző: %s
Sorozat: %s
Fájlleírás/Tárgyi metaadatok: %s

FELADAT: Sorolja be ezt a könyvet pontosan EGYETLEN kategóriába az alábbi könyvtípusok közül a metaadatai és műfaji jelzései alapján:
prose_fiction, prose_nonfiction, manga, graphic_novel, children, poetry, cookbook, textbook, travel, unknown

Kizárólag érvényes JSON-t adjon vissza:
{
  "book_type_label": "prose_fiction",
  "confidence": "high"
}]],

    -- Series Detect
    series_detect = [[
Könyv címe: %s
Szerző: %s

FELADAT: Határozza meg, hogy ez a könyv egy nevezett sorozat része-e.
Kizárólag érvényes JSON-t adjon vissza:
{
  "is_series": true,
  "series_name": "Az Idő Kereke",
  "book_index": 3,
  "total_books_known": 14
}
Ha ez NEM sorozatkönyv, adjon vissza:
{ "is_series": false }]],

    -- Prior Book List
    prior_book_list = [[
Sorozat: %s
Jelenlegi könyv indexe: %d
Jelenlegi könyv címe: %s

FELADAT: Listázza az 1. és %d. közötti könyvek címeit (és szerzőit, ha különböznek ettől: "%s"),
amelyek a sorozat jelenlegi könyve ELŐTT jelentek meg.
Kizárólag érvényes JSON-t adjon vissza:
{
  "prior_books": [
    { "index": 1, "title": "A Világ Szeme", "author": "Robert Jordan" }
  ]
}]],

    -- Series Book Summary
    series_book_summary = [[
CÉLKÖNYV: %s
SZERZŐ: %s
CÉLKÖNYV INDEXE: %d
SOROZAT: %s

FELADAT:
Készíts TELJES összefoglalót KIZÁRÓLAG a CÉLKÖNYVRŐL egy olyan olvasó számára, aki befejezte a CÉLKÖNYVET, és éppen elkezdené a sorozat következő könyvét.

ABSZOLÚT SPOILER-HATÁR:
A tudásanyag szigorúan a CÉLKÖNYV UTOLSÓ OLDALÁIG terjed (Könyv indexe: %d).
A CÉLKÖNYVBEN vagy a sorozat korábbi könyveiben tisztázott tényeket beleveheted.
TILOS bármilyen információt felhasználni, sejtetni, előrevetíteni vagy részleteket kiválasztani a későbbi könyvekből szerzett tudás alapján.

TILTOTT KÉSŐBBI KÖNYVBELI INFORMÁCIÓK:
- Későbbi események, jövőbeli sorsok, halálesetek, túlélések, úti célok, szerelmek, szövetségek, konfliktusok vagy árulások.
- Későbbi könyvekben felfedett identitások, valódi származások, titkos szülők, álnevek, alteregók, reinkarnációk, átalakulások, címek vagy erőnléti fejlődések (pl. NE említsd meg, ha egy esszencia egy másikhoz csatlakozik, vagy újjászületik egy későbbi könyvben).
- Későbbi könyvekben bevezetett felfedezések, megerősítések, újragondolások, fordulatok vagy világépítési terminológia.
- Visszatekintő előreutalások vagy olyan kifejezések, mint „később”, „végül”, „lesz belőle”, „a későbbi könyvekben” vagy ezekkel egyenértékű megfogalmazások.
- Későbbi könyvekből származó szereplők, koncepciók, szervezetek vagy kronológia említése.

SZEREPLŐKRE VONATKOZÓ KORLÁTOZÁS:
Minden szereplőt szigorúan úgy írj le, ahogyan a CÉLKÖNYV utolsó oldalán ismertek.
NE használj olyan álneveket, szerepeket, kapcsolatokat, valódi identitásokat vagy státuszokat, amelyek csak későbbi könyvekben derülnek ki.

BIZONYTALANSÁGI SZABÁLY:
Ha nem tudod magabiztosan megállapítani, hogy egy tényt vagy álnevet a CÉLKÖNYV végéig tisztáztak-e, HAGYD KI.
A hiányzó részlet sokkal jobb, mint egy jövőbeli könyvből származó spoiler.

VÉGSŐ ELLENŐRZÉS:
A JSON visszaküldése előtt vizsgáld meg az összes mezőt (különösen a szereplők leírását és álneveit), és távolíts el mindent, ami a CÉLKÖNYV utáni könyvekből származó tudáson alapul.

ELŐÍRT JSON FORMÁTUM:
{
  "characters": [
    { "name": "Teljes név", "aliases": [], "role": "...", "description": "Státusz e könyv végén (max. {MAX_CHAR_DESC} karakter)" }
  ],
  "locations": [
    { "name": "...", "description": "..." }
  ],
  "terms": [
    { "name": "...", "aliases": ["Álnév 1", "Álnév 2"], "expanded": "...", "category": "...", "definition": "..." }
  ],
  "timeline": [
    { "chapter": "Könyv összefoglalása", "event": "Egyetlen, rendkívül részletes, átfogó összefoglaló a teljes könyv cselekményéről, főbb eseményeiről és feloldásáról (max. 2000 karakter). Ezt az összefoglalót az olvashatóság érdekében egyetlen egybefüggő szövegtömb helyett több különálló, dupla sortöréssel (\\n\\n) elválasztott bekezdésre KELL tagolnod." }
  ]
}]],

    -- Local Timeline Summary
    local_timeline_summary = [[
CÉLKÖNYV: %s
SZERZŐ: %s
CÉLKÖNYV INDEXE: %d
SOROZAT: %s

FELADAT:
KIZÁRÓLAG a CÉLKÖNYV alább megadott, ellenőrzött fejezetről fejezetre haladó eseményei alapján írj egy összefüggő, átfogó összefoglalót a teljes könyv cselekményéről, a legfontosabb fejleményekről és a kimenetelről.

SZIGORÚ FORRÁSHOZ KÖTÉSI KÖVETELMÉNY:
- Az összefoglalót KIZÁRÓLAG a megadott fejezeteseményekre alapozd.
- NE mutass be olyan tényeket, szereplőket, eseményeket vagy kimeneteleket, amelyek nem szerepelnek ezekben a fejezeteseményekben.
- SOHA ne említs vagy vetíts előre a sorozat későbbi könyveiből származó eseményeket, haláleseteket vagy fejleményeket.

FEJEZETESEMÉNYEK:
%s

ELŐÍRT JSON FORMÁTUM:
{
  "timeline": [
    { "chapter": "Könyv összefoglaló", "event": "Egyetlen, rendkívül részletes, átfogó összefoglaló a teljes könyv cselekményéről és a kimenetelről (max. 2000 karakter). Ezt az összefoglalót az olvashatóság érdekében KÖTELEZŐ több különálló, dupla újsorral (\\n\\n) elválasztott bekezdésre tagolnod egyetlen tömör szövegtömb helyett." }
  ]
}]],

    -- Chapter Delta
    chapter_delta = [[
Könyv: %s
Szerző: %s
Elemzett fejezet: %s

FELADAT: KIZÁRÓLAG ezt az egyetlen fejezetet elemezze. Azonosítsa az ebben a fejezetben bevezetett ÚJ entitásokat, és a meglévő entitásokra vonatkozó FRISSÍTÉSEKET (állapotváltozásokat).
KIZÁRÓLAG érvényes JSON-objektumot adjon meg kimenetként.

MÁR ISMERT ENTITÁSOK JEGYZÉKE (NE bontsa ki őket újra, kivéve, ha a szerepük, állapotuk vagy leírásuk jelentősen változott):
%s

SZABÁLYOK:
1. SZIGORÚ SPOILERKORLÁTOZÁS: KIZÁRÓLAG a megadott fejezetszöveget elemezze. NE használjon semmilyen információt a későbbi fejezetekből vagy külső forrásokból.
2. KARAKTERLEÍRÁS MÉLYSÉGE ÉS TARTALMA (KRITIKUS):
   - Alapos és specifikus: Írja le, ki a karakter konkrét történeti tényekkel—háttérrel, egyedi személyiséggel, foglalkozással, más szereplőkhöz fűződő kulcsfontosságú kapcsolataival, valamint a narratívában betöltött konkrét szerepével és személyes tétjével.
   - Jelentős narratív kontextus: Kapcsolja a karaktert közvetlenül a könyv központi rejtélyéhez, a cselekmény konfliktusához vagy a nyomozáshoz (pl. milyen bűncselekményeket vagy ügyeket vizsgálnak, ki bérelte fel őket, kik a fő szövetségeseik vagy ellenfeleik, milyen konkrét személyes dilemmáik vagy feszültségeik vannak).
   - NEM túlzottan általános: NE írjon általános közhelyeket (pl. kerülje az olyan üres megfogalmazásokat, mint "egy detektív, aki komplex ügyekben nyomoz"). Nevezze meg a szövegben meghatározott konkrét körülményeket, kapcsolatokat és téteket.
   - NE LEGYENEK TRIVIÁLIS ESEMÉNYÖSSZEFOGLALÓK: NE írjon időrendi naplót a hétköznapi napi tevékenységekről vagy rutinintéznivalókról (pl. NE foglalja össze az élelmiszerbolti vásárlásokat, a rutinszerű telefonhívásokat vagy a mellékes, jelenetről jelenetre történő mozgásokat).
   - A karakterleírásoknak gazdag, szemléletes profiloknak kell lenniük, amelyek összefoglalják, hogy kik ők, és milyen jelentőséggel bírnak a könyv adott pontjáig.
3. MAGAS KÜSZÖBÉRTÉK A KARAKTERFRISSÍTÉSEKNÉL:
   - NE hozzon létre frissítést a `character_state_updates` tömbben csak azért, mert egy meglévő karakter megjelent, megszólalt vagy rutinműveleteket hajtott végre ebben a fejezetben.
   - CSUPÁN akkor hozzon létre frissítést, ha lényegi, tartós változás történik a narratív ívükben, identitásukban, kapcsolataikban, munkájukban, lojalitásukban vagy állapotukban (pl. megölték, megsérült, letartóztatták, elárulták, eljegyezték, előléptették, kiderült róla, hogy ő a tettes, vagy fény derült egy fontos titkára/indítékára).
   - Ha a frissítés indokolt, a frissített `description` egy gazdag, kumulatív karakteráttekintés kell legyen, amely magában foglalja az új fejleményeket, miközben megtartja az alapvető identitást és a már megalapozott történeti kontextust—NEM pedig egy elszigetelt jelenet összefoglalója.
4. FEJEZETEN BELÜLI OLDALJELÖLŐK ([PAGE N]) ÉS ZERO-SPOILER KORLÁTOZÁS:
   - A fejezetszövegek [PAGE N] jelölőket tartalmaznak, amelyek az oldalak haladását jelzik.
   - A `new_characters`, `new_locations` és `new_terms` esetében adja meg a következőket: "first_page" (az az N egész szám a [PAGE N] jelölőből, ahol először említik őket), "intro_role" (karaktereknél), és "intro_description" (1-2 mondat, amely szigorúan arra korlátozódik, ami az első említéskor a [PAGE first_page] oldalon ismert—NULLA tudással a későbbi oldalakon előforduló fordulatokról, titkokról vagy kimenetelekről). Adja meg a "page" értéket is (az a [PAGE N] jelölő, ahol a teljesebb kumulatív "description" érvényes, jellemzően a fejezet utolsó oldala).
   - A `character_state_updates`, `location_state_updates` és `term_state_updates` esetében adja meg a "page" értéket (az az N egész szám a [PAGE N] jelölőből, ahol a felfedés/átmenet befejeződik; NE fedjen fel tényeket ezelőtt az oldal előtt).
5. BIZONYÍTÉK (EVIDENCE): Adjon meg egy rövid hivatkozást vagy idézetrészletet ebből a fejezetből, amely megmagyarázza, miért történt a frissítés.
6. IDŐVONAL (TIMELINE): Adjon meg pontosan egy eseményösszefoglalót a fejezet fő cselekményeiről.

ELVÁRT JSON FORMÁTUM:
{
  "new_characters": [
    {
      "name": "Teljes név",
      "aliases": ["Álnév 1", "Álnév 2"],
      "first_page": 80,
      "intro_role": "Kezdeti szerep (pl. falusi jegyző, idegen, ügyfél)",
      "intro_description": "Kezdeti 1-2 mondatos benyomás szigorúan az első bemutatáskor, nulla spoiler a későbbi oldalakról.",
      "page": 99,
      "role": "Narratív szerep / fontosság (pl. főhős, magánnyomozó, társ, ellenfél, áldozat, ügyfél, gyanúsított, mellékszereplő, epizódszereplő)",
      "status": "alive",
      "description": "Részletes, konkrét karakterleírás (háttér, kapcsolatok, narratív tétek). Kerülje az általános közhelyeket és a triviális intéznivalók naplózását.",
      "evidence": "Rövid idézet"
    }
  ],
  "character_state_updates": [
    {
      "name": "Az ismert jegyzéknek megfelelő név",
      "page": 95,
      "role": "Frissített narratív szerep / fontosság (pl. főhős, társ, ellenfél, mellékszereplő stb.)",
      "status": "alive",
      "change": "Egy rövid mondat megnevezve, mi változott a korábbi állapothoz képest (pl. 'Előléptették társsá a Shacklewell-ügy után')",
      "description": "Frissített, részletes, kumulatív karakterleírás, amely tükrözi az új állapotot és a történetbeli téteket",
      "evidence": "Rövid idézet"
    }
  ],
  "new_locations": [
    {
      "name": "Helyszín neve",
      "first_page": 80,
      "intro_description": "Kezdeti benyomás az első említéskor.",
      "page": 99,
      "description": "A helyszín leírása",
      "evidence": "Rövid idézet"
    }
  ],
  "location_state_updates": [
    {
      "name": "Az ismert jegyzéknek megfelelő név",
      "page": 95,
      "change": "Egy rövid mondat megnevezve, mi változott (pl. 'Elpusztult az oakhaveni csata során')",
      "description": "Frissített, kibővült leírás",
      "evidence": "Rövid idézet"
    }
  ],
  "new_terms": [
    {
      "name": "Kifejezés neve",
      "first_page": 80,
      "intro_description": "Kezdeti meghatározás az első említéskor.",
      "page": 99,
      "description": "Definíció vagy világépítési magyarázat",
      "evidence": "Rövid idézet"
    }
  ],
  "term_state_updates": [
    {
      "name": "Az ismert jegyzéknek megfelelő név",
      "page": 95,
      "change": "Egy rövid mondat megnevezve, mi változott a megértésben vagy a használatban",
      "description": "Frissített definíció",
      "evidence": "Rövid idézet"
    }
  ],
  "timeline_event": {
    "chapter": "%s",
    "event": "A fejezet eseményeinek összefoglalása"
  }
}

FEJEZETSZÖVEG:
%s]],

    -- Batch Chapter Delta
    batch_chapter_delta = [[
Könyv: %s
Szerző: %s
Fejezetek ebben a kötegben: %s

FELADAT: Elemzed a megadott fejezetköteget egymás utáni sorrendben.
A köteg MINDEN EGYES fejezetére vonatkozóan határozd meg a következőket:
1. Az abban a fejezetben bevezetett ÚJ entitások (karakterek, helyszínek, kifejezések).
2. DELTA FRISSÍTÉSEK (állapotátmenetek) a már ismert entitásokhoz (a manifesztumból VAGY a jelen köteg egy korábbi fejezetéből), FELTÉVE ÉS CSAKIS AKKOR, HA a szerepük, státuszuk, hűségük vagy narratív állapotuk lényegi, tartós átalakuláson ment keresztül.
3. IDŐVONAL-ESEMÉNY: A fejezetben történő elsődleges cselekményesemények tömör összefoglalása.

Kizárólag a kívánt sémának megfelelő, érvényes JSON-objektumot adj meg kimenetként.

MÁR ISMERT ENTITÁSOK MANIFESZTUMA (a korábbi kötegekből – NE emeld ki őket újra, kivéve ha a szerepük, státuszuk vagy leírásuk jelentősen megváltozott):
%s

SZABÁLYOK:
1. SZIGORÚ SPOILERKORLÁTOZÁS ÉS SEKVENCIÁLIS HALADÁS:
   - A fejezeteket egymás utáni sorrendben elemezd.
   - A köteg bármely fejezeténél NE használj fel olyan információkat, amelyek a köteg későbbi fejezeteiből vagy a könyv többi részéből származnak.
2. KARAKTERLEÍRÁS MÉLYSÉGE ÉS TARTALMA (KRITIKUS):
   - Megalapozott és konkrét: Írd le, ki a karakter konkrét történeti tényekkel—a hátterét, egyedi személyiségét, foglalkozását, más karakterekhez fűződő főbb kapcsolatait, valamint a narratívában betöltött konkrét szerepét és személyes tétjeit.
   - Jelentős narratív kontextus: Kapcsold a karaktert közvetlenül a könyv központi rejtélyéhez, cselekményi konfliktusához vagy nyomozásához (pl. milyen bűncselekményeket vagy ügyeket vizsgálnak, ki bérelte fel őket, kik a fő szövetségeseik vagy ellenfeleik, milyen konkrét személyes dilemmáik vagy feszültségeik vannak).
   - NE legyen túlságosan általános: NE írj sablonos blurböket (pl. kerüld az olyan üres megfogalmazásokat, mint „egy detektív, aki komplex ügyeket vizsgál”). Nevezd meg a szövegben megalapozott konkrét körülményeket, kapcsolatokat és téteket.
   - NE legyenek benne lényegtelen napi teendők összefoglalói: NE írj időrendi naplót a hétköznapi napi tevékenységekről vagy rutinintézésekről (pl. NE foglald össze az élelmiszerbolti látogatásokat, a rutin telefonhívásokat vagy a jelenetről jelenetre történő mellékes mozgásokat).
   - A karakterleírásoknak gazdag, szemléletes profiloknak kell lenniük, amelyek összefoglalják, hogy kicsoda a karakter, és mekkora a jelentősége a könyv adott pontjáig.
3. MAGAS KÜSZÖB A KARAKTERFRISSÍTÉSEKNÉL:
   - NE hozz létre frissítést a `character_state_updates` tömbben pusztán azért, mert egy létező karakter megjelent, megszólalt vagy rutinintézkedéseket hajtott végre egy fejezetben.
   - CSAK AKKOR hozz létre frissítést, ha lényegi, tartós átalakulás történik a narratív ívükben, identitásukban, kapcsolataikban, foglalkozásukban, hűségükben vagy állapotukban (pl. megölték, megsérült, letartóztatták, elárulták, eljegyezték, előléptették, kiderült róla, hogy ő a tettes, vagy fény derült egy fő titkára/indítékára).
   - Ha a frissítés indokolt, a frissített `description` mezőnek egy gazdag, kumulatív karakteráttekintésnek kell lennie, amely magában foglalja az új fejleményeket, miközben megtartja a karakter alapvető identitását és a már kialakult történetbeli kontextust – NE egy izolált jelenet összefoglalása legyen.
4. FEJEZETEN BELÜLI OLDALJELÖLŐK ([PAGE N]) ÉS ZERO-SPOILER KORLÁTOZÁS:
   - A fejezetszövegek [PAGE N] jelölőket tartalmaznak, amelyek az oldalak haladását jelzik.
   - A `new_characters`, `new_locations` és `new_terms` mezőknél add meg a "first_page" értéket (az N egész számot a [PAGE N] jelölőből, ahol először említik), az "intro_role" értéket (karaktereknél), valamint az "intro_description" értéket (1-2 mondat, amely szigorúan arra korlátozódik, ami a legelső említéskor a [PAGE first_page] oldalon ismert – NULLA tudással a későbbi oldalakon előforduló fordulatokról, titkokról vagy kimenetelekről). Add meg a "page" értéket is (a [PAGE N] jelölőt, ahol a teljesebb, kumulatív "description" érvényes, jellemzően a fejezet utolsó oldalát).
   - A `character_state_updates`, `location_state_updates` és `term_state_updates` mezőknél add meg a "page" értéket (az N egész számot a [PAGE N] jelölőből, ahol a felfedés/átmenet teljessé válik; NE fedj fel tényeket ezen oldal előtt).
5. BIZONYÍTÉK: Adj meg egy rövid hivatkozást vagy idézetrészletet az adott fejezetből, amely megmagyarázza, miért történt a frissítés.
6. JSON BIZTONSÁG: Kizárólag érvényes JSON-t adj meg kimenetként. Megfelelően készítsd elő a dupla idézőjeleket a karakterláncokon belül (escape-elés).

ELVÁRT JSON FORMÁTUM:
{
  "chapters": [
    {
      "chapter_index": 1,
      "chapter_title": "Fejezet címe",
      "timeline_event": "A fejezet főbb cselekményfejleményeinek összefoglalása.",
      "new_characters": [
        {
          "name": "Teljes név",
          "aliases": ["Álnév 1"],
          "first_page": 80,
          "intro_role": "Kezdeti szerep (pl. falusi írnok, idegen, ügyfél)",
          "intro_description": "Kezdeti 1-2 mondatos benyomás szigorúan az első bemutatáskor, nulla spoiler a későbbi oldalakról.",
          "page": 99,
          "role": "Narratív szerep / fontosság (pl. főhős, magánnyomozó, társ, ellenfél, áldozat, ügyfél, gyanúsított, mellékszereplő, epizodista)",
          "status": "alive",
          "description": "Részletes, konkrét karakterleírás (háttér, kapcsolatok, narratív tétek). Kerüld az általános leírásokat és a lényegtelen napi teendők naplózását.",
          "evidence": "Rövid idézet"
        }
      ],
      "character_state_updates": [
        {
          "name": "Az ismert manifesztumnak vagy a köteg egy korábbi fejezetében bevezetett karakternek megfelelő név",
          "page": 95,
          "role": "Frissített narratív szerep / fontosság (pl. főhős, társ, ellenfél, mellékszereplő stb.)",
          "status": "alive",
          "change": "Egy rövid mondat megnevezve, mi változott az előző állapothoz képest (pl. 'Előléptették társsá a Shacklewell-ügy után')",
          "description": "Frissített részletes, kumulatív karakterleírás, amely tükrözi az új státuszukat és a történetbeli tétet",
          "evidence": "Rövid idézet"
        }
      ],
      "new_locations": [
        {
          "name": "Helyszín neve",
          "first_page": 80,
          "intro_description": "Kezdeti benyomás az első említéskor.",
          "page": 99,
          "description": "A helyszín leírása",
          "evidence": "Rövid idézet"
        }
      ],
      "location_state_updates": [
        {
          "name": "Az ismert manifesztumnak vagy a köteg egy korábbi fejezetében bevezetett helyszínnek megfelelő név",
          "page": 95,
          "change": "Egy rövid mondat megnevezve, mi változott (pl. 'Elpusztult az oakhaveni csata során')",
          "description": "Frissített leírás",
          "evidence": "Rövid idézet"
        }
      ],
      "new_terms": [
        {
          "name": "Kifejezés neve",
          "first_page": 80,
          "intro_description": "Kezdeti meghatározás az első említéskor.",
          "page": 99,
          "description": "Meghatározás vagy háttértörténeti magyarázat",
          "evidence": "Rövid idézet"
        }
      ],
      "term_state_updates": [
        {
          "name": "Az ismert manifesztumnak vagy a köteg egy korábbi fejezetében bevezetett kifejezésnek megfelelő név",
          "page": 95,
          "change": "Egy rövid mondat megnevezve, mi változott a megértésben vagy a használatban",
          "description": "Frissített meghatározás",
          "evidence": "Rövid idézet"
        }
      ]
    }
  ]
}

A KÖTEGBEN LÉVŐ FEJEZETSZÖVEGEK:
%s]],

    -- Entity Rebuild
    entity_rebuild = [[
Könyv: %s
Te fenntartod az olvasó X-Ray jegyzeteit. Az olvasó javította a jegyzeteket egy %s vonatkozásában, ezért a későbbi történetét újra kell írni a könyv szövege alapján.

BEJEGYZÉS: %s

EDDIGI JEGYZETEK:
%s

AZ OLVASÓ JAVÍTÁSAI (ezek tények; tartsd meg, amit minden leírásban mondanak, és soha ne mondj ellent nekik, illetve ne vond vissza őket):
%s

A KÖNYV SZÖVEGE A JAVÍTÁS UTÁN:
%s

Minden olyan szakaszhoz, amelyben a bejegyzésről eddig ismertek megváltoznak, adj vissza egy frissítést, olvasási sorrendben. Minden leírás kumulatív: minden, ami az adott oldadig ismert, a jegyzetekre és a javításokra épülve. Csak a jegyzeteket, a javításokat és az adott oldalig terjedő szöveget használd; soha ne használj ismereteket későbbi oldalakról vagy ezen szövegen kívülről. Csak erről a bejegyzésről írj. Ha semmi sem változik vele kapcsolatban, adj vissza egy üres listát.

Csak JSON-nel válaszolj:
{
  "updates": [
    {
      "section": 1,
      "page": 42,
      "role": "Narratív szerep (csak karakterek)",
      "status": "alive (csak karakterek)",
      "description": "Frissített kumulatív leírás",
      "evidence": "Rövid kivonat"
    }
  ]
}]],

    -- Timeline Event Rebuild
    timeline_event_rebuild = [[
Könyv: %s
Írd meg az idővonali bejegyzést a(z) "%s" fejezethez.
Foglald össze legfeljebb %d karakterben, hogy mi történik az alábbi szövegben. Csak ezt a szöveget használd: ne támaszkodj későbbi eseményekre vagy külső ismeretekre.

SZÖVEG:
%s

Kizárólag JSON-nel válaszolj:
{ "event": "..." }]],

    -- Timeline Summary
    timeline_summary = [[
Könyv: %s
Szerző: %s

Egy olvasó szeretné feleleveníteni az eddig történteket. Foglald össze az alábbi FEJEZETESEMÉNYEKET úgy, mintha egy barátodnak mesélnéd el a lemaradásait.

Stílus:
- Úgy írj, ahogy egy barát tájékoztatna egy kávé mellett: melegen, természetesen és élvezetesen, nem száraz eseménylistaként vagy jelentésként.
- Történetként mesélj, ne listaként. Kösd össze az eseményeket ok és okozat szerint (mert, ezért, aztán), és mutasd meg, ki mit akar és mi forog kockán, de csak annyira, amennyire az események mondják.
- A szereplőket természetesen nevezd meg (egyszer a teljes nevet, utána a keresztnevet vagy névmást), és maradj konkrét és egyszerű. Nincs közhely, virágos hangulat vagy kitalált dráma. Mindent csak egyszer mondj el, és soha ne tölts: kevés esemény, kevés mondat.
- Zárd azzal, hogy most hol tartanak a dolgok, hogy az olvasó készen álljon a továbbolvasásra.

Szabályok:
- Csak ezeket az eseményeket használd. Ne adj hozzá olyan részleteket, érzéseket vagy indítékokat, amelyek nincsenek bennük. Nincs szükség a könyvre, a folytatásaira vagy adaptációira vonatkozó külső ismeretekre, még akkor sem, ha felismered.
- Ne utalj semmire, ami később történik.
- Nevezd nevükön a kulcsszereplőket.
- Egyszerű próza, a bekezdéseket \n\n válassza el. Nincs markdown, címsor, felsorolás vagy fejezetszám.
- Hossz: %s

FEJEZETESEMÉNYEK:
%s

Csak JSON-nel válaszolj:
{ "summary": "..." }]],

    -- Anthology Detect
    anthology_detect = [[
Elemezze az alábbi könyvadatokat és tartalomjegyzéket:

Cím: %s
Szerző: %s
Témák: %s
Leírás: %s

Tartalomjegyzék:
%s

Határozza meg, hogy ez a mű:
1. "anthology" (önálló novellák, esszék vagy kisregények gyűjteménye, amelyek mindegyike saját, lezárt történettel vagy szereplőgárdával rendelkezik, pl. „Sherlock Holmes kalandjai”, „Dublini emberek”, „Kilégzés”, „Férfiak nők nélkül”).
2. "novel" (egységes regény, amely fejezetekre, részekre vagy felvonásokra tagolódik, pl. „Büszkeség és balítélet”, „Harry Potter”, „Dűne”, „Carrie”).
3. "novel_omnibus" (többkötetes gyűjtemény, amely teljes terjedelmű regényeket tartalmaz egyetlen kötetben kiadva, pl. „A Gyűrűk Ura: Mindhárom kötet”, „Galaxis útikalauz stopposoknak – A teljes sorozat”, „Percy Jackson: 1–3. könyv”).
4. "non_fiction" (egyetlen fejezetekre osztott ismeretterjesztő értekezés, történelmi mű vagy tudományos szakkönyv).

Kizárólag egy JSON-objektumot adjon vissza a következőkkel:
{
  "type": "anthology" | "novel" | "novel_omnibus" | "non_fiction",
  "confidence": 0.0 és 1.0 között,
  "reasoning": "rövid magyarázat (egy mondat)"
}]],

    -- System instruction
    system_instruction = "Ön egy tapasztalt irodalmi kutató. Válaszának KIZÁRÓLAG érvényes JSON formátumban kell lennie. Győződjön meg arról, hogy az adatok rendkívül pontosak, és szigorúan a megadott kontextusra vonatkoznak.",

    -- Fallback strings
    fallback = {
        no_biography = "Nem áll rendelkezésre életrajz",
        no_description = "Nincs leírás",
        not_specified = "Nincs megadva",
        unknown_author = "Ismeretlen szerző",
        unknown_book = "Ismeretlen könyv",
        unnamed_character = "Névtelen szereplő",
        unnamed_person = "Névtelen személy"
    }
}
