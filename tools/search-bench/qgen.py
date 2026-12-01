#!/usr/bin/env python3
"""Запросы замера для одного набора и движка: qgen.py TABLE ENGINE > queries.sql

Движки: gin (как сейчас в ядре: словоформы и начало OR часть текста ILIKE), gin-fts (без ILIKE),
rum (словоформы и начало, порядок из индекса), bm25 (pg_search: словоформы OR начало regex; часть слова — n-граммы).
Области: guild — каналы 1–50 (≈50 %), channel — канал 1 (10 %), small — канал 200 (≈0,3 %), everything — 1–200.
"""
import sys

T, ENGINE = sys.argv[1], sys.argv[2]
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
        base = f"content &&& '{w}' OR content @@@ pdb.regex('{w}.*')"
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
    bench("частое слово", scope, select(word("сервер", infix=False), scope))
if ENGINE == "bm25":
    bench("частое слово +часть", "guild", select(word("сервер", infix=True), "guild"))
for scope in ("guild", "small"):
    bench("среднее слово", scope, select(word("турнир", infix=False), scope))
bench("два слова", "guild", select(f"{word('файл', infix=False)} AND {word('мод', infix=False)}", "guild"))
bench("начало загру", "guild", select(word("загру", infix=False), "guild"))
for scope in ("guild", "everything"):
    bench("старое 2 %", scope, select(word("древнеслово", infix=False), scope))
bench("старое 0,2 %", "guild", select(word("реликвия", infix=False), "guild"))
bench("страница 40", "guild", select(word("сервер", infix=False), "guild", newest(25, 975)))

# Часть слова и имя файла.
if ENGINE == "gin":
    bench("часть sunebi", "guild", select(word("sunebi"), "guild"))
    bench("имя modpack-v123", "guild", select(
        f"(search @@ to_tsquery('russian', '''modpack'':* & ''v123'':*') OR content ILIKE '%modpack-v123%')", "guild"))
elif ENGINE == "rum":
    # Часть слова — только триграммами: с OR порядок из RUM не взять.
    bench("часть sunebi", "guild", select(f"({fts('sunebi')} OR content ILIKE '%sunebi%')", "guild", "ORDER BY id DESC LIMIT 25"))
    bench("имя modpack-v123", "guild", select("search @@ to_tsquery('russian', '''modpack'':* & ''v123'':*')", "guild"))
elif ENGINE == "bm25":
    bench("часть sunebi", "guild", select("content::pdb.alias('content_ngram') ### 'sunebi'", "guild"))
    bench("имя modpack-v123", "guild", select(
        "(content &&& 'modpack-v123' OR content::pdb.alias('content_ngram') ### 'modpack-v123')", "guild"))
else:
    bench("имя modpack-v123", "guild", select("search @@ to_tsquery('russian', '''modpack'':* & ''v123'':*')", "guild"))

# Фраза.
if ENGINE == "bm25":
    bench("фраза", "guild", select("content ### 'новый сервер'", "guild"))
else:
    order = newest() if ENGINE == "rum" else None
    bench("фраза", "guild", select("search @@ phraseto_tsquery('russian', 'новый сервер')", "guild", order))

# По совпадению.
if ENGINE == "bm25":
    bench("частое, по совпадению", "guild", select(word("сервер", infix=False), "guild", "ORDER BY pdb.score(id) DESC, id DESC LIMIT 25"))
elif ENGINE == "rum":
    bench("частое, по совпадению", "guild", select(fts("сервер"), "guild",
          "ORDER BY search <=> to_tsquery('russian', '''сервер'':*') LIMIT 25"))
else:
    bench("частое, по совпадению", "guild", select(word("сервер", infix=False), "guild",
          "ORDER BY ts_rank(search, to_tsquery('russian', '''сервер'':*')) DESC, id DESC LIMIT 25"))

# Общее число: у ядра — точно до 10 000; у bm25 — ещё и точное без предела.
cnt = f"SELECT count(*) FROM (SELECT id FROM {T} WHERE {word('сервер', infix=False)} AND channel_id = ANY({SCOPES['guild']}) LIMIT 10001) s"
bench("число до 10 000", "guild", cnt)
if ENGINE == "bm25":
    bench("число точное", "guild", f"SELECT count(*) FROM {T} WHERE content &&& 'сервер' AND channel_id = ANY({SCOPES['guild']})")

# Без текста — от движка не зависит: только в фазе gin.
if ENGINE == "gin":
    for scope in ("guild", "small"):
        bench("has:file без текста", scope, select("cardinality(attachments) > 0", scope))
