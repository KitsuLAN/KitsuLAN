#!/usr/bin/env python3
"""Синтетическая переписка для замера поиска (Р309): CSV для COPY messages(channel_id, id, author_id,
content, attachments).

  gen.py p|r ROWS SEED

p — пессимистичное: 300 настоящих слов, степень 2,5 — «сервер» в ~80 % сообщений (как первый замер).
r — ближе к живому: 35 % — стоп-слова, остальное — Ципф—Мандельброт (s=1, q=50) по 300 настоящим словам и
    30 000 псевдословам с русскими окончаниями; «сервер» — в ~2 % сообщений.

Общее у обоих: каналы — 1 (10 %), 2–50 (40 %), 51–200 (50 %); id растёт со временем; 1 % — имя архива
modpack-vN.zip, 0,5 % — адрес kitsunebiN.example.org, 0,5 % — фраза «новый сервер запущен», 5 % — вложение;
самые старые 2 % — слово «древнеслово», 0,2 % — «реликвия» (совпадения только в прошлом).
"""
import csv
import itertools
import random
import sys

REAL = """сервер сервера серверу файл файлы файла мод моды модов игра игру играть привет как что это так уже
ещё когда где если можно нужно надо сейчас сегодня завтра вчера давай давайте кто почему зачем потом тоже очень
просто только всё все мне тебе нам вам ну да нет ладно хорошо отлично спасибо пожалуйста короче типа вообще
загрузка загрузил загружаем скачать скачал скачивай обновление обновил версия версию релиз релиза сборка сборку
карта карты картинка картинку видео звук голос канал каналы сообщение сообщения ответ ответил вопрос проблема
ошибка ошибку баг баги фикс исправил починил сломал работает запустил запуск настройки конфиг пароль логин вход
выход роутер сеть интернет скорость пинг лаги лагает тормозит компьютер ноутбук телефон клиент лаунчер модпак
майнкрафт факторио стрим стримить рейд босс лут шмот квест квесты уровень персонаж гильдия клан друг друзья
команда матч катка победа поражение рейтинг турнир вечером утром ночью неделе выходные суббота воскресенье
встреча собираемся заходи заходите онлайн оффлайн бан мут модератор админ правила чат ссылка ссылку адрес диск
место гигабайт мегабайт архив папка папку путь новый новая новое старый старая большой маленький быстро медленно
долго скоро hello hi yes no ok thanks please server servers file files mod mods game games play playing download
downloaded upload uploading update updated version release build map maps image video sound voice channel message
reply question problem error bug fix fixed broken works working launch settings config password login network
speed ping lag computer laptop phone client launcher modpack minecraft factorio stream raid boss loot quest level
guild friend team match win tournament tonight weekend online offline ban admin rules chat link disk archive
folder path new old big small fast slow soon the and for with from""".split()

STOP = """и в во не что он на я с со как а то все она так его но да ты к у же вы за бы по только ее мне было
вот от меня еще нет о из ему теперь когда даже ну вдруг ли если уже или ни быть был него до вас нибудь опять уж
вам ведь там потом себя ничего ей может они тут где есть надо ней для мы тебя их чем была сам чтоб без будто
чего раз тоже себе под будет ж тогда кто этот того потому этого какой совсем ним здесь этом один почти мой тем
чтобы нее сейчас были куда зачем всех никогда можно при наконец два об другой хоть после над больше тот через
эти нас про всего них какая много разве три эту моя впрочем хорошо свою этой перед иногда лучше чуть том нельзя
такой им более всегда конечно всю между the a an to of in is it that on at be this was are as by or not""".split()

ATTACHMENT = '{"{\\"name\\":\\"file.zip\\",\\"mime\\":\\"application/zip\\"}"}'


def pseudo_words(rng, n):
    cons = "бвгджзклмнпрстфхцчшщ"
    vows = "аеиоуыэюя"
    ends = ["", "а", "ы", "ов", "ами", "ый", "ая", "ое", "ет", "ить", "ал", "ом", "ах", "ей", "ую"]
    seen, out = set(REAL), []
    while len(out) < n:
        w = "".join(rng.choice(cons) + rng.choice(vows) for _ in range(rng.randint(2, 4))) + rng.choice(ends)
        if w not in seen:
            seen.add(w)
            out.append(w)
    return out


def main():
    dist, rows, seed = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
    rng = random.Random(seed)
    if dist == "p":
        vocab = REAL
        # P(rank ≤ r) = (r/N)^0.4 — как floor(N * random()^2.5) первого замера.
        n = len(vocab)
        cum = [((i + 1) / n) ** 0.4 for i in range(n)]
        stop_share = 0.0
    else:
        vocab = REAL + pseudo_words(rng, 30_000)
        weights = [1.0 / (r + 50) for r in range(1, len(vocab) + 1)]
        cum = list(itertools.accumulate(weights))
        stop_share = 0.35

    old2, old02 = int(rows * 0.02), int(rows * 0.002)
    out = csv.writer(sys.stdout, lineterminator="\n")
    chunk = 50_000
    for start in range(0, rows, chunk):
        count = min(chunk, rows - start)
        lengths = [rng.randint(3, 18) for _ in range(count)]
        total = sum(lengths)
        words = rng.choices(vocab, cum_weights=cum, k=total)
        if stop_share:
            for i in range(total):
                if rng.random() < stop_share:
                    words[i] = rng.choice(STOP)
        pos = 0
        for k in range(count):
            g = start + k
            text = " ".join(words[pos:pos + lengths[k]])
            pos += lengths[k]
            r = rng.random()
            if r < 0.01:
                text += f" modpack-v{rng.randint(0, 1000)}.zip"
            elif r < 0.015:
                text += f" https://kitsunebi{rng.randint(0, 50)}.example.org/r/x"
            elif r < 0.02:
                text += " новый сервер запущен"
            if g < old2:
                text += " древнеслово"
            if g < old02:
                text += " реликвия"
            c = rng.random()
            channel = 1 if c < 0.1 else (rng.randint(2, 50) if c < 0.5 else rng.randint(51, 200))
            attachments = ATTACHMENT if rng.random() < 0.05 else "{}"
            out.writerow([channel, (g + 1) * 4096 + rng.randint(0, 4095), rng.randint(1, 500), text, attachments])


if __name__ == "__main__":
    main()
