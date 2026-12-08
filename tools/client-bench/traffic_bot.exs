# Бот замера трафика (Р367): люди «Большой норы» и двух малых сообществ пишут, правят, удаляют, ставят и
# снимают реакции и печатают в шести каналах, где `bench` участник. Запуск — `traffic.mjs` (или руками):
#
#   docker cp tools/client-bench/traffic_bot.exs kitsulan-fresh-core-1:/tmp/traffic-bot.exs
#   docker exec kitsulan-fresh-core-1 bin/kitsulan rpc \
#     'Code.eval_file("/tmp/traffic-bot.exs"); ClientBench.TrafficBot.start(600, "/tmp/traffic-bot.json")'
#
# `start` запускает бота отдельным процессом узла и сразу возвращается: долгий вызов `rpc` кластер fresh
# обрывает (`:noconnection` секунд через 18). Итог — JSON в файле контейнера: каналы (какой открыт у
# наблюдателя) и сколько чего сделано; сбои — в журнал узла. `run` — то же в вызывающем процессе, итог —
# строкой `TRAFFIC_BOT: {json}`.
#
# Всё — функциями ядра, как в seed.exs: события расходятся сессиям как в жизни. Пределы частоты стоят в слое
# RPC и сюда не доходят. Последовательность действий задана зерном — прогоны «до» и «после» одинаковы,
# разнится только время. Ссылок в тексте нет: превью ссылок ходили бы наружу.

for module <- [ClientBench.TrafficBot] do
  :code.purge(module)
  :code.delete(module)
end

defmodule ClientBench.TrafficBot do
  @moduledoc false

  import Ecto.Query

  alias Kitsulan.{Guilds, Messages, Repo}
  alias Kitsulan.Guilds.Guild
  alias Kitsulan.Identity.User

  @bench "bench"

  # {сообщество, канал, вес}. Первый — канал, открытый у наблюдателя (фокус).
  @channels [
    {"Большая нора", "общий", 2},
    {"Большая нора", "флуд", 6},
    {"Большая нора", "вопросы", 3},
    {"Большая нора", "мемы", 2},
    {"Клуб любителей чая", "общий", 2},
    {"Elixir-кружок", "вопросы", 2}
  ]

  # {действие, вес}.
  @actions [
    message: 45,
    react: 28,
    unreact: 7,
    edit: 6,
    delete: 4,
    typing: 10
  ]

  @emoji ["👍", "❤️", "😂", "🔥", "🎉", "🤔", "👀", "🙏"]

  @short [
    "ага",
    "да, согласен",
    "+1",
    "спасибо!",
    "лол",
    "а где посмотреть?",
    "сейчас гляну",
    "звучит неплохо",
    "у меня так же",
    "ну такое",
    "отлично 👍",
    "кто-нибудь пробовал?"
  ]

  @sentences [
    "Вчера наконец-то разобрался с этой штукой, оказалось, всё дело было в настройках по умолчанию.",
    "Если кому интересно, могу завтра вечером показать, как у меня это устроено.",
    "Кажется, после обновления стало заметно быстрее, но надо ещё понаблюдать пару дней.",
    "Подскажите, пожалуйста, с чего лучше начать, если раньше ничего такого не делал?",
    "Согласен с предыдущим сообщением, но есть нюанс: на больших объёмах всё ведёт себя иначе.",
    "Собираемся в субботу около двух, кто с нами — отпишитесь, чтобы знать, сколько нас будет."
  ]

  @long [
    "Расскажу подробнее, раз спрашивали. Сначала я пробовал сделать всё сам, без готовых решений, и " <>
      "потратил на это почти неделю. Потом нашёл описание, где всё разложено по шагам, и за вечер " <>
      "собрал работающий вариант. Главное, что я понял: не надо пытаться предусмотреть всё заранее, " <>
      "лучше сделать простое, посмотреть, как оно живёт, и уже потом усложнять там, где действительно " <>
      "нужно. Если будут вопросы — пишите сюда, отвечу, как появится минутка."
  ]

  # Сколько последних сообщений бота в канале помнить для реакций, правок и удалений.
  @recent 30

  def start(seconds, out, seed \\ 367) do
    File.rm(out)

    spawn(fn ->
      # Вызывающий процесс `rpc` уйдёт сразу — вывод бота идёт в журнал узла.
      Process.group_leader(self(), Process.whereis(:user))
      File.write!(out, JSON.encode!(summary(seconds, seed)))
    end)

    :ok
  end

  def run(seconds, seed \\ 367) do
    IO.puts("TRAFFIC_BOT: " <> JSON.encode!(summary(seconds, seed)))
  end

  defp summary(seconds, seed) do
    :rand.seed(:exsss, {seed, seed, seed})
    bench = Repo.one!(from u in User, where: u.username == @bench)
    channels = Enum.map(@channels, &resolve(&1, bench.id))
    deadline = System.monotonic_time(:millisecond) + seconds * 1000
    state = %{channels: channels, recent: %{}, reactions: %{}, done: %{}, bench: bench.id}
    state = loop(state, deadline)

    %{
      seconds: seconds,
      seed: seed,
      bench: Integer.to_string(bench.id),
      channels:
        for {channel, index} <- Enum.with_index(channels) do
          %{
            guild_id: Integer.to_string(channel.guild_id),
            channel_id: Integer.to_string(channel.channel_id),
            name: "#{channel.guild} #{channel.name}",
            focus: index == 0
          }
        end,
      done: state.done
    }
  end

  defp resolve({guild_name, channel_name, weight}, bench_id) do
    guilds =
      Repo.all(
        from g in Guild, where: g.name == ^guild_name and is_nil(g.deleted_at), order_by: g.id
      )

    {guild, state} =
      Enum.find_value(guilds, fn guild ->
        {:ok, state} = Guilds.state(guild.id)
        if Map.has_key?(state.members, bench_id), do: {guild, state}
      end) || raise "нет сообщества #{guild_name} с #{@bench}"

    channel =
      Enum.find_value(state.channels, fn {_id, channel} ->
        if channel.kind != :category and channel.name == channel_name, do: channel
      end) || raise "нет канала #{guild_name} #{channel_name}"

    %{
      guild: guild_name,
      name: channel_name,
      guild_id: guild.id,
      channel_id: channel.id,
      weight: weight,
      people: state.members |> Map.keys() |> List.delete(bench_id)
    }
  end

  defp loop(state, deadline) do
    if System.monotonic_time(:millisecond) >= deadline do
      state
    else
      channel = weighted(Enum.map(state.channels, &{&1, &1.weight}))
      state = act(weighted(@actions), channel, state)
      Process.sleep(400 + :rand.uniform(1600))
      loop(state, deadline)
    end
  end

  defp act(:message, channel, state) do
    author = Enum.random(channel.people)
    Guilds.Server.typing(channel.guild_id, author, channel.channel_id)
    Process.sleep(500 + :rand.uniform(2500))

    attrs = %{content: text(state), nonce: 0, reply_to_id: 0, attachments: [], stickers: []}

    case Messages.send_message(channel.guild_id, author, channel.channel_id, attrs) do
      {:ok, %{message: message}} ->
        recent =
          Map.update(state.recent, channel.channel_id, [{message.id, author}], fn list ->
            Enum.take([{message.id, author} | list], @recent)
          end)

        count(%{state | recent: recent}, :message)

      other ->
        count(state, {:failed, :message, other})
    end
  end

  defp act(:typing, channel, state) do
    Guilds.Server.typing(channel.guild_id, Enum.random(channel.people), channel.channel_id)
    count(state, :typing)
  end

  defp act(:react, channel, state) do
    with_recent(state, channel, :react, fn {message_id, _author} ->
      user = Enum.random(channel.people)
      emoji = Enum.random(@emoji)

      case Messages.add_reaction(channel.guild_id, user, channel.channel_id, message_id, emoji) do
        {:ok, _} ->
          reactions =
            Map.put(state.reactions, {channel.channel_id, message_id, user, emoji}, true)

          count(%{state | reactions: reactions}, :react)

        other ->
          count(state, {:failed, :react, other})
      end
    end)
  end

  defp act(:unreact, channel, state) do
    mine = for {{c, _, _, _} = key, _} <- state.reactions, c == channel.channel_id, do: key

    case mine do
      [] ->
        act(:react, channel, state)

      keys ->
        {_channel_id, message_id, user, emoji} = key = Enum.random(keys)

        result =
          Messages.remove_reaction(
            channel.guild_id,
            user,
            channel.channel_id,
            message_id,
            emoji,
            user
          )

        state = %{state | reactions: Map.delete(state.reactions, key)}

        case result do
          {:ok, _} -> count(state, :unreact)
          other -> count(state, {:failed, :unreact, other})
        end
    end
  end

  defp act(:edit, channel, state) do
    with_recent(state, channel, :edit, fn {message_id, author} ->
      content = text(state) <> " (upd)"

      case Messages.edit_message(
             channel.guild_id,
             author,
             channel.channel_id,
             message_id,
             content,
             0
           ) do
        {:ok, _} -> count(state, :edit)
        other -> count(state, {:failed, :edit, other})
      end
    end)
  end

  defp act(:delete, channel, state) do
    with_recent(state, channel, :delete, fn {message_id, author} = entry ->
      result =
        Messages.delete_messages(channel.guild_id, author, channel.channel_id, [message_id])

      recent = Map.update!(state.recent, channel.channel_id, &List.delete(&1, entry))

      reactions =
        Map.reject(state.reactions, fn {{c, m, _, _}, _} ->
          c == channel.channel_id and m == message_id
        end)

      state = %{state | recent: recent, reactions: reactions}

      case result do
        {:ok, _} -> count(state, :delete)
        other -> count(state, {:failed, :delete, other})
      end
    end)
  end

  # Сообщение бота в канале; пока их нет — сначала написать.
  defp with_recent(state, channel, _action, fun) do
    case Map.get(state.recent, channel.channel_id, []) do
      [] -> act(:message, channel, state)
      list -> fun.(Enum.random(list))
    end
  end

  # Текст: в основном коротко, иногда длинно; изредка — упоминание `bench` (в пассивном режиме оно
  # приходит целиком).
  defp text(state) do
    base = weighted([{@short, 60}, {@sentences, 32}, {@long, 8}]) |> Enum.random()
    if :rand.uniform(100) <= 2, do: "<@#{state.bench}> " <> base, else: base
  end

  defp count(state, {:failed, action, result}) do
    IO.puts("не вышло #{action}: #{inspect(result, limit: 5)}")
    %{state | done: Map.update(state.done, "failed_#{action}", 1, &(&1 + 1))}
  end

  defp count(state, action),
    do: %{state | done: Map.update(state.done, Atom.to_string(action), 1, &(&1 + 1))}

  defp weighted(items) do
    total = items |> Enum.map(&elem(&1, 1)) |> Enum.sum()
    pick = :rand.uniform() * total

    Enum.reduce_while(items, pick, fn {item, weight}, left ->
      if left < weight, do: {:halt, item}, else: {:cont, left - weight}
    end)
  end
end
