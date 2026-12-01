#!/usr/bin/env python3
"""Запросы замера для одного набора и движка: qgen.py TABLE ENGINE > queries.sql

Движки: gin (как сейчас в ядре: словоформы и начало OR часть текста ILIKE), gin-fts (без ILIKE),
rum (словоформы и начало, порядок из индекса), bm25 (pg_search: словоформы OR начало regex; часть слова — n-граммы).
Области: guild — каналы 1–50 (≈50 %), channel — канал 1 (10 %), small — канал 200 (≈0,3 %), everything — 1–200.
"""
import sys

import json

T, ENGINE = sys.argv[1], sys.argv[2]
PR = json.load(open(sys.argv[3]))
COMMON, MEDIUM, RARE = PR["common"]["word"], PR["medium"]["word"], PR["rare"]["word"]
EN, SECOND, PREFIX = PR["en_common"]["word"], PR["second"]["word"], PR["prefix"]["word"]
INFIX, PHRASE = PR["infix"]["word"], PR["phrase"]["words"]
SCOPES = {
    "guild": "'{" + ",".join(map(str, range(1, 51))) + "}'::bigint[]",
    "channel": "'{1}'::bigint[]",
    "small": "'{200}'::bigint[]",
    "everything": "'{" + ",".join(map(str, range(1, 201))) + "}'::bigint[]",
}
MAX = "9223372036854775807::bigint"


def fts(w):
    return f"search @@ to_tsquery('russian', '''{w}'':*')"


def word(w, infix=True):
    """Слово в форме движка; infix — как ядро: от трёх букв ещё и частью текста."""
    if ENGINE == "gin":
        return f"({fts(w)} OR content ILIKE '%{w}%')"
    if ENGINE in ("gin-fts", "rum"):
        return fts(w)
    if ENGINE == "bm25":
        base = f"content &&& '{w}' OR content::pdb.alias('content_en') &&& '{w}' OR content @@@ pdb.regex('{w}.*')"
        return f"({base} OR content::pdb.alias('content_ngram') ### '{w}')" if infix else f"({base})"


def newest(limit=25, offset=0):
    off = f" OFFSET {offset}" if offset else ""
    if ENGINE == "rum":
        return f"ORDER BY id <=| {MAX}{off} LIMIT {limit}"
    return f"ORDER BY id DESC{off} LIMIT {limit}"


def select(where, scope, order=None):
    return f"SELECT id, channel_id, content FROM {T} WHERE {where} AND channel_id = ANY({SCOPES[scope]}) {order or newest()}"


def bench(label, scope, q):
    q = q.replace("$q$", "")
    print(f"SELECT bench('{T}', '{ENGINE}', '{label}', '{scope}', $q${q}$q$);")


# Слово: в ядре сейчас — словоформы и начало, от трёх букв ещё и часть текста. Для rum и gin-fts части нет;
# у bm25 «слово» — словоформы и начало, «+часть» — ещё n-граммы.
for scope in ("guild", "channel", "small", "everything"):
    bench("частое слово", scope, select(word(COMMON, infix=False), scope))
if ENGINE == "bm25":
    bench("частое слово +часть", "guild", select(word(COMMON, infix=True), "guild"))
for scope in ("guild", "small"):
    bench("среднее слово", scope, select(word(MEDIUM, infix=False), scope))
bench("два слова", "guild", select(f"{word(SECOND, infix=False)} AND {word(MEDIUM, infix=False)}", "guild"))
bench("начало", "guild", select(word(PREFIX, infix=False), "guild"))
for scope in ("guild", "everything"):
    bench("старое 2 %", scope, select(word("древнеслово", infix=False), scope))
bench("старое 0,2 %", "guild", select(word("реликвия", infix=False), "guild"))
bench("страница 40", "guild", select(word(COMMON, infix=False), "guild", newest(25, 975)))

# Часть слова, редкое и английское слово.
if ENGINE == "gin":
    bench("часть слова", "guild", select(word(INFIX), "guild"))
elif ENGINE == "rum":
    bench("часть слова", "guild", select(f"({fts(INFIX)} OR content ILIKE '%{INFIX}%')", "guild", "ORDER BY id DESC LIMIT 25"))
elif ENGINE == "bm25":
    bench("часть слова", "guild", select(f"content::pdb.alias('content_ngram') ### '{INFIX}'", "guild"))
bench("редкое слово", "guild", select(word(RARE, infix=False), "guild"))
bench("английское слово", "guild", select(word(EN, infix=False), "guild"))

# Фраза.
if ENGINE == "bm25":
    bench("фраза", "guild", select(f"content ### '{PHRASE}'", "guild"))
else:
    order = newest() if ENGINE == "rum" else None
    bench("фраза", "guild", select(f"search @@ phraseto_tsquery('russian', '{PHRASE}')", "guild", order))

# По совпадению.
if ENGINE == "bm25":
    bench("частое, по совпадению", "guild", select(word(COMMON, infix=False), "guild", "ORDER BY pdb.score(id) DESC, id DESC LIMIT 25"))
elif ENGINE == "rum":
    bench("частое, по совпадению", "guild", select(fts(COMMON), "guild",
          f"ORDER BY search <=> to_tsquery('russian', '''{COMMON}'':*') LIMIT 25"))
else:
    bench("частое, по совпадению", "guild", select(word(COMMON, infix=False), "guild",
          f"ORDER BY ts_rank(search, to_tsquery('russian', '''{COMMON}'':*')) DESC, id DESC LIMIT 25"))

# Общее число: у ядра — точно до 10 000; у bm25 — ещё и точное без предела.
cnt = f"SELECT count(*) FROM (SELECT id FROM {T} WHERE {word(COMMON, infix=False)} AND channel_id = ANY({SCOPES['guild']}) LIMIT 10001) s"
bench("число до 10 000", "guild", cnt)
if ENGINE == "bm25":
    bench("число точное", "guild", f"SELECT count(*) FROM {T} WHERE content &&& '{COMMON}' AND channel_id = ANY({SCOPES['guild']})")

# Без текста — от движка не зависит: только в фазе gin.
if ENGINE == "gin":
    for scope in ("guild", "small"):
        bench("has:file без текста", scope, select("cardinality(attachments) > 0", scope))
