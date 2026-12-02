# SVJ Square Feed — produktový plán a backlog

**Stav: IMPORT HISTORICKÉHO NÁVRHU z předání ze 7. listopadu 2026.** Audit proti kódu a aktuální prováděcí plán: [`audit-2026-12-02.md`](audit-2026-12-02.md) (2. 12. 2026), stavy karet v `board/tasks.json` jsou podle něj aktualizovány.
Jde o převod původního plánu, nikoli o aktualizovaný audit implementace ani aktivaci vývoje.

## Jak číst novou desku

- `board/tasks.json` obsahuje všech 32 původních karet se zachovanými ID, názvy, textem závislostí a úplnými akceptačními kritérii.
- Všechny karty mají `status: BLOCKED` a `implementation_status: NEOVĚŘENO vůči aktuálním větvím`. BLOCKED zde znamená zákaz automatického zahájení historické karty, nikoli důkaz, že její funkce chybí nebo že vývoj narazil na chybu.
- `owner: unassigned` nevymýšlí dosud neurčeného vlastníka. Před zahájením je nutné určit i odhad a cílové prostředí.
- `board/architecture.json` zobrazuje osm etap E0–E7 a přiřazuje každou kartu právě jedné etapě. Hrany zachovávají preferované pořadí původní roadmapy, ne skutečnou strukturu běžící aplikace.
- `depends_on` převádí povinné odkazy mezi kartami. Brána G0 odkazuje na SEC-07; G1 na DOC-04; G2 na TEC-05; G3 na REQ-04 a REQ-05. Tyto vazby nenahrazují samostatné doložení splnění brány, které zůstává v `gate_dependencies` a původní roadmapě.
- Podmíněné vazby jsou v `conditional_dependencies`; preferované pořadí není vydáváno za tvrdou závislost. Externí podmínky zůstávají oddělené. VOT-01 nemá v původním backlogu konkrétní předchůdce ID; jeho lidské a právní podmínky zůstávají explicitní.
- Provedení kritérií, která pracují se secrets, skutečnými podklady nebo produkčními systémy, vyžaduje samostatné povolení. Jejich přepis není souhlas s přístupem.

## Rozsah a zachované bezpečnostní podmínky

Tato změna upravuje pouze `board/tasks.json`, `board/architecture.json` a `docs/plan.md`. Původní předávací soubory se nemění. Žádný aplikační kód, registry ani služby se nemění; neprovádí se commit, push, merge, registrace nebo nasazení. Projekt nemá povolené zveřejnění na LAN; při případné registraci musí zůstat `lan:false`.

Připojení do Agent Boardu zůstává samostatným krokem. Před ním je nutné vynutit omezení čtečky na povolené vstupy; běžná čtečka připouští i `activity.json` a `handoffs/*.md`. Starší kritérium T-040 s `lan:true` je v rozporu s omezením T-038 a nesmí se provést beze změny zadání.

## Co musí předcházet aktivaci práce

1. Porovnat historický backlog s aktuálními pracovními větvemi a důkazy testů; již vytvořenou práci nepřepisovat ani znovu nezadávat.
2. U každé karty samostatně ověřit skutečný stav implementace, závislosti, výstupní brány, schválení a prostředí.
3. Teprve poté připravit aktuální prováděcí plán a aktivovat schválené kroky.

Hermes koordinuje a ověřuje; programování a opravy provádí Claude Code. Před mergem je povinné nezávislé review Codex CLI nad přesným base/head SHA a testy stejného kandidáta. Tento import žádné review implementace ani testy aplikace nenahrazuje.

## Původní roadmapa — beze změny obsahu

Zdroj: `src/svj-predani-2026-11-07/02_ROADMAPA.md`. Historická tvrzení níže se vztahují k předání a jeho auditovanému commitu, nikoli k aktuálnímu stavu projektu.

# Roadmapa a brány dokončení

Stav: **NÁVRH**. Všechny etapy jsou při předání neimplementované v auditovaném commitu. Existující kostra je výchozím stavem, nikoliv dokončením některé z bran.

## Pořadí dodávek

| Etapa / priorita | Obsah a backlog | Závislost | Brána výstupu |
|---|---|---|---|
| E0 / P0 | Baseline, izolované prostředí, klasifikace dat, přihlášení, role, RLS, audit, záloha; SEC-01–07 | Přístup k vývojovému Supabase, určený správce rolí | G0: negativní API testy, žádná anonymní práce s interními daty, obnova ověřena |
| E1 / P1 | Archiv a verze; DOC-01–04 | G0 | G1: dvě verze, souborová práva, hledání a znepřístupnění ověřeny |
| E2 / P1 | Import, registr, zjištění, plán oprav a revize; TEC-01–05 | G0; důkazy přes E1 | G2: 21 prvků, 4 rezervy v protokolu, správné chybějící hodnoty, pilotní doplnění ověření |
| E3 / P1 | Požadavky, konverzace, kontakty a návaznost záměrů; REQ-01–05 | G0, přílohy přes E1, vazby přes E2 | G3: cesta hlášení–vyřízení, odlišená soukromá komunikace, kontrolovaný převod starých dat |
| E4 / P2 | Citované AI odpovědi, příprava vytěžování; AI-01–04 | G1–G3, schválené zdroje a poskytovatel AI | G4: evaluační sada, nulové úniky, přiznané neznalosti, rozpočtový limit |
| E5 / P2 | Finanční importy, přehledy, zakázky; FIN-01–03 | G1–G3 a skutečné podklady správce | G5: kontrolní součty sedí, období úplnosti viditelné, duplicity nezkreslují výdaje |
| E6 / P3 | Fyzická schůze, program, účast, zápis, úkoly; MTG-01–03 | G1–G3; ověřené vlastnictví a pravidla | G6: zkušební schůze, podíly bez dvojího započtení, schválený zápis |
| E7 / P4 | Samostatná analýza a případná implementace per rollam; VOT-01 | Stabilní systém, právně ověřený proces a rozhodnutí výboru | G7: vlastní schválené zadání; do té doby modul vypnut |

Etapy nevyjadřují počet týdnů ani smluvní cenu. Odhad práce se připraví až po E0 a zvolení varianty identity, dokumentového zpracování a provozu. Kapacita i provozní náklady jsou nyní neznámé.

## Závislosti

```mermaid
flowchart LR
  E0[Identita a bezpečnost] --> E1[Archiv]
  E1 --> E2[Technický registr a plán]
  E2 --> E3[Požadavky a komunikace]
  E3 --> E4[AI nad oprávněnými zdroji]
  E4 --> E5[Hospodaření]
  E5 --> E6[Režim fyzické schůze]
  E6 --> E7[Per rollam pouze po nové bráně]
```

Graf určuje preferované pořadí produktu. AI není technickou podmínkou finanční evidence a hospodaření není technickou podmínkou přípravy programu schůze. Pokud chybí podklady správce nebo poskytovatel AI, lze po rozhodnutí vlastníka produktu provést nezávislé části pozdější etapy; odchylka se zapíše, nevydává se za dokončení předchozí brány.

## Definice stavu práce

`Navrženo → Připraveno → Implementováno lokálně → Testově ověřeno → Nasazeno do testu → Pilotně ověřeno → Převzato`.

Každá karta uvádí vlastníka, commit, výsledky kontrol a prostředí. Slovo „hotovo“ se nepoužije pro stav, kdy existuje pouze UI nebo migrace v Gitu. Nesplněná akceptace vrací kartu do rozpracování. Pilot neprokazuje dlouhodobou provozní spolehlivost.

## První praktický sled

1. Založit vývojovou větev až při samostatném zadání implementace, aktualizovat audit, určit testovací Supabase a správce prvního účtu.
2. Realizovat E0 bez produkčních osobních dat. Zvlášť ověřit veřejné koncepty, veřejný INSERT a změnu role uživatelem.
3. Realizovat malý archiv s právy a verzemi. Nepřidávat AI jako podmínku vyhledávání.
4. Provést suchý import Excelu. Schválit 21 prvků a řešení čtyř rezerv. Vytvořit plán ověření neznámých stavů, nikoliv fiktivní opravy.
5. Doplnit požadavky a ověřit celý pilotní příběh. Teprve pak rozhodnout o rozsahu E4 a E5.


## Původní backlog — beze změny obsahu

Zdroj: `src/svj-predani-2026-11-07/06_BACKLOG_A_AKCEPTACE.md`. Níže uvedené stavy jsou historické.

# Implementační backlog a akceptační kritéria

Stav: **NÁVRH**, 32 karet. Žádná karta tímto předáním nevznikla jako GitHub issue a žádná není implementována. Priorita `P0–P4` je priorita vývoje. Technické priority oprav jsou samostatná data.

Každá karta musí před zahájením získat vlastníka, velikost odhadu a cílové prostředí. Akceptaci potvrzuje reviewer s důkazem testu a vlastníkem produktu pro uživatelský průchod. Společná definice dokončení: změna a migrace v Gitu, příslušné testy prošly, dokumentace odpovídá implementaci a stav nasazení je uveden zvlášť.

## E0 – P0 – bezpečný základ

### SEC-01 – Baseline a izolované prostředí

Závislost: žádná. Důvod: K08–K09 a neověřená produkční konfigurace.

- Aktuální HEAD a schéma testovacího Supabase jsou zaznamenány, odchylky proti auditu popsány.
- Zvolen jeden package manager; čistá instalace, build, lint a samostatná typová kontrola mají doložený výsledek. Původní chyby se neoznačí za opravené bez důkazu.
- Vývoj nemíří na produkční data. Je doložen zdroj konfigurace a stav publikace; žádná hodnota secrets není v logu či PR.

### SEC-02 – Přihlášení a schvalované členství

Závislost: SEC-01.

- Pozvaný a ověřený uživatel s aktivním členstvím se přihlásí a odhlásí, nepřijatá pozvánka ani samotný účet interní data neodemkne.
- Obnova účtu funguje v testovacím prostředí; chybná či prošlá pozvánka je odmítnuta bez prozrazení cizího účtu.
- Pozastavení člena zablokuje jeho další interní API požadavek i se starou session; klient znepřístupní interní cache.

### SEC-03 – Role, delegace a bezpečný bootstrap

Závislost: SEC-02.

- První board účet je vytvořen řízeným postupem s auditem. Vlastník si nepřidělí board, tenant ani scoped grant přes API nebo user metadata.
- Správce s technickým grantem nemění role, finance ani cizí soukromé zprávy.
- Odebrání rolí je auditováno; poslední board správce nemůže být neúmyslně odstraněn bez zajištění náhrady.

### SEC-04 – Uzavření současných veřejných politik

Závislost: SEC-02–03. Důvod: F01–F03.

- Nová migrace výslovně odstraní široké veřejné politiky. Anon nečte koncepty, neaktivní formuláře ani interní settings a nevkládá interní záměry/podání.
- Vlastník přímým API nevloží záměr jako schválený a nemění chráněné sloupce.
- Výslovně veřejná publikovaná novinka zůstane veřejně čitelná. Testy běží se skutečnými neprivilegovanými rolemi, včetně uživatele jiného SVJ.

### SEC-05 – Serverová validace, audit a souběh

Závislost: SEC-03–04.

- Payload mimo povolené schéma, neplatný FK a změna organization_id jsou odmítnuty i bez UI.
- Změna doménového stavu a audit se uloží společně nebo vůbec; aplikace audit nepřepíše ani neodstraní.
- Zastaralá row_version vrátí konflikt bez tichého přepsání. updated_at vzniká serverově při skutečné změně.

### SEC-06 – Konfigurace, secrets a ochrana vstupů

Závislost: SEC-01.

- `.env` a historie zkontrolovány bez zveřejnění hodnot; nález rozlišuje veřejnou konfiguraci a skutečný serverový secret. Případná rotace je doložena samostatně.
- Frontend bundle neobsahuje serverové/AI klíče. Privilegované účty mají ověřený přihlašovací a obnovovací postup včetně zvolené ochrany.
- Citlivé endpointy mají limity a ověřenou autorizaci; CORS nepředstavuje jedinou ochranu.

### SEC-07 – Zálohy, obnova a bezpečnostní brána

Závislost: SEC-04–06.

- Popsány skutečně dostupné zálohy DB i objektů, přístupy k nim, retence a odpovědná osoba. RPO/RTO mají schválený cíl, ne neověřený marketingový příslib.
- Obnova syntetické DB a alespoň jednoho souboru s vazbou je ověřena v izolovaném prostředí; obnovení nerozešle notifikace ani AI úlohy.
- Matice negativních testů z 10_TESTOVANI_A_RELEASE.md má výsledky. Bez splnění G0 se nezačne nahrávat skutečný neveřejný obsah.

## E1 – P1 – archiv

### DOC-01 – Privátní upload a metadata

Závislost: G0.

- Povolený soubor projde kontrolou a vytvoří dokument s metadaty, checksumem a verzí; nepovolený typ a nadlimitní soubor se odmítne serverově.
- Cizí uživatel nečte název, objekt ani dočasný upload. Nedokončený upload netvoří publikovanou verzi a lze jej opakovat či uklidit.

### DOC-02 – Verze a publikace

Závislost: DOC-01.

- Druhý upload vytvoří verzi 2, verze 1 zůstane dohledatelná oprávněným uživatelům. Souběžné uploady nezískají stejné číslo ani nepřepíšou bajty.
- Publikace/znepřístupnění má audit; důkaz odkazující na v1 se nezmění na v2.

### DOC-03 – Seznam, hledání a vazby

Závislost: DOC-02.

- Filtry metadat vracejí pouze oprávněné dokumenty; stránkování a export respektují stejný rozsah.
- Vazba na prvek/požadavek nesdílí dokument neoprávněné audience. Výpadek hledání se nezobrazí jako prázdný archiv.

### DOC-04 – Stažení, odvolání přístupu a obnova

Závislost: DOC-01–03.

- Nové stažení po odebrání grantu je zakázáno. Dřívější signed URL má otestovanou deklarovanou expiraci; restricted cesta znovu kontroluje přístup při požadavku.
- Obnova dvou verzí a metadat zachová checksum a odkazy. Odebrání dokumentu nevede k osiřelé veřejné kopii nebo dostupnému náhledu.

## E2 – P1 – technický registr a opravy

### TEC-01 – Suchý import skutečného Excelu

Závislost: G0, datový model registru; DOC-01 pro bezpečné uchování zdroje, pokud se ukládá.

- Import ověří listy, hlavičky a slovníky podle 09_IMPORT_TECHNICKEHO_EXCELU.md, zobrazí diff a ještě nezapisuje doménová data.
- Pro referenční hash vrátí 25 ID, 21 použitelných pojmenovaných prvků, 4 rezervy, 0 akcí plánu; vzorce Přehledu neimportuje jako technická zjištění.
- Neznámá hodnota slovníku, duplicitní ID nebo neplatný odkaz plánu vytvoří konkrétní chybu s listem a řádkem; žádná tichá náhrada.

### TEC-02 – Potvrzený import, idempotence a návrat

Závislost: TEC-01, SEC-05.

- Potvrzení schváleného diffu založí 21 návrhů prvků a zachová jejich ID; rezervy zůstanou v protokolu. Nevytvoří fiktivní odpovědnosti, datum zdroje ani opravy.
- Opakování stejného batch ani souběžný import nevytvoří duplicity. Změněný sešit nepřepíše novější ruční hodnocení bez vyřešení konfliktu.
- Zrušení importu je možné pro nedotčené importované návrhy; pozdější zásahy se nemažou. Protokol dokládá, co bylo vráceno a co zůstává k řešení.

### TEC-03 – Karta prvku, hodnocení a plán ověření

Závislost: TEC-02, DOC-02.

- Nezjištěno, chybějící hodnocení a A–E jsou rozlišeny. Potvrzení A–E bez data a důkazu se odmítne.
- Rozpracovaný plán ověření lze uložit, ale chybějící metoda/odpovědnost/termín zůstává viditelný. Potvrzení vytváří novou historickou verzi.
- Obyčejný vlastník ani AI nemohou potvrdit stav, technik bez approve grantu jej pouze navrhne.

### TEC-04 – Akce oprav a víceletý plán

Závislost: TEC-03.

- Akce je navázána na prvek, má stav přípravy, prioritu, rok nebo neurčený horizont a další krok; přechod ke schválení je auditován.
- Součet zahrne jen vybranou verzi akcí. Neodhadnuté náklady jsou nedostatek, 0 je skutečná nula; odhad followupu a akce se nesečtou podruhé.
- Dokončení opravy uloží zásah, ale bez dalšího ověření nezmění technický stav prvku na A.

### TEC-05 – Revize, chybějící důkazy a KPI

Závislost: TEC-03–04.

- Termín revize má doložený podklad; chybějící interval nevygeneruje domnělé datum.
- KPI oddělí 21 aktivních pojmenovaných prvků, 4 rezervy, unknown a nevyplněné hodnoty. Nula kritických hodnocení neznamená bezrizikový dům.
- Přehled chybějících ověření obsahuje odpovědnost a termín, případně explicitně hlásí jejich absenci.

## E3 – P1 – požadavky a komunikace

### REQ-01 – Přijetí požadavku a přílohy

Závislost: G0, DOC-04; TEC-03 pro volitelné vazby.

- Autor po uložení získá unikátní číslo a vlastní detail. Opakovaný submit se stejným idempotency klíčem nezaloží druhý požadavek.
- Výchozí požadavek je soukromý. Jiný vlastník neuvidí název, text ani přílohu; prvek lze připojit bez rozšíření ACL.

### REQ-02 – Fronta, přechody a řešení

Závislost: REQ-01.

- Board přiřadí řešitele, stav a termín; změna a událost jsou atomické. Resolved vyžaduje popis výsledku.
- Autor může doplnit podklady a žádat znovuotevření, nemění však interní schválení. Souběžné změny neztratí historii.

### REQ-03 – Kontakty a soukromé konverzace

Závislost: REQ-01, SEC-03.

- Kontakty zobrazují jen schválené údaje pro danou audience. Přímé zprávy čtou pouze účastníci, včetně testu board uživatele mimo vlákno.
- Převod zprávy na požadavek zobrazí nový rozsah příjemců a přenese jen vědomě vybraný obsah, ne celé soukromé vlákno.

### REQ-04 – Outbox a notifikace

Závislost: REQ-02–03.

- Uložení události a outboxu je jedna transakce; selhání e-mailu nevymaže požadavek a stav doručení není „úspěch“ bez podkladu.
- Retry nezaloží duplicitní událost ani opakované rozeslání při známém provider ID. Nejasný výsledek odeslání má popsané řešení.

### REQ-05 – Historická podání a vazba záměrů

Závislost: REQ-02, TEC-04.

- Každé staré podání má klasifikaci a zachovaný raw JSON; survey se nemigruje automaticky jako závada, neznámému autorovi se nevymyslí účet.
- Převod je idempotentní přes legacy_submission_id. Počty před/po sedí; veřejné původní URL nezpřístupní nově neveřejný obsah.

## E4 – P2 – AI

### AI-01 – Bezpečná extrakce a ingest

Závislost: G1–G3, schválený poskytovatel a proces zpracování.

- Chunk má verzi, stránku/sekci a hash; reingest nevytváří duplicity. Chyba OCR je vidět, bez ovlivnění bezpečného archivu.
- Nezveřejněné, vyřazené a vyloučené osobní zdroje nejsou v běžném indexu.

### AI-02 – Retrieval s živými právy

Závislost: AI-01.

- Cizí dokument ani metadata nevstoupí do kontextu modelu. Odvolání grantu během dotazu zabrání vydání dotčené odpovědi.
- Cache, citace a historie neobejdou nové ACL. Přímý útok přes chunk endpoint či RPC je odmítnut.

### AI-03 – Odpovědi, citace a eval

Závislost: AI-02.

- Výstup splní kontrakt a prahy v 08_AI_A_RAG.md, včetně 30 testovacích dotazů a nulových úniků.
- Asistent přizná chybějící stav a neplatnost neověřené domněnky; injekce v dokumentu nezmění jeho oprávnění ani nevyvolá akci.

### AI-04 – Návrhy metadat a provozní limity

Závislost: AI-03.

- Vytěžená hodnota má důkaz a čeká na potvrzení oprávněného uživatele. Změna prochází běžnou validací a auditem.
- Limity spotřeby, logování a vypnutí AI jsou ověřeny; vypnutí AI neomezí běžný archiv a registr.

## E5 – P2 – hospodaření

### FIN-01 – Kontrakt a staging finančního importu

Závislost: G1–G3 a skutečný schválený zdroj správce.

- Mapování formátu, období, měny a identifikátorů je zdokumentováno podle reálných dat. Neznámý formát se neimportuje odhadem.
- Součty, duplicity a chybějící podklady jsou viditelné před commit; opakování stejného importu nezvýší náklady.

### FIN-02 – Rozpočet proti skutečnosti

Závislost: FIN-01.

- Přehled rozlišuje odhad, schválený rozpočet, doklad a platbu, vždy s obdobím a úplností.
- Faktura a úhrada nejsou dva náklady; kontrolní součet se shoduje se schváleným zdrojem a zvolenou účetní perspektivou.

### FIN-03 – Zakázky a propojené podklady

Závislost: FIN-02, TEC-04.

- Výdaj či zakázka odkazuje na správnou opravu, dodavatele a verzi dokumentu. Oprava vazby je auditovaná.
- Společný souhrn neprozradí individuální osobní údaje z omezené faktury; přístup k dokladu se ověřuje samostatně.

## E6 – P3 – fyzická schůze

### MTG-01 – Program a podklady

Závislost: G1–G3, v preferovaném pořadí po E5.

- Program a verze návrhů jsou dohledatelné a publikované jen oprávněným. E-mailová notifikace není automaticky označena za právní důkaz doručení.
- Projekce na obrazovku nezobrazuje neveřejné kontakty, plné moci ani poznámky organizátora.

### MTG-02 – Účast a záznam fyzického hlasování

Závislost: MTG-01, ověřené podíly, zastoupení a pravidla rozhodování.

- Jednotka není započtena dvakrát při spoluvlastnictví nebo zástupci; změna účasti vytvoří nový snapshot.
- Výpočet používá přesné podíly a verzované pravidlo s uvedeným jmenovatelem. Chybějící podíl nebo neověřené zastoupení blokuje automatické potvrzení.

### MTG-03 – Zápis, usnesení a úkoly

Závislost: MTG-02.

- Pracovní a schválený zápis jsou dvě rozlišitelné verze. Oprava výsledku má historii a nepřepíše podepsaný podklad.
- Ze schváleného usnesení vznikne jeden dohledatelný úkol s odpovědností a termínem; opakované zpracování nevytvoří duplicitu.

## E7 – P4 – poslední priorita

### VOT-01 – Samostatné zadání oficiálního per rollam

Závislost: stabilní pilot, rozhodnutí vlastníka produktu a právně ověřené primární podklady.

- Výstupem první karty je schválený proces a rozsah, nikoliv tlačítko hlasování. Řeší identitu, aktuální vlastnictví a zastoupení, neměnné návrhy, podpis, doručení, papírové hlasy, výpočty, oznámení a důkazní archiv.
- Do nové akceptace a právního ověření zůstane oficiální vzdálené hlasování vypnuté. Odhad implementace a výběr podpisové služby jsou až součástí nového zadání.
