#!/usr/bin/env python3
"""Переписка из живого текста kb (книги, атлас, разборы, документация): gen_kb.py KB_SQLITE ROWS SEED PROBES_JSON

Сообщение — случайное окно 3–18 слов из сплошного текста: 70 % — русского, 30 % — английского. Частоты слов —
настоящие. Метки замера — как у gen.py: каналы, 5 % вложений, самые старые 2 % — «древнеслово», 0,2 % —
«реликвия». Слова для запросов выбираются по частоте среди первых 200 тыс. сообщений и пишутся в PROBES_JSON.
База kb открывается только на чтение.
"""
import collections
import csv
import json
import random
import re
import sqlite3
import sys

ATTACHMENT = '{"{\\"name\\":\\"file.zip\\",\\"mime\\":\\"application/zip\\"}"}'
STOP = set("""и в во не что он на я с со как а то все она так его но да ты к у же вы за бы по только ее мне было
вот от меня еще нет о из ему теперь когда даже ну ли если уже или ни быть был него до вас нибудь опять уж вам
ведь там потом себя ничего ей может они тут где есть надо ней для мы тебя их чем была сам без будет кто этот
того потому этого какой совсем ним здесь этом один почти мой тем чтобы нее были куда при после над больше тот
через эти нас про всего них какая много эту моя свою этой перед может также которые который которая которое
the and for with from that this are was were have has had not but you your they their them can will would
which when what there into than then also each other some such more only any its may one all out about""".split())
WORD = re.compile(r"[^\W\d_]{2,}", re.U)
CYR = re.compile("[а-яё]+")


def streams(path):
    db = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
    out = {"ru": [], "en": []}
    for lang, text in db.execute(
            "SELECT b.lang, p.text FROM pages p JOIN books b ON b.id = p.book "
            "WHERE b.lang IN ('ru', 'en') AND p.text IS NOT NULL ORDER BY p.id"):
        out[lang].extend(text.split())
    return out


def main():
    path, rows, seed, probes_path = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), sys.argv[4]
    rng = random.Random(seed)
    words = streams(path)
    df = {"ru": collections.Counter(), "en": collections.Counter()}
    bigrams = collections.Counter()
    sample = min(rows, 200_000)
    old2, old02 = int(rows * 0.02), int(rows * 0.002)
    out = csv.writer(sys.stdout, lineterminator="\n")
    for g in range(rows):
        lang = "ru" if rng.random() < 0.7 else "en"
        stream = words[lang]
        n = rng.randint(3, 18)
        start = rng.randrange(0, len(stream) - n)
        text = " ".join(stream[start:start + n])
        if g < sample:
            toks = [w.lower() for w in WORD.findall(text)]
            df[lang].update(set(toks))
            if lang == "ru":
                bigrams.update({(a, b) for a, b in zip(toks, toks[1:])
                                if len(a) >= 4 and len(b) >= 4 and a not in STOP and b not in STOP
                                and CYR.fullmatch(a) and CYR.fullmatch(b)})
        if g < old2:
            text += " древнеслово"
        if g < old02:
            text += " реликвия"
        c = rng.random()
        channel = 1 if c < 0.1 else (rng.randint(2, 50) if c < 0.5 else rng.randint(51, 200))
        attachments = ATTACHMENT if rng.random() < 0.05 else "{}"
        out.writerow([channel, (g + 1) * 4096 + rng.randint(0, 4095), rng.randint(1, 500), text, attachments])

    def pick(lang, share, min_len=5):
        target = share * sample
        script = re.compile("[а-яё]+" if lang == "ru" else "[a-z]+")
        cands = [(abs(cnt - target), w) for w, cnt in df[lang].items()
                 if len(w) >= min_len and w not in STOP and script.fullmatch(w)]
        w = min(cands)[1]
        return {"word": w, "share": round(df[lang][w] / sample * 100, 3)}

    ru_common = pick("ru", 0.03)
    ru_medium = pick("ru", 0.003)
    ru_second = pick("ru", 0.01, 6)
    probes = {
        "common": ru_common, "rare": pick("ru", 0.0001, 6),
        "en_common": pick("en", 0.03), "second": ru_second,
        "prefix": {"word": ru_common["word"][:5]},
        "infix": {"word": pick("en", 0.003, 8)["word"][2:8]},
        "phrase": {"words": " ".join(bigrams.most_common(1)[0][0]),
                   "share": round(bigrams.most_common(1)[0][1] / sample * 100, 3)},
    }
    probes["medium"] = ru_medium
    with open(probes_path, "w") as f:
        json.dump(probes, f, ensure_ascii=False, indent=1)


if __name__ == "__main__":
    main()
