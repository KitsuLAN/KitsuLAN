# Сидер данных для замеров клиента на стенде fresh. Запуск — `tools/client-bench/seed.sh`.
#
# Выполняется в работающем узле ядра (`bin/kitsulan rpc 'Code.eval_file(...)'`) и создаёт всё
# функциями ядра — регистрация, сообщества, каналы, роли, участники, сообщения, реакции, личные
# каналы, прочитанное, — а не записью в таблицы: события, версии аккаунтов и сообществ, `pts`
# каналов и прочитанное получаются как в жизни. Пределы частоты стоят в слое RPC
# (`KitsulanWeb.Rpc.Limits`) и сюда не доходят; медленный режим — только у канала без сообщений.
#
# Что создаётся:
# - `bench` — учётка замеров: владелец большого сообщества и семи малых, участник ещё семи;
# - «Большая нора»: 1000 участников, 30 ролей с цветами (участникам — случайные), 50 каналов в 6
#   категориях; в #общий — 10 000 сообщений от 50 авторов (ответы, упоминания, реакции, эмодзи,
#   ссылки с превью, блоки кода, картинки), ещё в восьми каналах — по 100–300, в нескольких — меньше;
# - 14 малых сообществ: по 3–10 каналов и по нескольку десятков сообщений;
# - 30 личных каналов `bench` по 20 сообщений;
# - прочитанное `bench`: часть каналов прочитана, часть — нет, в #общий — хвост непрочитанного.
#
# Пароль `bench` — в переменной окружения KITSULAN_BENCH_PASSWORD процесса `bin/kitsulan rpc`:
# сидер берёт её на узле, где живёт его group leader, — это узел того процесса. В аргументы и в
# вывод пароль не попадает. Остальным людям — один случайный пароль на запуск, нигде не хранится:
# под ними не входят.
#
# Повторный запуск пропускает созданное: люди — по имени, сообщества — по названию и владельцу,
# каналы и роли — по названию, роли участников — если их ещё нет; сообщения досылаются до нужного
# числа в каждом канале. Так прерванный запуск можно просто повторить.

for module <- [ClientBench.Seed, ClientBench.Seed.Text, ClientBench.Seed.Png] do
  :code.purge(module)
  :code.delete(module)
end

defmodule ClientBench.Seed.Png do
  @moduledoc false
  # Картинки вложений собираются здесь же: градиент с узором в PNG, без внешних файлов.

  @specs [
    %{
      name: "закат.png",
      alt: "Закат над рекой",
      w: 1280,
      h: 720,
      from: {255, 94, 58},
      to: {64, 32, 120},
      pattern: :sun
    },
    %{
      name: "screenshot-2026-11-30.png",
      alt: "Скриншот редактора",
      w: 1920,
      h: 1080,
      from: {30, 30, 46},
      to: {49, 50, 68},
      pattern: :stripes
    },
    %{
      name: "кот.png",
      alt: "Рыжий кот на подоконнике",
      w: 1080,
      h: 1080,
      from: {255, 183, 77},
      to: {141, 85, 36},
      pattern: :circle
    },
    %{
      name: "IMG_4521.png",
      alt: "Лес утром",
      w: 720,
      h: 1280,
      from: {46, 125, 50},
      to: {200, 230, 201},
      pattern: :waves
    },
    %{
      name: "схема.png",
      alt: "Схема домашней сети",
      w: 800,
      h: 600,
      from: {245, 245, 245},
      to: {210, 214, 230},
      pattern: :grid
    },
    %{
      name: "арт.png",
      alt: "Рисунок лисы",
      w: 640,
      h: 480,
      from: {255, 112, 67},
      to: {255, 236, 179},
      pattern: :checker
    }
  ]

  def specs, do: @specs

  @doc false
  def render(%{w: w, h: h} = spec) do
    rows = for y <- 0..(h - 1), do: [0 | row(spec, y)]
    header = <<w::32, h::32, 8, 2, 0, 0, 0>>

    <<137, 80, 78, 71, 13, 10, 26, 10>> <>
      chunk("IHDR", header) <> chunk("IDAT", :zlib.compress(rows)) <> chunk("IEND", "")
  end

  defp row(%{w: w} = spec, y), do: for(x <- 0..(w - 1), into: <<>>, do: pixel(spec, x, y))

  defp pixel(%{w: w, h: h, from: {r1, g1, b1}, to: {r2, g2, b2}, pattern: pattern}, x, y) do
    t = (x / w + y / h) / 2
    k = shade(pattern, x, y, w, h)
    <<mix(r1, r2, t, k), mix(g1, g2, t, k), mix(b1, b2, t, k)>>
  end

  defp mix(a, b, t, k), do: round((a + (b - a) * t) * k) |> min(255) |> max(0)

  defp shade(:stripes, x, _y, _w, _h), do: if(rem(div(x, 48), 2) == 0, do: 1.0, else: 0.88)

  defp shade(:checker, x, y, _w, _h),
    do: if(rem(div(x, 40) + div(y, 40), 2) == 0, do: 1.0, else: 0.85)

  defp shade(:grid, x, y, _w, _h), do: if(rem(x, 50) < 2 or rem(y, 50) < 2, do: 0.7, else: 1.0)
  defp shade(:waves, x, y, _w, _h), do: 0.9 + 0.1 * :math.sin(x / 30 + :math.sin(y / 50) * 3)

  defp shade(:circle, x, y, w, h),
    do: if(dist(x, y, w / 2, h / 2) < min(w, h) / 3, do: 1.15, else: 0.95)

  defp shade(:sun, x, y, w, h), do: if(dist(x, y, w * 0.7, h * 0.35) < h / 8, do: 1.4, else: 1.0)

  defp dist(x, y, cx, cy), do: :math.sqrt((x - cx) * (x - cx) + (y - cy) * (y - cy))

  defp chunk(type, data),
    do: <<byte_size(data)::32, type::binary, data::binary, :erlang.crc32([type, data])::32>>
end

defmodule ClientBench.Seed.Text do
  @moduledoc false
  # Тексты сообщений и имена людей. Случайность — `:rand` вызывающего процесса: сидер засевает его
  # номером сообщения, и тексты при повторе те же.

  @topics [
    "Phoenix LiveView",
    "Elixir 1.20",
    "Tauri",
    "Svelte 5",
    "Postgres",
    "WebRTC",
    "LiveKit",
    "Rust",
    "Go",
    "Docker Compose",
    "BitTorrent",
    "NixOS",
    "Zig",
    "Wayland",
    "Kubernetes",
    "Neovim",
    "SQLite",
    "Ecto",
    "gRPC",
    "Protobuf",
    "Flutter",
    "Godot",
    "Blender",
    "Figma",
    "Obsidian",
    "Arch Linux",
    "Raspberry Pi"
  ]

  @short [
    "ок",
    "да",
    "нет",
    "+1",
    "ахах",
    "согласен",
    "спасибо!",
    "пасиб",
    "лол",
    "жиза",
    "плюсую",
    "о, круто",
    "ну такое",
    "интересно",
    "а это где?",
    "сейчас гляну",
    "доброе утро!",
    "всем привет",
    "спокойной ночи",
    "ого",
    "хм",
    "точно",
    "вот-вот",
    "кто тут?",
    "го",
    "не, я пас",
    "держи в курсе",
    "понял, принял",
    "база",
    "имба",
    "красота",
    "ну наконец-то",
    "слишком сложно",
    "звучит разумно",
    "а смысл?",
    "в смысле?",
    "да ладно",
    "ору",
    "+++",
    "это успех",
    "мда",
    "ясно",
    "я тоже",
    "аналогично",
    "не знал",
    "огонь",
    "топ",
    "ждём",
    "уже бегу",
    "чуть позже отвечу"
  ]

  @sentences [
    "Кто-нибудь уже пробовал {t}? Как впечатления?",
    "Вчера наконец-то разобрался с {t}, оказалось всё проще, чем я думал.",
    "Мне кажется, {t} сильно переоценён, но спорить не буду.",
    "Сегодня весь день просидел над {t}, голова кипит.",
    "А есть где-нибудь нормальная документация по {t}?",
    "Не понимаю, почему все так носятся с {t}.",
    "Перешёл на {t} месяц назад — пока не жалею.",
    "Кстати, в {t} завезли то, чего мы так ждали.",
    "Ребята, подскажите, как у вас настроен {t}?",
    "Я бы начал с малого: сначала разобраться, потом уже переписывать.",
    "Если честно, я уже забыл, с чего всё началось.",
    "Погода сегодня отличная, грех сидеть дома.",
    "Кто идёт вечером в голосовой? Собираемся часов в девять.",
    "Скинул в соседний канал пару скриншотов, гляньте, когда будет время.",
    "Согласен с предыдущим оратором, но с одной оговоркой.",
    "Думаю, проблема не в коде, а в том, как мы его деплоим.",
    "Это выглядит как баг, но может быть и фича.",
    "Я записал себе в заметки, чтобы не забыть.",
    "По-моему, это уже обсуждали неделю назад, поищите выше.",
    "Утро начинается не с кофе, а с чтения этого чата.",
    "Попробовал повторить — у меня всё работает, магия какая-то.",
    "У кого-нибудь ещё тормозит после обновления?",
    "Пицца приехала, так что я на полчаса выпадаю.",
    "Посмотрел вчера фильм, который тут советовали, — не пожалел.",
    "Если надо, могу завтра помочь с этим.",
    "Хорошая мысль, давайте попробуем на выходных.",
    "Я пока только читаю, но очень интересно.",
    "Наконец-то дошли руки разобрать завалы в задачах.",
    "Надо будет записать это в FAQ, вопрос всплывает постоянно.",
    "Мой кот снова сидит на клавиатуре, так что простите за опечатки.",
    "Сделал маленький прототип на {t}, вечером покажу.",
    "Самое сложное в {t} — это не код, а договориться о названиях.",
    "Тесты зелёные, но что-то мне подсказывает, что рано радоваться.",
    "Вот это поворот, не ожидал такого.",
    "Ладно, убедили, пойду почитаю.",
    "А можно чуть подробнее? Не совсем понял идею.",
    "Пятница, вечер, самое время что-нибудь сломать в проде.",
    "Сохранил себе, спасибо за ссылку.",
    "Держу в курсе: пока всё стабильно, полёт нормальный.",
    "Ставлю на то, что дело в кэше. Всегда дело в кэше.",
    "Только что заметил, что нас тут уже больше тысячи!",
    "Обновил зависимости — и, конечно же, всё развалилось.",
    "Кто знает хороший курс по {t} для новичков?",
    "Новая версия {t} вышла, список изменений огромный.",
    "Я бы не стал так делать, но решать тебе.",
    "Отпуск через неделю, считаю дни.",
    "В {t} всё ещё нет нормальной поддержки Windows, или я плохо искал?",
    "Это лучше обсудить в голосовом, текстом долго.",
    "Ночь, тишина, только вентилятор ноутбука гудит.",
    "Спасибо всем, кто вчера пришёл на созвон!"
  ]

  @questions [
    "Кто-нибудь знает, как настроить {t}?",
    "А что лучше для начала: {t} или что-то попроще?",
    "Есть тут кто-нибудь, кто работал с {t}?",
    "Как вы организуете заметки?",
    "Какой ноутбук сейчас взять для работы?",
    "Кто идёт на митап в субботу?",
    "Где вы храните бэкапы?",
    "Что почитать на выходных?",
    "Как побороть прокрастинацию? Спрашиваю для друга.",
    "Есть ли жизнь без {t}?"
  ]

  @dev [
    "Почему у меня {t} съедает всю память после пары часов работы?",
    "Попробуй вынести это в отдельный процесс, станет проще тестировать.",
    "Мы у себя в проекте так и сделали, полёт нормальный.",
    "А ты профилировал? Без замеров это гадание на кофейной гуще.",
    "Перепиши через стримы, не надо грузить всё в память.",
    "Тут классическая гонка: два процесса пишут в одну строку.",
    "Индекс не используется, потому что в запросе функция над колонкой.",
    "Миграция прошла, но откатить её уже нельзя — аккуратнее.",
    "Собрал релиз, образ получился на 40 мегабайт меньше.",
    "У {t} отличная документация, но примеры устарели.",
    "Ревью оставил, там пара мелочей по именам.",
    "Тесты падают только на CI, локально всё зелёное. Классика.",
    "Добавь таймаут, иначе зависнет навсегда при обрыве сети.",
    "Сделал бенчмарк: новая версия быстрее примерно в полтора раза.",
    "Это можно решить одним запросом с JOIN, без цикла."
  ]

  @staff [
    "Почистил флуд, там опять спамили ссылками.",
    "Новичок в знакомствах просит роль — кто выдаст?",
    "Предлагаю обновить правила: добавить пункт про рекламу.",
    "Выдал предупреждение за оскорбления, если повторится — бан на сутки.",
    "Посмотрите жалобу в канале жалоб, я не уверен, что там нарушение.",
    "Завтра меня не будет, кто подежурит вечером?",
    "Бот логов снова отвалился, перезапустил.",
    "Отметил в логах, кто удалял сообщения ночью.",
    "Сделал закреп с FAQ, вопросов должно стать меньше.",
    "Модераторы, не забываем про еженедельный созвон в пятницу."
  ]

  @captions [
    "мой кот 🐱",
    "закат сегодня",
    "вид из окна",
    "новый сетап",
    "что скажете?",
    "наконец-то доделал",
    "утро в лесу",
    "мой рабочий стол",
    "скриншот со вчерашнего созвона",
    "черновик, не судите строго",
    "лиса нарисовалась 🦊",
    "смотрите, какая красота",
    "без фильтров",
    "",
    ""
  ]

  @dm [
    "Привет! Как дела?",
    "Слушай, ты вчера видел, что в общем было?",
    "Скинь, пожалуйста, ту ссылку",
    "Ага, сейчас",
    "Созвонимся вечером?",
    "Спасибо, выручил!",
    "Посмотри, когда будет минутка",
    "Да, всё в силе",
    "Я чуть опоздаю, начинайте без меня",
    "Ты где пропал?",
    "Кстати, с днём рождения! 🎉",
    "Можешь глянуть мой PR?",
    "Не, сегодня не получится",
    "Окей, договорились",
    "Хаха, точно",
    "Завтра в 10 нормально?",
    "Я тебе в личку скидывал, глянь",
    "Отлично, спасибо",
    "Ну что, как успехи?",
    "Напомни потом, а то забуду"
  ]

  @list_heads ["Итоги недели:", "Что сделали за выходные:", "План на завтра:", "Список дел:"]

  @list_items [
    "починили вход по паролю",
    "обновили зависимости",
    "переписали поиск",
    "добавили тёмную тему",
    "разобрались с утечкой памяти",
    "настроили бэкапы",
    "выкатили новую сборку",
    "закрыли десяток старых задач",
    "поправили вёрстку на телефонах",
    "ускорили загрузку истории",
    "купить молока",
    "дочитать книгу",
    "позвонить маме",
    "разобрать почту",
    "записаться к стоматологу"
  ]

  @emoji [
    "😀",
    "😂",
    "🤣",
    "😅",
    "😊",
    "😍",
    "🤔",
    "😎",
    "😭",
    "😴",
    "🥳",
    "🤯",
    "👍",
    "👏",
    "🙏",
    "🔥",
    "🎉",
    "❤️",
    "💯",
    "🦊",
    "🐱",
    "🐶",
    "🌚",
    "☕",
    "🍕",
    "🚀",
    "✨",
    "👀",
    "🤝",
    "💀",
    "😏",
    "🫠",
    "🥲"
  ]

  @reactions [
    "👍",
    "❤️",
    "😂",
    "🔥",
    "🎉",
    "😮",
    "😢",
    "🤔",
    "👀",
    "🦊",
    "✅",
    "💯",
    "🙏",
    "😁",
    "🥲",
    "🚀",
    "👏",
    "🤝",
    "💜",
    "⚡"
  ]

  # Ссылки — немного разных: превью собирает Kitsunebi, повторы берёт из своего кеша.
  @links [
    {"GenServer в документации Elixir", "https://hexdocs.pm/elixir/GenServer.html"},
    {"Phoenix на GitHub", "https://github.com/phoenixframework/phoenix"},
    {"Про лисиц", "https://ru.wikipedia.org/wiki/Обыкновенная_лисица"},
    {"Индексы в Postgres", "https://www.postgresql.org/docs/current/sql-createindex.html"},
    {"Effective Go", "https://go.dev/doc/effective_go"},
    {"Книга по Rust", "https://doc.rust-lang.org/book/"},
    {"Svelte", "https://svelte.dev/docs/svelte/overview"},
    {"Tauri 2", "https://v2.tauri.app/"},
    {"LiveKit", "https://docs.livekit.io/"},
    {"Форум Elixir", "https://elixirforum.com/"},
    {"Хабр", "https://habr.com/ru/"},
    {"Hacker News", "https://news.ycombinator.com/"}
  ]

  @link_intros [
    "Вот, нашёл:",
    "Гляньте:",
    "Полезное:",
    "Кстати, по теме:",
    "Мне это помогло:",
    "Держите ссылку:",
    "Сохраню сюда, чтобы не потерять:"
  ]

  @commands [
    "mix deps.get",
    "mix test --failed",
    "go mod tidy",
    "cargo build --release",
    "docker compose up -d",
    "git rebase -i HEAD~3",
    "npm run dev",
    "SELECT count(*) FROM messages;",
    ":observer.start()",
    "kubectl get pods -A",
    "pnpm install",
    "iex -S mix",
    "journalctl -fu nginx"
  ]

  @inline [
    "Попробуй `~c`, должно помочь.",
    "У меня `~c` падает с ошибкой, кто сталкивался?",
    "Не забудь про `~c` перед коммитом.",
    "Запусти `~c` и скинь вывод.",
    "`~c` — и всё заработало 🎉"
  ]

  @code_intros [
    "Вот так у меня:",
    "Почему это не работает?",
    "Набросал по-быстрому:",
    "Смотрите, что нашёл в старом коде:",
    "Поправил, теперь так:",
    "Кто объяснит, что тут происходит?",
    ""
  ]

  @code [
    {"elixir",
     ~S"""
     defmodule Nora.Counter do
       use GenServer

       def start_link(opts), do: GenServer.start_link(__MODULE__, 0, opts)
       def bump(pid), do: GenServer.call(pid, :bump)

       @impl true
       def init(count), do: {:ok, count}

       @impl true
       def handle_call(:bump, _from, count), do: {:reply, count + 1, count + 1}
     end
     """},
    {"go",
     ~S"""
     func handler(w http.ResponseWriter, r *http.Request) {
     	ctx, cancel := context.WithTimeout(r.Context(), 2*time.Second)
     	defer cancel()

     	user, err := store.User(ctx, r.PathValue("id"))
     	if err != nil {
     		http.Error(w, err.Error(), http.StatusNotFound)
     		return
     	}
     	json.NewEncoder(w).Encode(user)
     }
     """},
    {"rust",
     ~S"""
     fn top_words(text: &str, n: usize) -> Vec<(&str, usize)> {
         let mut counts = std::collections::HashMap::new();
         for word in text.split_whitespace() {
             *counts.entry(word).or_insert(0) += 1;
         }
         let mut sorted: Vec<_> = counts.into_iter().collect();
         sorted.sort_by(|a, b| b.1.cmp(&a.1));
         sorted.truncate(n);
         sorted
     }
     """},
    {"ts",
     ~S"""
     export function debounce<T extends unknown[]>(fn: (...args: T) => void, ms = 200) {
       let timer: ReturnType<typeof setTimeout> | undefined;
       return (...args: T) => {
         clearTimeout(timer);
         timer = setTimeout(() => fn(...args), ms);
       };
     }
     """},
    {"sql",
     ~S"""
     SELECT c.name, count(m.id) AS messages
     FROM channels c
     LEFT JOIN messages m ON m.channel_id = c.id
     WHERE c.guild_id = $1
     GROUP BY c.name
     ORDER BY messages DESC
     LIMIT 10;
     """},
    {"bash",
     ~S"""
     docker compose -f deploy/compose.yaml pull
     docker compose -f deploy/compose.yaml up -d --remove-orphans
     docker compose logs -f core | grep -i error
     """},
    {"json",
     ~S"""
     {
       "name": "nora-bot",
       "version": "0.3.1",
       "scripts": { "dev": "vite", "build": "vite build" },
       "dependencies": { "svelte": "^5.0.0" }
     }
     """},
    {"python",
     ~S"""
     import collections, sys

     words = collections.Counter(sys.stdin.read().split())
     for word, count in words.most_common(10):
         print(f"{count:6} {word}")
     """},
    {"diff",
     ~S"""
     -  def timeout, do: 5_000
     +  def timeout, do: 15_000
     +
     +  # Медленная сеть: даём серверу время ответить.
     """},
    {"",
     ~S"""
     ** (DBConnection.ConnectionError) connection not available and request was dropped
     from queue after 2000ms. This means requests are coming in and your connection pool
     cannot serve them fast enough.
     """},
    {"yaml",
     ~S"""
     services:
       core:
         image: kitsulan/core:latest
         restart: unless-stopped
         environment:
           PHX_HOST: nora.example.org
     """},
    {"elixir",
     ~S"""
     defmodule Nora.Digest do
       @moduledoc "Сводка за день: самые активные каналы и люди."

       import Ecto.Query

       alias Nora.{Message, Repo}

       def build(guild_id, day) do
         from = DateTime.new!(day, ~T[00:00:00])
         to = DateTime.add(from, 1, :day)

         messages =
           Repo.all(
             from m in Message,
               where: m.guild_id == ^guild_id and m.inserted_at >= ^from and m.inserted_at < ^to,
               select: {m.channel_id, m.author_id}
           )

         %{
           total: length(messages),
           channels: top(messages, &elem(&1, 0)),
           people: top(messages, &elem(&1, 1))
         }
       end

       defp top(rows, key) do
         rows
         |> Enum.frequencies_by(key)
         |> Enum.sort_by(&elem(&1, 1), :desc)
         |> Enum.take(5)
       end
     end
     """}
  ]

  @announcements [
    """
    # Обновление сервера

    В субботу с 10:00 до 12:00 по Москве сервер будет недоступен: переезжаем на новое железо.

    - история сообщений сохранится
    - голосовые каналы заработают сразу после переезда
    - если что-то сломается — пишите в канал жалоб

    Спасибо, что вы с нами! 🦊
    """,
    "**Новые роли!**\nТеперь можно получить роли по интересам: Игроки, Киноманы, Книжный клуб и другие. Пишите в канал ролей.",
    "Напоминаем: в пятницу в 19:00 — общий созвон в голосовом канале «Созвоны». Обсудим планы на месяц.",
    "Нас уже больше тысячи 🎉 Спасибо каждому! В честь этого — конкурс артов в канале рисунков, итоги через неделю.",
    "Обновили правила сообщества: добавили пункт про рекламу и самопиар. Ознакомьтесь, пожалуйста.",
    "Ищем модераторов! Если хотите помочь сообществу — напишите кому-нибудь из администрации.",
    "Плановые работы завершены, всё работает в штатном режиме. Если заметили проблемы — сообщите.",
    "Открыли песочницу для экспериментов с ботами. Не забывайте убирать за собой.",
    "Итоги месяца: двенадцать тысяч сообщений, триста новых участников, четыре созвона и один упавший сервер 😅",
    "**Внимание:** участились фишинговые ссылки в личных сообщениях. Никогда не вводите пароль на сторонних сайтах."
  ]

  @rules [
    """
    **Правила сообщества**

    1. Уважайте друг друга. Никаких оскорблений, травли и дискриминации.
    2. Пишите по теме канала. Для всего остального есть флуд и оффтоп.
    3. Без спама, рекламы и самопиара без согласования с администрацией.
    4. Не публикуйте чужие личные данные.
    5. Споры с модерацией — в личных сообщениях, а не в общих каналах.
    """,
    """
    **Голосовые каналы**

    - Не включайте музыку в общем голосовом без согласия остальных.
    - Если вокруг шумно — пользуйтесь push-to-talk.
    - Демонстрация экрана — только в «Стримах» и «Созвонах».

    **Наказания**
    Предупреждение → мут на час → бан на сутки → бан навсегда. За серьёзные нарушения можно сразу перейти к последнему шагу.
    """,
    "Если вы прочитали правила, поставьте ✅ под этим сообщением. Вопросы — в канал вопросов или модераторам лично. Приятного общения! 🦊"
  ]

  @edit_suffixes [" (upd: поправил опечатку)", " — upd", " *", " (дополнил)"]

  # Доли видов сообщения по профилю канала.
  @kinds %{
    chat: [
      short: 34,
      sentence: 28,
      long: 7,
      link: 7,
      code: 3,
      inline: 4,
      markdown: 6,
      emoji: 4,
      question: 7
    ],
    dev: [
      short: 16,
      sentence: 14,
      dev: 14,
      long: 8,
      link: 10,
      code: 22,
      inline: 10,
      markdown: 2,
      question: 4
    ],
    photos: [caption: 75, short: 15, sentence: 10],
    staff: [staff: 60, short: 25, sentence: 15],
    dm: [dm: 40, short: 25, sentence: 15, link: 5, emoji: 5, question: 6, code: 2, long: 2],
    announce: [announce: 1],
    rules: [rules: 1],
    links: [link_list: 1]
  }

  def reactions, do: @reactions
  def links, do: @links
  def short, do: Enum.random(@short)
  def edit_suffix, do: Enum.random(@edit_suffixes)

  @doc "Элемент по весам: `[{элемент, вес}]`, веса — любые неотрицательные числа."
  def weighted(items) do
    total = items |> Enum.map(&elem(&1, 1)) |> Enum.sum()
    pick_weighted(items, :rand.uniform() * total)
  end

  defp pick_weighted([{item, _weight}], _r), do: item

  defp pick_weighted([{item, weight} | rest], r),
    do: if(r <= weight, do: item, else: pick_weighted(rest, r - weight))

  @doc """
  Текст сообщения. `ctx`: `index` — номер сообщения в канале, `users` и `roles` — кого можно
  упомянуть, `bench` и `bench_rate` — упоминание учётки замеров, `force_bench` — упомянуть
  обязательно, `everyone` — объявление для всех.
  """
  def compose(profile, ctx) do
    @kinds
    |> Map.fetch!(profile)
    |> weighted()
    |> body(ctx)
    |> decorate(profile, ctx)
    |> String.slice(0, 3_900)
  end

  defp body(:short, _ctx), do: Enum.random(@short)
  defp body(:sentence, _ctx), do: Enum.map_join(1..:rand.uniform(2), " ", fn _ -> sentence() end)
  defp body(:question, _ctx), do: topic(Enum.random(@questions))
  defp body(:dev, _ctx), do: topic(Enum.random(@dev))
  defp body(:staff, _ctx), do: Enum.random(@staff)
  defp body(:caption, _ctx), do: Enum.random(@captions)
  defp body(:dm, _ctx), do: Enum.random(@dm)

  defp body(:emoji, _ctx),
    do: Enum.map_join(0..:rand.uniform(4), "", fn _ -> Enum.random(@emoji) end)

  defp body(:inline, _ctx),
    do: @inline |> Enum.random() |> String.replace("~c", Enum.random(@commands))

  defp body(:long, _ctx) do
    case :rand.uniform(3) do
      1 ->
        Enum.map_join(1..(2 + :rand.uniform(4)), " ", fn _ -> sentence() end)

      2 ->
        Enum.map_join(1..(1 + :rand.uniform(2)), "\n\n", fn _ ->
          Enum.map_join(1..(1 + :rand.uniform(3)), " ", fn _ -> sentence() end)
        end)

      3 ->
        items = @list_items |> Enum.take_random(2 + :rand.uniform(4)) |> Enum.map(&("- " <> &1))
        tail = if :rand.uniform() < 0.5, do: "\n\n" <> sentence(), else: ""
        Enum.random(@list_heads) <> "\n" <> Enum.join(items, "\n") <> tail
    end
  end

  defp body(:link, _ctx) do
    {_title, url} = Enum.random(@links)

    case :rand.uniform(10) do
      n when n <= 6 -> Enum.random(@link_intros) <> " " <> url
      n when n <= 8 -> url
      # В угловых скобках — ссылка без превью.
      _ -> sentence() <> " <" <> url <> ">"
    end
  end

  defp body(:code, _ctx) do
    {lang, code} = Enum.random(@code)
    intro = Enum.random(@code_intros)
    block = "```" <> lang <> "\n" <> code <> "```"
    tail = if :rand.uniform() < 0.25, do: "\n" <> sentence(), else: ""
    if(intro == "", do: block, else: intro <> "\n" <> block) <> tail
  end

  defp body(:markdown, _ctx) do
    case :rand.uniform(8) do
      1 -> "**Важно:** " <> sentence()
      2 -> "*" <> sentence() <> "*"
      3 -> "~~" <> sentence() <> "~~ " <> sentence()
      4 -> "||" <> sentence() <> "||"
      5 -> "> " <> sentence() <> "\n" <> Enum.random(@short)
      6 -> "# " <> Enum.random(@topics) <> "\n" <> sentence()
      7 -> "**" <> Enum.random(@short) <> "** — " <> sentence()
      8 -> sentence() <> " __" <> Enum.random(@short) <> "__"
    end
  end

  defp body(:announce, ctx) do
    text = String.trim_trailing(Enum.random(@announcements))
    if ctx[:everyone], do: "@everyone\n" <> text, else: text
  end

  defp body(:rules, ctx),
    do: @rules |> Enum.at(rem(ctx.index - 1, length(@rules))) |> String.trim()

  defp body(:link_list, ctx) do
    {title, url} = Enum.at(@links, rem(ctx.index - 1, length(@links)))
    "**" <> title <> "**\n" <> url
  end

  defp decorate(text, profile, _ctx) when profile in [:announce, :rules, :links], do: text

  defp decorate(text, _profile, ctx) do
    text
    |> maybe(0.12, &(&1 <> " " <> Enum.random(@emoji)))
    |> maybe(if(ctx.users == [], do: 0, else: 0.06), &mention(&1, "<@#{Enum.random(ctx.users)}>"))
    |> maybe(
      if(ctx.roles == [], do: 0, else: 0.012),
      &mention(&1, "<@&#{Enum.random(ctx.roles)}>")
    )
    |> maybe(if(ctx.force_bench, do: 1, else: ctx.bench_rate), &mention(&1, "<@#{ctx.bench}>"))
  end

  defp maybe(text, rate, fun), do: if(:rand.uniform() < rate, do: fun.(text), else: text)

  defp mention(text, tag) do
    case :rand.uniform(3) do
      1 -> tag <> " " <> text
      2 -> text <> " " <> tag
      3 -> tag <> ", " <> text
    end
  end

  defp sentence, do: topic(Enum.random(@sentences))
  defp topic(text), do: String.replace(text, "{t}", fn _ -> Enum.random(@topics) end)

  # --- Люди ---

  @male [
    {"Алексей", "aleksey"},
    {"Иван", "ivan"},
    {"Дмитрий", "dmitry"},
    {"Сергей", "sergey"},
    {"Андрей", "andrey"},
    {"Михаил", "mikhail"},
    {"Никита", "nikita"},
    {"Артём", "artyom"},
    {"Егор", "egor"},
    {"Кирилл", "kirill"},
    {"Павел", "pavel"},
    {"Роман", "roman"},
    {"Олег", "oleg"},
    {"Глеб", "gleb"},
    {"Тимур", "timur"},
    {"Фёдор", "fyodor"},
    {"Лев", "lev"},
    {"Максим", "maksim"},
    {"Илья", "ilya"},
    {"Денис", "denis"}
  ]

  @female [
    {"Анна", "anna"},
    {"Мария", "maria"},
    {"Екатерина", "ekaterina"},
    {"Ольга", "olga"},
    {"Дарья", "daria"},
    {"Алиса", "alisa"},
    {"Полина", "polina"},
    {"Софья", "sofia"},
    {"Вера", "vera"},
    {"Ксения", "ksenia"},
    {"Юлия", "yulia"},
    {"Ирина", "irina"},
    {"Татьяна", "tatiana"},
    {"Елена", "elena"},
    {"Василиса", "vasilisa"},
    {"Варвара", "varvara"},
    {"Ника", "nika"},
    {"Зоя", "zoya"},
    {"Арина", "arina"},
    {"Ева", "eva"}
  ]

  @surnames [
    {"Лисицын", "Лисицына", "lisitsyn"},
    {"Волков", "Волкова", "volkov"},
    {"Медведев", "Медведева", "medvedev"},
    {"Зайцев", "Зайцева", "zaitsev"},
    {"Соколов", "Соколова", "sokolov"},
    {"Орлов", "Орлова", "orlov"},
    {"Барсуков", "Барсукова", "barsukov"},
    {"Ежов", "Ежова", "ezhov"},
    {"Совин", "Совина", "sovin"},
    {"Белкин", "Белкина", "belkin"},
    {"Кротов", "Кротова", "krotov"},
    {"Енотов", "Енотова", "enotov"},
    {"Сорокин", "Сорокина", "sorokin"},
    {"Воробьёв", "Воробьёва", "vorobyov"},
    {"Голубев", "Голубева", "golubev"},
    {"Журавлёв", "Журавлёва", "zhuravlyov"},
    {"Рысев", "Рысева", "rysev"},
    {"Бобров", "Боброва", "bobrov"},
    {"Куницын", "Куницына", "kunitsyn"},
    {"Хорьков", "Хорькова", "khorkov"}
  ]

  @nicks [
    "ночная_сова",
    "LisaFox",
    "kot_v_sapogah",
    "Барсучок",
    "Тихий омут",
    "pixel",
    "Shadow",
    "ёжик в тумане",
    "DarkCoder",
    "Морковка",
    "xX_Gamer_Xx",
    "Кофеман ☕",
    "404",
    "Не беспокоить",
    "Лисёнок 🦊",
    "Капитан Очевидность",
    "seven",
    "Mr. Robot",
    "Сова",
    "Тот самый Вася"
  ]

  @bios [
    "разработчик и немного фотограф",
    "пишу на Elixir по выходным",
    "ищу команду для настолок",
    "за котиков и против спама",
    "отвечаю медленно, но верно"
  ]

  @server_nicks [
    "Модер Вася",
    "Главный по котам",
    "Лис",
    "Сонный",
    "Тестер",
    "Бард",
    "Повелитель багов",
    "Кто-то",
    "Дежурный",
    "Тот, кто чинит"
  ]

  @doc "Человек номер `i`: имя пользователя и отображаемое имя — всегда одни и те же."
  def person(i) do
    {first, first_lat} = Enum.at(if(female?(i), do: @female, else: @male), hash(i, :first, 20))
    {male, female, sur_lat} = Enum.at(@surnames, hash(i, :surname, 20))
    {surname, sur_lat} = if female?(i), do: {female, sur_lat <> "a"}, else: {male, sur_lat}

    display =
      case hash(i, :display, 100) do
        h when h < 6 -> Enum.at(@nicks, hash(i, :nick, length(@nicks)))
        h when h < 10 -> String.slice("#{first} #{surname} | #{Enum.at(@bios, rem(i, 5))}", 0, 64)
        h when h < 25 -> first
        h when h < 32 -> first <> " " <> Enum.at(@emoji, hash(i, :emoji, length(@emoji)))
        _ -> first <> " " <> surname
      end

    %{i: i, username: "#{first_lat}.#{sur_lat}#{i}", display_name: display}
  end

  @doc "Ник на сервере у немногих: `nil` — без ника."
  def server_nick(i) do
    if hash(i, :server_nick, 100) < 4,
      do: Enum.at(@server_nicks, hash(i, :which_nick, length(@server_nicks)))
  end

  def hash(i, salt, range), do: :erlang.phash2({i, salt}, range)

  defp female?(i), do: hash(i, :gender, 2) == 1
end

defmodule ClientBench.Seed do
  @moduledoc false

  import Ecto.Query

  alias ClientBench.Seed.{Png, Text}
  alias Kitsulan.{Direct, Files, Guilds, Identity, Instance, Messages, Registration, Repo}
  alias Kitsulan.Files.Placement
  alias Kitsulan.Guilds.{Guild, Permissions}
  alias Kitsulan.Identity.User
  alias Kitsulan.Messages.Message

  @bench "bench"
  @password_env "KITSULAN_BENCH_PASSWORD"
  @people 999
  @device %{
    name: "Сидер замеров клиента",
    client_kind: :unspecified,
    client_version: "",
    remote_ip: ""
  }

  @big_name "Большая нора"
  @big_channel "общий"
  @big_messages 10_000
  # До какого сообщения #общий прочитан у `bench`: дальше — хвост непрочитанного с упоминаниями.
  # Свои сообщения `bench` в хвосте двигают прочитанное дальше (так ядро и считает), поэтому
  # непрочитанных остаётся несколько десятков, а не 150.
  @big_read_up_to 9_850
  @big_bench_mentions [9_870, 9_910, 9_960, 9_995]
  @big_pins [1, 777, 2_500, 5_000, 7_500, 9_000, 9_999]
  @dm_peers 60..89
  @dm_messages 20

  # Роли большого сообщества сверху вниз. `share` — доля участников с ролью в процентах; у ролей
  # администрации её нет: их получают первые по номеру люди.
  @roles [
    %{name: "Администраторы", color: 0xE74C3C, perms: [:administrator], hoist: true, emoji: "🛡️"},
    %{
      name: "Модераторы",
      color: 0x3498DB,
      perms: [
        :manage_messages,
        :kick_members,
        :ban_members,
        :mute_members,
        :move_members,
        :manage_nicknames,
        :pin_messages,
        :mention_everyone
      ],
      hoist: true,
      mentionable: true,
      emoji: "🔨"
    },
    %{
      name: "Помощники",
      color: 0x1ABC9C,
      perms: [:manage_messages, :pin_messages],
      hoist: true,
      mentionable: true
    },
    %{name: "Разработчики", color: 0x9B59B6, hoist: true, share: 6, emoji: "💻"},
    %{name: "Дизайнеры", color: 0xE91E63, hoist: true, share: 3, emoji: "🎨"},
    %{name: "Тестировщики", color: 0xF1C40F, share: 3},
    %{name: "Ветераны", color: 0xE67E22, hoist: true, share: 10},
    %{name: "Бустеры", color: 0xFF73FA, hoist: true, share: 3, emoji: "💎"},
    %{name: "Стримеры", color: 0x8E44AD, mentionable: true, share: 2},
    %{name: "Художники", color: 0xFF7F50, share: 4},
    %{name: "Музыканты", color: 0x2ECC71, share: 4, emoji: "🎸"},
    %{name: "Писатели", color: 0x95A5A6, share: 3},
    %{name: "Игроки", color: 0x206694, mentionable: true, share: 15, emoji: "🎮"},
    %{name: "Ночные совы", color: 0x34495E, share: 8, emoji: "🦉"},
    %{name: "Ранние пташки", color: 0xF39C12, share: 5},
    %{name: "Новички", color: 0xA3E4D7, share: 20},
    %{name: "Знатоки Elixir", color: 0x6E4A7E, mentionable: true, share: 4},
    %{name: "Любители Go", color: 0x00ADD8, share: 4},
    %{name: "Rust-сообщество", color: 0xDEA584, share: 3},
    %{name: "Фронтенд", color: 0x61DAFB, share: 5},
    %{name: "Бэкенд", color: 0x4E9A06, share: 5},
    %{name: "DevOps", color: 0x326CE5, share: 3},
    %{name: "Мобильщики", color: 0xA4C639, share: 2},
    %{name: "Переводчики", color: 0xC0392B, share: 2},
    %{name: "Фотографы", color: 0xD35400, share: 3, emoji: "📷"},
    %{name: "Киноманы", color: 0x7F8C8D, share: 6},
    %{name: "Книжный клуб", color: 0x16A085, share: 4, emoji: "📚"},
    %{name: "Котики", color: 0xFFB6C1, share: 10, emoji: "🐱"},
    %{name: "Лисы", color: 0xFF6B00, hoist: true, share: 8, emoji: "🦊"},
    %{name: "Без цвета", color: 0, share: 5}
  ]

  @categories ["Информация", "Общение", "Разработка", "Творчество", "Голосовые", "Модерация"]

  # Каналы большого сообщества: {категория, вид, название, тема, особенности}. #общий создаётся
  # вместе с сообществом. `:read_only` — писать может только администрация, `:staff` — канал
  # модераторов, `:slowmode` — медленный режим (там нет сообщений сидера), `:limit` — предел
  # голосового канала.
  @big_channels [
    {"Информация", :text, "правила", "Прочитайте, прежде чем писать", [:read_only]},
    {"Информация", :text, "объявления", "Новости сервера и сообщества", [:read_only]},
    {"Информация", :text, "faq", "Частые вопросы и полезные ссылки", [:read_only]},
    {"Информация", :text, "новости", "Новости из мира технологий", []},
    {"Информация", :text, "роли", "Как получить роль", []},
    {"Общение", :text, "общий", "Обо всём на свете", []},
    {"Общение", :text, "флуд", "Здесь можно всё (почти)", []},
    {"Общение", :text, "мемы", "Смешное и не очень", []},
    {"Общение", :text, "знакомства", "Расскажите о себе", []},
    {"Общение", :text, "вопросы", "Спрашивайте — ответим", []},
    {"Общение", :text, "оффтоп", "", []},
    {"Общение", :text, "фото-котиков", "Котики, и только котики", []},
    {"Общение", :text, "музыка", "Что слушаете?", []},
    {"Общение", :text, "кино-и-сериалы", "Без спойлеров, пожалуйста", []},
    {"Общение", :text, "книги", "", []},
    {"Общение", :text, "игры", "Ищем тиммейтов", []},
    {"Общение", :text, "путешествия", "", []},
    {"Общение", :text, "еда", "Рецепты и фото еды", []},
    {"Разработка", :text, "elixir", "Elixir, Phoenix, Ecto и всё на BEAM", []},
    {"Разработка", :text, "go", "", []},
    {"Разработка", :text, "rust", "", []},
    {"Разработка", :text, "фронтенд", "Svelte, TypeScript, CSS", []},
    {"Разработка", :text, "бэкенд", "", []},
    {"Разработка", :text, "базы-данных", "Postgres, SQLite и компания", []},
    {"Разработка", :text, "devops", "", []},
    {"Разработка", :text, "мобильная-разработка", "", []},
    {"Разработка", :text, "безопасность", "", []},
    {"Разработка", :text, "архитектура", "", []},
    {"Разработка", :text, "код-ревью", "Кидайте ссылки на PR", []},
    {"Разработка", :text, "помогите-с-кодом", "Опишите, что ожидали и что получили", []},
    {"Творчество", :text, "рисунки", "", []},
    {"Творчество", :text, "фотография", "", []},
    {"Творчество", :text, "своя-музыка", "", []},
    {"Творчество", :text, "тексты", "", []},
    {"Творчество", :text, "3d-и-анимация", "", []},
    {"Творчество", :text, "рукоделие", "", []},
    {"Творчество", :text, "косплей", "", []},
    {"Голосовые", :text, "без-микрофона", "Для тех, кто в голосовом без микрофона", []},
    {"Голосовые", :voice, "Общий голосовой", "", []},
    {"Голосовые", :voice, "Игровая", "", []},
    {"Голосовые", :voice, "Музыкальная", "", []},
    {"Голосовые", :voice, "Тихая комната", "", [:limit]},
    {"Голосовые", :voice, "Созвоны", "", []},
    {"Голосовые", :voice, "Стримы", "", []},
    {"Модерация", :text, "модераторская", "Только для модераторов", [:staff]},
    {"Модерация", :text, "логи", "", [:staff]},
    {"Модерация", :text, "жалобы", "Сообщите о нарушении", []},
    {"Модерация", :text, "предложения", "Идеи для сообщества", [:slowmode]},
    {"Модерация", :text, "архив", "Старые обсуждения", [:read_only]},
    {"Модерация", :text, "песочница", "Для экспериментов с ботами", []}
  ]

  # Сообщения большого сообщества, кроме #общий: {канал, сколько, профиль, кто пишет}.
  @big_fill [
    {"объявления", 100, :announce, :admins},
    {"флуд", 300, :chat, :crowd},
    {"мемы", 150, :photos, :crowd},
    {"вопросы", 200, :dev, :crowd},
    {"elixir", 250, :dev, :crowd},
    {"go", 120, :dev, :crowd},
    {"помогите-с-кодом", 180, :dev, :crowd},
    {"фото-котиков", 100, :photos, :crowd},
    {"знакомства", 40, :chat, :crowd},
    {"музыка", 25, :chat, :crowd},
    {"модераторская", 30, :staff, :staff},
    {"код-ревью", 20, :dev, :crowd},
    {"рисунки", 15, :photos, :crowd},
    {"игры", 30, :chat, :crowd}
  ]

  # Каналы большого сообщества, которые `bench` не читал совсем.
  @big_unread ["флуд", "мемы"]

  # Малые сообщества: {название, профиль, текстовые каналы, канал с картинками}. Нечётные — у
  # `bench`, чётные — у людей, `bench` вступает по инвайту.
  @small [
    {"Клуб любителей чая", :chat, ~w(общий сорта посуда встречи), nil},
    {"Настолки по пятницам", :chat,
     ~w(общий расписание правила-игр поиск-игроков фото-партий обмен), nil},
    {"Сад и огород", :chat, ~w(общий рассада урожай), nil},
    {"Бег по утрам", :chat, ~w(общий тренировки забеги экипировка питание), nil},
    {"Elixir-кружок", :dev, ~w(общий вопросы проекты ссылки ревью вакансии оффтоп), nil},
    {"Фотопрогулки", :chat, ~w(общий снимки маршруты техника), "снимки"},
    {"Киноклуб «Плёнка»", :chat,
     ~w(общий что-посмотреть обсуждение рецензии афиша оффтоп голосования архив), nil},
    {"Велосипедисты", :chat, ~w(общий маршруты ремонт), nil},
    {"Книжная полка", :chat, ~w(общий сейчас-читаю рецензии обмен-книгами цитаты клуб), nil},
    {"Кошачий приют", :chat,
     ~w(общий фото ищут-дом нашли-дом помощь волонтёры отчёты вопросы-ветеринару оффтоп объявления),
     "фото"},
    {"Учим японский", :chat, ~w(общий грамматика кандзи практика аниме-без-субтитров), nil},
    {"Домашняя лаборатория", :dev,
     ~w(общий железо сеть сервисы бэкапы мониторинг автоматизация оффтоп вопросы), nil},
    {"Рыбалка", :chat, ~w(общий места снасти), nil},
    {"Аниме-вечера", :chat, ~w(общий сезон обсуждение арты голосования оффтоп мемы), nil}
  ]

  # --- Запуск ---

  def main do
    started = System.monotonic_time(:millisecond)
    check_reactions!()
    log("сидер замеров клиента: узел #{node()}")

    {bench, status} = ensure_bench()

    # seed.sh по этой строке решает, записывать ли пароль в test-accounts.md.
    IO.puts("BENCH_ACCOUNT: #{status}")

    big = ensure_big_guild(bench)
    people = ensure_people(big, bench)
    roles = ensure_roles(big, bench)
    assign_roles(big, bench, people, roles)
    channels = ensure_big_channels(big, bench, roles)
    smalls = ensure_small_guilds(bench, people)
    images = upload_images(bench, [big.id | for(s <- smalls, s.photos != nil, do: s.guild.id)])
    log("структура готова за #{since(started)}")

    big_jobs = big_jobs(big, bench, people, roles, channels, images)
    {[faq], big_jobs} = Enum.split_with(big_jobs, &(&1.name == "faq"))
    {[main_job], other_big} = Enum.split_with(big_jobs, &(&1.name == @big_channel))
    small_jobs = Enum.flat_map(smalls, &small_jobs(&1, bench, images))
    dm_jobs = dm_jobs(bench, people)

    # Сначала ссылки FAQ: превью собираются раз на адрес, дальше Kitsunebi отдаёт их из кеша.
    fill(faq)
    wait_embeds(60_000)

    fill_started = System.monotonic_time(:millisecond)

    [[main_job], other_big, small_jobs, dm_jobs]
    |> Enum.map(fn jobs -> Task.async(fn -> Enum.each(jobs, &fill/1) end) end)
    |> Task.await_many(:infinity)

    log("сообщения готовы за #{since(fill_started)}")
    wait_embeds(120_000)

    mark_read(bench, [faq, main_job | other_big], small_jobs, dm_jobs)
    if status == :created, do: check_login(bench)
    summary(bench, big, main_job)
    log("готово за #{since(started)}")
  end

  # --- bench ---

  defp ensure_bench do
    case Repo.get_by(User, username: @bench) do
      %User{} = user ->
        log("bench уже есть (id #{user.id}) — пароль прежний")
        {user, :exists}

      nil ->
        password = bench_password() || raise "нет пароля bench: задайте #{@password_env}"

        attrs = %{
          username: @bench,
          password: password,
          display_name: "Замеры",
          instance_invite: instance_invite(),
          device: @device
        }

        account = ok!(Registration.register(attrs), "регистрация bench")
        Identity.logout(account.session.device)
        log("bench создан (id #{account.user.id})")
        {account.user, :created}
    end
  end

  # Переменная окружения процесса `bin/kitsulan rpc`: его узел — тот, где живёт group leader.
  defp bench_password do
    caller = node(Process.group_leader())

    from_caller =
      if caller != node(), do: :erpc.call(caller, System, :get_env, [@password_env], 10_000)

    from_caller || System.get_env(@password_env)
  end

  # Приглашение на инстанс для `bench` — от имени администратора, на один вход и на час.
  defp instance_invite do
    case Instance.settings().registration_mode do
      :open ->
        ""

      :invite_only ->
        admin =
          Repo.one(
            from u in User,
              where: fragment("(? & 4) <> 0", u.flags),
              order_by: u.id,
              limit: 1
          ) || raise "на инстансе нет администратора — некому выдать приглашение"

        {:ok, code, _invite} = Instance.create_invite({:rpc, admin.id}, 3_600, 1)
        log("приглашение на инстанс для bench — от имени администратора #{admin.username}")
        code

      :closed ->
        raise "регистрация на инстансе закрыта — откройте её (хотя бы по приглашению)"
    end
  end

  # --- Большое сообщество ---

  defp ensure_big_guild(bench) do
    case find_guild(bench.id, @big_name) do
      %Guild{} = guild ->
        log("#{@big_name}: уже есть (id #{guild.id})")
        guild

      nil ->
        categories = Enum.map(@categories, &%{kind: :category, name: &1, parent: 0})

        # #общий — сразу в «Общение»: категория вторая по списку.
        initial = List.insert_at(categories, 2, %{kind: :text, name: @big_channel, parent: 2})
        attrs = %{name: @big_name, icon_blake3: nil, initial_channels: initial}
        guild = ok!(Guilds.create_guild(bench.id, attrs), "создание #{@big_name}")
        log("#{@big_name}: создано (id #{guild.id})")
        guild
    end
  end

  # Люди 1..999 — регистрация по инвайту большого сообщества (Р28): учётка и членство разом.
  defp ensure_people(big, bench) do
    plan = Enum.map(1..@people, &Text.person/1)
    ids = user_ids(Enum.map(plan, & &1.username))
    missing = Enum.reject(plan, &Map.has_key?(ids, &1.username))

    if missing != [] do
      started = System.monotonic_time(:millisecond)
      invite = guild_invite(big.id, bench.id, length(missing))
      password = Base.url_encode64(:crypto.strong_rand_bytes(24), padding: false)
      done = :counters.new(1, [])

      missing
      |> Task.async_stream(
        fn person ->
          register(person, invite.code, password)
          :counters.add(done, 1, 1)
          count = :counters.get(done, 1)
          if rem(count, 100) == 0, do: log("люди: #{count} из #{length(missing)}")
        end,
        max_concurrency: 4,
        timeout: :infinity
      )
      |> Stream.run()

      log("люди: зарегистрировано #{length(missing)} за #{since(started)}")
    end

    ids = user_ids(Enum.map(plan, & &1.username))
    people = Enum.map(plan, &Map.put(&1, :id, Map.fetch!(ids, &1.username)))

    # Учётка есть, а в сообществе нет (прерванный запуск) — вступить по инвайту.
    {:ok, state} = Guilds.state(big.id)
    outside = Enum.reject(people, &Map.has_key?(state.members, &1.id))

    if outside != [] do
      invite = guild_invite(big.id, bench.id, length(outside))

      Enum.each(
        outside,
        &ok!(Guilds.join_by_invite(&1.id, invite.code), "вступление #{&1.username}")
      )

      log("люди: вступили в #{@big_name} — #{length(outside)}")
    end

    log("люди: #{length(people)} (и bench)")
    people
  end

  defp register(person, code, password) do
    attrs = %{
      username: person.username,
      password: password,
      display_name: person.display_name,
      instance_invite: code,
      device: @device
    }

    case Registration.register(attrs) do
      # Сессия регистрации не нужна: под этими людьми не входят.
      {:ok, account} -> Identity.logout(account.session.device)
      {:error, %{reason: :username_taken}} -> :ok
      {:error, error} -> fail!("регистрация #{person.username}", error)
    end
  end

  defp user_ids(usernames) do
    Repo.all(from u in User, where: u.username in ^usernames, select: {u.username, u.id})
    |> Map.new()
  end

  defp ensure_roles(big, bench) do
    {:ok, state} = Guilds.state(big.id)
    have = Map.new(state.roles, fn {_id, role} -> {role.name, role.id} end)
    missing = Enum.reject(@roles, &Map.has_key?(have, &1.name))

    # Новая роль встаёт сразу над @everyone — создаём снизу вверх.
    for spec <- Enum.reverse(missing) do
      attrs = %{
        name: spec.name,
        permissions: Permissions.mask(Map.get(spec, :perms, [])),
        color: spec.color
      }

      role = ok!(Guilds.create_role(big.id, bench.id, attrs), "роль #{spec.name}")

      flags = %{
        hoist: Map.get(spec, :hoist, false),
        mentionable: Map.get(spec, :mentionable, false),
        unicode_emoji: Map.get(spec, :emoji)
      }

      if flags != %{hoist: false, mentionable: false, unicode_emoji: nil},
        do: ok!(Guilds.update_role(big.id, bench.id, role.id, flags), "роль #{spec.name}")
    end

    if missing != [], do: log("роли: создано #{length(missing)}")
    {:ok, state} = Guilds.state(big.id)
    Map.new(state.roles, fn {_id, role} -> {role.name, role.id} end)
  end

  # Роли и ники участникам — тем, у кого их ещё нет.
  defp assign_roles(big, bench, people, roles) do
    {:ok, state} = Guilds.state(big.id)
    plan = [{bench.id, ["Администраторы", "Лисы"], nil} | Enum.map(people, &role_plan/1)]

    changed =
      Enum.count(plan, fn {user_id, names, nick} ->
        member = Map.fetch!(state.members, user_id)
        roles? = names != [] and member.role_ids == []
        nick? = nick != nil and member.nickname == ""

        if roles? or nick? do
          attrs = %{
            nickname: if(nick?, do: nick),
            replace_roles: roles?,
            role_ids: Enum.map(names, &Map.fetch!(roles, &1)),
            voice_mute: nil,
            voice_deaf: nil
          }

          ok!(Guilds.update_member(big.id, bench.id, user_id, attrs), "роли участника #{user_id}")
          true
        else
          false
        end
      end)

    log("роли участников: выдано #{changed}")
  end

  defp role_plan(person) do
    i = person.i

    staff =
      cond do
        i <= 3 -> ["Администраторы"]
        i <= 15 -> ["Модераторы"]
        i <= 40 -> ["Помощники"]
        true -> []
      end

    interests =
      for spec <- @roles,
          Map.has_key?(spec, :share),
          Text.hash(i, spec.name, 100) < spec.share,
          do: spec.name

    {person.id, staff ++ interests, Text.server_nick(i)}
  end

  defp ensure_big_channels(big, bench, roles) do
    {:ok, state} = Guilds.state(big.id)
    have = channel_index(state)
    staff_roles = [roles["Модераторы"], roles["Помощники"]]

    created =
      Enum.count(@big_channels, fn {category, kind, name, topic, features} ->
        if Map.has_key?(have, {:channel, name}) do
          false
        else
          attrs = %{
            kind: kind,
            name: name,
            parent_id: Map.fetch!(have, {:category, category}).id,
            topic: topic,
            nsfw: false,
            slowmode_ms: if(:slowmode in features, do: 30_000, else: 0),
            user_limit: if(:limit in features, do: 5, else: 0),
            bitrate: 0,
            e2ee: false,
            overwrites: overwrites(big.id, features, staff_roles)
          }

          ok!(Guilds.create_channel(big.id, bench.id, attrs), "канал #{name}")
          true
        end
      end)

    if created > 0, do: log("каналы #{@big_name}: создано #{created}")
    {:ok, state} = Guilds.state(big.id)
    for {{:channel, name}, channel} <- channel_index(state), into: %{}, do: {name, channel.id}
  end

  defp overwrites(guild_id, features, staff_roles) do
    cond do
      :read_only in features ->
        [%{target: :role, target_id: guild_id, allow: 0, deny: mask([:send_messages])}]

      :staff in features ->
        [%{target: :role, target_id: guild_id, allow: 0, deny: mask([:view_channel])}] ++
          for(
            id <- staff_roles,
            do: %{target: :role, target_id: id, allow: mask([:view_channel]), deny: 0}
          )

      true ->
        []
    end
  end

  defp mask(permissions), do: Permissions.mask(permissions)

  defp channel_index(state) do
    for {_id, channel} <- state.channels, into: %{} do
      {{if(channel.kind == :category, do: :category, else: :channel), channel.name}, channel}
    end
  end

  # --- Малые сообщества ---

  defp ensure_small_guilds(bench, people) do
    by_i = Map.new(people, &{&1.i, &1.id})

    smalls =
      for {{name, profile, texts, photos}, k} <- Enum.with_index(@small, 1) do
        owner_id = if rem(k, 2) == 1, do: bench.id, else: Map.fetch!(by_i, 200 + k)
        guild = find_guild(owner_id, name) || create_small(owner_id, name, texts, k)
        count = 6 + rem(k * 13, 35)
        members = for i <- (300 + 40 * k)..(300 + 40 * k + count - 1), do: Map.fetch!(by_i, i)
        joined = join_all(guild.id, owner_id, Enum.uniq([bench.id | members]) -- [owner_id])
        {:ok, state} = Guilds.state(guild.id)
        index = channel_index(state)
        channels = for t <- texts, do: {t, Map.fetch!(index, {:channel, t}).id}

        %{
          k: k,
          guild: guild,
          owner_id: owner_id,
          profile: profile,
          photos: photos,
          channels: channels,
          members: Map.keys(state.members),
          joined: joined
        }
      end

    joined = smalls |> Enum.map(& &1.joined) |> Enum.sum()
    log("малые сообщества: #{length(smalls)}, вступлений сейчас — #{joined}")
    smalls
  end

  defp create_small(owner_id, name, texts, k) do
    voice? = rem(k, 2) == 1

    initial =
      if length(texts) >= 6 do
        voice =
          if voice?,
            do: [
              %{kind: :category, name: "Голос", parent: 0},
              %{kind: :voice, name: "Голосовой", parent: length(texts) + 2}
            ],
            else: []

        [%{kind: :category, name: "Каналы", parent: 0}] ++
          Enum.map(texts, &%{kind: :text, name: &1, parent: 1}) ++ voice
      else
        voice = if voice?, do: [%{kind: :voice, name: "Голосовой", parent: 0}], else: []
        Enum.map(texts, &%{kind: :text, name: &1, parent: 0}) ++ voice
      end

    attrs = %{name: name, icon_blake3: nil, initial_channels: initial}
    guild = ok!(Guilds.create_guild(owner_id, attrs), "создание #{name}")
    log("#{name}: создано (id #{guild.id})")
    guild
  end

  defp join_all(guild_id, owner_id, user_ids) do
    {:ok, state} = Guilds.state(guild_id)
    outside = Enum.reject(user_ids, &Map.has_key?(state.members, &1))

    if outside != [] do
      invite = guild_invite(guild_id, owner_id, length(outside))
      Enum.each(outside, &ok!(Guilds.join_by_invite(&1, invite.code), "вступление #{&1}"))
    end

    length(outside)
  end

  # Инвайт сообщества: на час и ровно на нужное число вступлений.
  defp guild_invite(guild_id, actor, uses),
    do: ok!(Guilds.create_invite(guild_id, actor, 0, 3_600, uses), "инвайт #{guild_id}")

  defp find_guild(owner_id, name) do
    Repo.one(
      from g in Guild,
        where: g.owner_id == ^owner_id and g.name == ^name and is_nil(g.deleted_at),
        order_by: g.id,
        limit: 1
    )
  end

  # --- Картинки ---

  # Картинки — в неймспейс каждого сообщества, где они нужны: как загрузка клиента — паспорт ядра
  # (`Files.upload/3`) и PUT в Kitsunebi; к сообщению их прикрепляет `Files.attach/4`, как SendMessage.
  defp upload_images(bench, guild_ids) do
    case Files.internal_base() do
      {:ok, base} ->
        started = System.monotonic_time(:millisecond)
        rendered = Enum.map(Png.specs(), &Map.put(&1, :bytes, Png.render(&1)))

        images =
          Map.new(guild_ids, fn guild_id ->
            {guild_id, Enum.map(rendered, &upload(base, bench, guild_id, &1))}
          end)

        log("картинки: #{length(rendered)} в #{length(guild_ids)} сообществ за #{since(started)}")
        images

      {:error, _} ->
        log("картинки: Kitsunebi на инстансе нет — сообщения без вложений")
        %{}
    end
  end

  defp upload(base, bench, guild_id, image) do
    namespace = Files.namespace(guild_id, 0)
    up = ok!(Files.upload(bench.id, namespace, byte_size(image.bytes)), "паспорт загрузки")

    response =
      Req.put!(base <> "/v1/ns/" <> namespace <> "/blob",
        body: image.bytes,
        headers: [{"kitsunebi-passport", up.passport}],
        retry: false
      )

    if response.status not in [200, 201],
      do: raise("загрузка #{image.name}: Kitsunebi ответил #{response.status}")

    %{
      hash: Base.decode16!(response.body["blake3"], case: :lower),
      name: image.name,
      alt: image.alt
    }
  end

  # --- Задания на сообщения ---

  defp big_jobs(big, bench, people, roles, channels, images) do
    by_i = Map.new(people, &{&1.i, &1.id})
    ids = fn range -> for i <- range, do: Map.fetch!(by_i, i) end

    # Автор №5 по активности — bench: свои сообщения тоже должны встречаться.
    authors = zipf(List.insert_at(ids.(1..49), 4, bench.id))
    crowd = zipf(List.insert_at(ids.(1..150), 9, bench.id))
    staff = zipf([bench.id | ids.(1..40)])
    admins = [{bench.id, 3} | for(id <- ids.(1..3), do: {id, 1})]
    mentionable = for name <- ~w(Модераторы Помощники Стримеры Игроки), do: roles[name]
    big_images = Map.get(images, big.id, [])

    base = %{
      guild_id: big.id,
      label: nil,
      authors: [],
      users: Map.values(by_i),
      roles: mentionable ++ [roles["Знатоки Elixir"]],
      bench: bench.id,
      bench_rate: 0.004,
      bench_mentions: MapSet.new(),
      reactors: [bench.id | ids.(1..400)],
      reaction_rate: 0.25,
      images: big_images,
      image_rate: 0.0,
      edit_rate: 0.015,
      reply_rate: 0.14,
      stickiness: 0.4,
      everyone_rate: 0.0,
      pins: MapSet.new(),
      pin_by: bench.id,
      progress: 100
    }

    main = %{
      base
      | label: "#{@big_name} ##{@big_channel}",
        authors: authors,
        image_rate: 0.025,
        bench_mentions: MapSet.new(@big_bench_mentions),
        pins: MapSet.new(@big_pins),
        progress: 1_000
    }

    main =
      Map.merge(main, %{
        name: @big_channel,
        channel_id: channels[@big_channel],
        target: @big_messages,
        profile: :chat
      })

    rules = %{
      base
      | label: "#{@big_name} #правила",
        authors: [{bench.id, 1}],
        reaction_rate: 1.0,
        edit_rate: 0.0,
        reply_rate: 0.0,
        pins: MapSet.new([1])
    }

    rules =
      Map.merge(rules, %{
        name: "правила",
        channel_id: channels["правила"],
        target: 3,
        profile: :rules
      })

    faq = %{
      base
      | label: "#{@big_name} #faq",
        authors: [{bench.id, 1}],
        reaction_rate: 0.3,
        edit_rate: 0.0,
        reply_rate: 0.0
    }

    faq =
      Map.merge(faq, %{
        name: "faq",
        channel_id: channels["faq"],
        target: length(Text.links()),
        profile: :links
      })

    rest =
      for {name, target, profile, who} <- @big_fill do
        {authors, reactors} =
          case who do
            :crowd -> {crowd, base.reactors}
            :staff -> {staff, Enum.map(staff, &elem(&1, 0))}
            :admins -> {admins, base.reactors}
          end

        %{
          base
          | label: "#{@big_name} ##{name}",
            authors: authors,
            reactors: reactors,
            image_rate: image_rate(profile),
            everyone_rate: if(profile == :announce, do: 0.06, else: 0.0),
            pins: if(profile == :announce, do: MapSet.new([1, 40, 95]), else: MapSet.new()),
            reply_rate: if(profile in [:announce, :staff], do: 0.03, else: base.reply_rate)
        }
        |> Map.merge(%{name: name, channel_id: channels[name], target: target, profile: profile})
      end

    [faq, main, rules | rest]
  end

  defp small_jobs(small, bench, images) do
    total = 20 + rem(small.k * 17, 61)
    text_channels = Enum.take(small.channels, 3)
    shares = Enum.take([0.6, 0.25, 0.15], length(text_channels))
    weights = zipf(small.members -- [small.owner_id])
    authors = [{small.owner_id, 2.0}, {bench.id, 1.0} | weights] |> Enum.uniq_by(&elem(&1, 0))
    guild_images = Map.get(images, small.guild.id, [])

    for {{name, channel_id}, share} <- Enum.zip(text_channels, shares) do
      profile = if name == small.photos, do: :photos, else: small.profile

      %{
        name: name,
        label: "#{small.guild.name} ##{name}",
        guild_id: small.guild.id,
        channel_id: channel_id,
        target: max(round(total * share), 3),
        profile: profile,
        authors: authors,
        users: small.members,
        roles: [],
        bench: bench.id,
        bench_rate: 0.02,
        bench_mentions: MapSet.new(),
        reactors: small.members,
        reaction_rate: 0.2,
        images: guild_images,
        image_rate: image_rate(profile),
        edit_rate: 0.02,
        reply_rate: 0.12,
        stickiness: 0.35,
        everyone_rate: 0.0,
        pins: MapSet.new(),
        pin_by: small.owner_id,
        progress: 100,
        read: rem(small.k, 2) == 0
      }
    end
  end

  defp dm_jobs(bench, people) do
    peers = for person <- people, person.i in @dm_peers, do: person

    for {peer, n} <- Enum.with_index(peers) do
      view = ok!(Direct.open(bench.id, peer.id), "личный канал с #{peer.username}")

      %{
        name: peer.username,
        label: "личный канал с #{peer.username}",
        guild_id: 0,
        channel_id: view.participant.channel_id,
        target: @dm_messages,
        profile: :dm,
        authors: [{bench.id, 1.0}, {peer.id, 1.0}],
        users: [],
        roles: [],
        bench: bench.id,
        bench_rate: 0.0,
        bench_mentions: MapSet.new(),
        reactors: [bench.id, peer.id],
        reaction_rate: 0.1,
        images: [],
        image_rate: 0.0,
        edit_rate: 0.03,
        reply_rate: 0.1,
        stickiness: 0.3,
        everyone_rate: 0.0,
        pins: MapSet.new(),
        pin_by: bench.id,
        progress: 100,
        read: n < 20
      }
    end
  end

  defp image_rate(:photos), do: 0.65
  defp image_rate(:dev), do: 0.02
  defp image_rate(:announce), do: 0.05
  defp image_rate(_profile), do: 0.0

  # Активность по закону Ципфа: первые пишут намного чаще последних.
  defp zipf(ids), do: for({id, k} <- Enum.with_index(ids, 1), do: {id, 1 / :math.pow(k, 0.9)})

  # --- Заполнение канала ---

  defp fill(job) do
    have = count_messages(job.channel_id)

    if have >= job.target do
      log("#{job.label}: уже #{have} — пропускаю")
    else
      started = System.monotonic_time(:millisecond)
      recent = recent_messages(job.channel_id)
      seed = :erlang.phash2({job.guild_id, job.name})

      Enum.reduce((have + 1)..job.target, {recent, nil}, fn index, {recent, previous} ->
        :rand.seed(:exsss, {seed, index, 2026})
        author = pick_author(job, previous)
        reply_to = pick_reply(job, recent, author)

        ctx = %{
          index: index,
          users: job.users,
          roles: job.roles,
          bench: job.bench,
          bench_rate: job.bench_rate,
          force_bench: MapSet.member?(job.bench_mentions, index),
          everyone: :rand.uniform() < job.everyone_rate
        }

        content = Text.compose(job.profile, ctx)
        images = pick_images(job)
        content = if content == "" and images == [], do: Text.short(), else: content
        message = send!(job, author, content, reply_to, images)
        maybe_edit(job, message, author, content)
        if MapSet.member?(job.pins, index), do: pin!(job, message)
        react(job, message)

        if rem(index, job.progress) == 0,
          do: log("#{job.label}: #{index} из #{job.target} (#{since(started)})")

        {Enum.take([{message.id, author} | recent], 50), author}
      end)

      log("#{job.label}: #{job.target - have} сообщений за #{since(started)}")
    end
  end

  defp pick_author(job, previous) do
    if previous != nil and :rand.uniform() < job.stickiness,
      do: previous,
      else: Text.weighted(job.authors)
  end

  # Ответ — чаще на недавнее, иногда на давнее; на своё — нет.
  defp pick_reply(job, recent, author) do
    if :rand.uniform() < job.reply_rate do
      depth = if :rand.uniform() < 0.8, do: 8, else: 50

      case recent |> Enum.take(depth) |> Enum.reject(&(elem(&1, 1) == author)) do
        [] -> 0
        candidates -> candidates |> Enum.random() |> elem(0)
      end
    else
      0
    end
  end

  defp pick_images(%{images: []}), do: []

  defp pick_images(job) do
    if :rand.uniform() < job.image_rate,
      do: Enum.take_random(job.images, Text.weighted([{1, 70}, {2, 18}, {3, 8}, {4, 4}])),
      else: []
  end

  defp send!(job, author, content, reply_to, images) do
    attrs = %{
      content: content,
      nonce: 0,
      reply_to_id: reply_to,
      attachments: attach!(job, author, images),
      stickers: []
    }

    ok!(Messages.send_message(job.guild_id, author, job.channel_id, attrs), job.label).message
  end

  # Как SendMessage: ссылки на файлы неймспейса и правило размещения отправителя.
  defp attach!(_job, _author, []), do: []

  defp attach!(job, author, images) do
    limits = Instance.limits()
    user = Repo.get!(User, author)

    refs =
      for image <- images do
        %{
          blake3: image.hash,
          name: image.name,
          spoiler: :rand.uniform() < 0.06,
          description: if(:rand.uniform() < 0.2, do: image.alt, else: "")
        }
      end

    hold = %{
      large: limits.large_attachment_bytes,
      decide: Placement.decider(user, job.guild_id, job.channel_id)
    }

    namespace = Files.namespace(job.guild_id, job.channel_id)

    ok!(
      Files.attach(namespace, refs, limits.max_attachments_per_message, hold),
      job.label <> ": вложения"
    )
  end

  defp maybe_edit(job, message, author, content) do
    if content != "" and :rand.uniform() < job.edit_rate do
      edited = content <> Text.edit_suffix()

      ok!(
        Messages.edit_message(job.guild_id, author, job.channel_id, message.id, edited, 0),
        job.label <> ": правка"
      )
    end
  end

  defp pin!(job, message),
    do:
      ok!(
        Messages.pin_message(job.guild_id, job.pin_by, job.channel_id, message.id),
        job.label <> ": закреп"
      )

  # Реакции: у четверти сообщений, обычно одна-две, у популярных — десятки людей.
  defp react(job, message) do
    if :rand.uniform() < job.reaction_rate do
      popular = :rand.uniform() < 0.05
      kinds = Text.weighted([{1, 60}, {2, 25}, {3, 10}, {4, 4}, {6, 1}])

      for emoji <- Enum.take_random(Text.reactions(), kinds) do
        count =
          if popular,
            do: 8 + :rand.uniform(40),
            else: Text.weighted([{1, 50}, {2, 25}, {3, 12}, {5, 8}, {9, 5}])

        for user_id <- Enum.take_random(job.reactors, count) do
          ok!(
            Messages.add_reaction(job.guild_id, user_id, job.channel_id, message.id, emoji),
            job.label <> ": реакция"
          )
        end
      end
    end
  end

  defp count_messages(channel_id),
    do: Repo.aggregate(from(m in Message, where: m.channel_id == ^channel_id), :count)

  defp recent_messages(channel_id) do
    Repo.all(
      from m in Message,
        where: m.channel_id == ^channel_id,
        order_by: [desc: m.id],
        limit: 50,
        select: {m.id, m.author_id}
    )
  end

  defp message_at(channel_id, index) do
    Repo.one(
      from m in Message,
        where: m.channel_id == ^channel_id,
        order_by: [asc: m.id],
        offset: ^(index - 1),
        limit: 1,
        select: m.id
    )
  end

  # Превью ссылок разворачиваются фоном (`Kitsulan.Messages.Embeds`) — дождаться их.
  defp wait_embeds(timeout_ms) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    wait_embeds_until(deadline, false)
  end

  defp wait_embeds_until(deadline, said?) do
    left = length(Task.Supervisor.children(Kitsulan.Messages.Embeds.Tasks))

    cond do
      left == 0 ->
        :ok

      System.monotonic_time(:millisecond) > deadline ->
        log("превью ссылок: ещё #{left} в работе — не жду")

      true ->
        if not said?, do: log("превью ссылок: жду #{left}")
        Process.sleep(500)
        wait_embeds_until(deadline, true)
    end
  end

  # --- Прочитанное bench ---

  defp mark_read(bench, big_jobs, small_jobs, dm_jobs) do
    big =
      for job <- big_jobs, job.name not in @big_unread do
        up_to = if job.name == @big_channel, do: @big_read_up_to, else: job.target
        {job, up_to}
      end

    small = for job <- small_jobs ++ dm_jobs, job.read, do: {job, job.target}

    for {job, up_to} <- big ++ small,
        message_id <- List.wrap(message_at(job.channel_id, up_to)) do
      ok!(Messages.ack_read(job.guild_id, bench.id, job.channel_id, message_id), job.label)
    end

    log("прочитанное bench: отмечено каналов — #{length(big) + length(small)}")
  end

  # Вход bench — функцией ядра, как Login; сессия сразу закрывается.
  defp check_login(bench) do
    device = %{@device | name: "Проверка входа сидера"}

    case Identity.login(@bench, bench_password(), device) do
      {:ok, %{session: session}} ->
        Identity.logout(session.device)
        log("вход bench (id #{bench.id}) по паролю — работает")

      {:ok, %{second_factor: _}} ->
        log("вход bench: просит второй шаг — пароль подошёл")

      {:error, error} ->
        fail!("вход bench не прошёл", error)
    end
  end

  defp summary(bench, big, main_job) do
    %{rows: [[guilds, members, channels, categories, roles]]} =
      Repo.query!(
        """
        SELECT
          (SELECT count(*) FROM members WHERE user_id = $1),
          (SELECT count(*) FROM members WHERE guild_id = $2),
          (SELECT count(*) FROM guild_channels WHERE guild_id = $2 AND kind <> 3 AND deleted_at IS NULL),
          (SELECT count(*) FROM guild_channels WHERE guild_id = $2 AND kind = 3 AND deleted_at IS NULL),
          (SELECT count(*) FROM roles WHERE guild_id = $2 AND id <> $2)
        """,
        [bench.id, big.id]
      )

    log(
      "итог: bench в #{guilds} сообществах; #{@big_name} (id #{big.id}) — #{members} участников, " <>
        "#{channels} каналов в #{categories} категориях, #{roles} ролей; " <>
        "##{@big_channel} (id #{main_job.channel_id}) — #{count_messages(main_job.channel_id)} сообщений"
    )
  end

  # --- Мелочи ---

  defp check_reactions! do
    bad = Enum.reject(Text.reactions(), &Kitsulan.Messages.Emoji.valid?/1)
    if bad != [], do: raise("реакции не проходят проверку ядра: #{inspect(bad)}")
  end

  defp ok!({:ok, value}, _what), do: value
  defp ok!({:error, error}, what), do: fail!(what, error)
  defp ok!(other, what), do: fail!(what, other)

  defp fail!(what, %Kitsulan.Error{message: message, reason: reason}),
    do: raise("#{what}: #{message} (#{inspect(reason)})")

  defp fail!(what, other), do: raise("#{what}: #{inspect(other)}")

  defp log(text), do: IO.puts("#{Time.utc_now() |> Time.truncate(:second)} #{text}")

  defp since(started) do
    ms = System.monotonic_time(:millisecond) - started

    if ms < 60_000,
      do: "#{Float.round(ms / 1000, 1)} с",
      else: "#{div(ms, 60_000)} мин #{rem(div(ms, 1000), 60)} с"
  end
end

try do
  ClientBench.Seed.main()
after
  # Модули сидера в узле ядра не оставляем.
  for module <- [ClientBench.Seed, ClientBench.Seed.Text, ClientBench.Seed.Png] do
    :code.delete(module)
    :code.purge(module)
  end
end
