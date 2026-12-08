# Разбор записи `traffic.mjs` (Р367): трафик шлюза по видам кадров, события открытого канала и остальных,
# вес `Synced`, сжатие записанных кадров (deflate с контекстом и без, zstd по кадру), HTTP по видам ответов,
# сверка со счётчиком ядра клиента. Кадры разбираются схемой ядра — запуск из services/core:
#
#   cd services/core && mix run --no-start ../../tools/client-bench/traffic_report.exs <каталог записи>
#
# Итог — Markdown в вывод и в `report.md` того же каталога.

defmodule ClientBench.TrafficReport do
  @moduledoc false

  alias Kitsulan.Gateway.V1, as: GW

  # Виды событий, которые в пассивном режиме вне фокуса становятся головой канала (Р367, шаг 3).
  @to_heads ~w(message_created message_updated messages_deleted reaction_updated reactions_cleared pin_updated)a
  # «Печатает…» в пассивном режиме — только каналы в фокусе.
  @focus_only ~w(typing_started)a
  # Оценка `ChannelHeads`: кадр не чаще раза в 10 с, голова канала ~70 Б (разбор 06.12), обёртка кадра.
  @heads_window_ms 10_000
  @head_bytes 70
  @heads_frame_bytes 12
  # zstd только для больших кадров — порог.
  @zstd_large 1024

  def main([dir]) do
    run = dir |> Path.join("run.json") |> File.read!() |> JSON.decode!()
    frames = dir |> Path.join("frames.jsonl") |> lines() |> Enum.map(&frame/1)
    http = dir |> Path.join("http.jsonl") |> lines()
    focus = focus_channel(run)

    report =
      [
        "# Замер трафика: #{run["label"]} (#{run["at"]})\n",
        "Канал наблюдателя — `#{run["channel"]}`; сокетов шлюза за запись — #{run["sockets"]}. " <>
          "Бот: #{run["bot"]["seconds"]} с, сделано #{inspect(run["bot"]["done"])}. " <>
          "Листание: #{run["scroll"]["note"]}.\n",
        phases(run, frames, http),
        kinds(run, frames, "bot"),
        focus_split(run, frames, focus),
        synced(frames),
        compression(frames),
        http_table(http),
        cross_check(run, frames)
      ]
      |> Enum.join("\n")

    File.write!(Path.join(dir, "report.md"), report)
    IO.puts(report)
  end

  def main(_), do: IO.puts(:stderr, "нужен каталог записи")

  defp lines(path) do
    path |> File.stream!() |> Stream.reject(&(&1 == "\n")) |> Enum.map(&JSON.decode!/1)
  end

  defp frame(%{"t" => t, "phase" => phase, "dir" => dir, "data" => data}) do
    bytes = Base.decode64!(data)
    {kind, channel} = decode(dir, bytes)

    %{
      t: t,
      phase: phase,
      dir: dir,
      bytes: bytes,
      size: byte_size(bytes),
      kind: kind,
      channel: channel
    }
  end

  defp decode("in", bytes) do
    case GW.ServerFrame.decode(bytes) do
      %GW.ServerFrame{kind: {:event, %GW.Event{kind: {kind, event}}}} ->
        {"event.#{kind}", channel_of(event)}

      %GW.ServerFrame{kind: {kind, _}} ->
        {Atom.to_string(kind), nil}

      _ ->
        {"unknown", nil}
    end
  rescue
    _ -> {"undecoded", nil}
  end

  defp decode("out", bytes) do
    case GW.ClientFrame.decode(bytes) do
      %GW.ClientFrame{kind: {:mutation, %GW.Mutation{kind: {kind, _}}}} ->
        {"mutation.#{kind}", nil}

      %GW.ClientFrame{kind: {kind, value}} ->
        {Atom.to_string(kind), channel_of(value)}

      _ ->
        {"unknown", nil}
    end
  rescue
    _ -> {"undecoded", nil}
  end

  defp channel_of(%{channel_id: id}) when is_integer(id) and id != 0, do: id
  defp channel_of(%{message: %{channel_id: id}}) when is_integer(id) and id != 0, do: id
  defp channel_of(_), do: nil

  defp focus_channel(run) do
    Enum.find_value(run["bot"]["channels"], fn channel ->
      if channel["focus"], do: String.to_integer(channel["channel_id"])
    end)
  end

  defp duration_min(run, phase) do
    %{"startMs" => from, "endMs" => to} = Enum.find(run["phases"], &(&1["name"] == phase))
    (to - from) / 60_000
  end

  # --- Таблицы ---

  defp phases(run, frames, http) do
    rows =
      for %{"name" => name} <- run["phases"] do
        mine = Enum.filter(frames, &(&1.phase == name))
        {in_frames, out_frames} = Enum.split_with(mine, &(&1.dir == "in"))
        responses = Enum.filter(http, &(&1["phase"] == name))
        minutes = duration_min(run, name)

        [
          name,
          num(minutes, 1),
          "#{length(in_frames)} / #{kib(sum(in_frames))}",
          "#{length(out_frames)} / #{kib(sum(out_frames))}",
          kib(round((sum(in_frames) + sum(out_frames)) / max(minutes, 0.001))),
          "#{length(responses)} / #{kib(Enum.sum(Enum.map(responses, & &1["bytes"])))}"
        ]
      end

    "## Фазы\n\n" <>
      table(
        [
          "фаза",
          "мин",
          "кадры сервера: число / КиБ",
          "кадры клиента",
          "шлюз, КиБ/мин",
          "HTTP: ответы / КиБ"
        ],
        rows
      )
  end

  defp kinds(run, frames, phase) do
    mine = Enum.filter(frames, &(&1.phase == phase))
    total = max(sum(mine), 1)
    minutes = duration_min(run, phase)

    rows =
      mine
      |> Enum.group_by(&{&1.dir, &1.kind})
      |> Enum.map(fn {{dir, kind}, list} -> {dir, kind, length(list), sum(list)} end)
      |> Enum.sort_by(fn {dir, _, _, bytes} -> {dir, -bytes} end)
      |> Enum.map(fn {dir, kind, count, bytes} ->
        [
          if(dir == "in", do: "←", else: "→"),
          "`#{kind}`",
          count,
          num(count / minutes, 1),
          kib(bytes),
          round(bytes / count),
          pct(bytes / total)
        ]
      end)

    "## Шлюз по видам кадров — фаза «#{phase}»\n\n← сервер → клиенту, → клиент → серверу.\n\n" <>
      table(["", "вид", "кадров", "в мин", "КиБ", "Б на кадр", "доля"], rows)
  end

  # События каналов: открытый канал (фокус), другие каналы — и что из этого пассивный режим заменит головами.
  defp focus_split(run, frames, focus) do
    events =
      Enum.filter(frames, &(&1.phase == "bot" and &1.dir == "in" and &1.channel != nil))

    {mine, other} = Enum.split_with(events, &(&1.channel == focus))
    all_in = frames |> Enum.filter(&(&1.phase == "bot" and &1.dir == "in")) |> sum()

    heads_kinds = Enum.map(@to_heads, &"event.#{&1}")
    focus_only = Enum.map(@focus_only, &"event.#{&1}")
    replaced = Enum.filter(other, &(&1.kind in heads_kinds))
    dropped = Enum.filter(other, &(&1.kind in focus_only))
    heads = heads_estimate(replaced)

    rows = [
      ["открытый канал", length(mine), kib(sum(mine)), pct(sum(mine) / max(all_in, 1))],
      ["другие каналы", length(other), kib(sum(other)), pct(sum(other) / max(all_in, 1))],
      [
        "— из них станут головами",
        length(replaced),
        kib(sum(replaced)),
        pct(sum(replaced) / max(all_in, 1))
      ],
      [
        "— из них «печатает…» (не придут)",
        length(dropped),
        kib(sum(dropped)),
        pct(sum(dropped) / max(all_in, 1))
      ],
      [
        "`ChannelHeads` вместо них (оценка)",
        heads.frames,
        kib(heads.bytes),
        pct(heads.bytes / max(all_in, 1))
      ]
    ]

    minutes = duration_min(run, "bot")
    saved = sum(replaced) + sum(dropped) - heads.bytes

    "## События каналов — фаза «bot»\n\n" <>
      table(["", "кадров", "КиБ", "доля кадров сервера"], rows) <>
      "\nОценка пассивного режима для этой сессии: −#{kib(saved)} КиБ " <>
      "(#{pct(saved / max(all_in, 1))} кадров сервера), #{kib(round(saved / minutes))} КиБ/мин. " <>
      "Голова — ~#{@head_bytes} Б на канал, кадр — не чаще раза в #{div(@heads_window_ms, 1000)} с; " <>
      "упоминания и личные приходят целиком — здесь не вычтены.\n"
  end

  defp heads_estimate(events) do
    windows =
      events
      |> Enum.group_by(&div(&1.t, @heads_window_ms))
      |> Enum.map(fn {_, list} -> list |> Enum.map(& &1.channel) |> Enum.uniq() |> length() end)

    %{
      frames: length(windows),
      bytes: Enum.sum(Enum.map(windows, &(@heads_frame_bytes + &1 * @head_bytes)))
    }
  end

  defp synced(frames) do
    rows =
      for frame <- frames, frame.kind in ["hello", "synced", "resumed"] do
        [frame.phase, "`#{frame.kind}`", kib(frame.size), compressed_row(frame.bytes)]
      end

    "## Вход в сессию\n\n" <>
      table(["фаза", "кадр", "КиБ", "deflate / zstd, КиБ"], rows)
  end

  defp compressed_row(bytes) do
    "#{kib(deflate_each([bytes]))} / #{kib(zstd_each([bytes], 0))}"
  end

  defp compression(frames) do
    rows =
      for {name, phase, dir} <- [
            {"сервер → клиенту, «bot»", "bot", "in"},
            {"клиент → серверу, «bot»", "bot", "out"},
            {"сервер → клиенту, «load»", "load", "in"}
          ] do
        payloads = for f <- frames, f.phase == phase, f.dir == dir, do: f.bytes
        raw = payloads |> Enum.map(&byte_size/1) |> Enum.sum()

        [
          name,
          kib(raw),
          ratio(deflate_stream(payloads), raw),
          ratio(deflate_each(payloads), raw),
          ratio(zstd_each(payloads, 0), raw),
          ratio(zstd_each(payloads, @zstd_large), raw)
        ]
      end

    "## Сжатие записанных кадров\n\n" <>
      "КиБ после сжатия и доля от исходного. deflate — как permessage-deflate (окно 15, `mem_level` 8, " <>
      "сброс после кадра, без хвоста `00 00 ff ff`); «с контекстом» — один поток на соединение, «без» — " <>
      "новый на кадр. zstd — кадр отдельно, уровень по умолчанию; «≥ 1 КиБ» — жмутся только большие.\n\n" <>
      table(
        ["поток", "КиБ", "deflate с контекстом", "deflate без", "zstd на кадр", "zstd ≥ 1 КиБ"],
        rows
      )
  end

  defp deflate_stream(payloads) do
    z = :zlib.open()
    :ok = :zlib.deflateInit(z, :default, :deflated, -15, 8, :default)
    total = Enum.sum(Enum.map(payloads, &deflated(z, &1)))
    :zlib.close(z)
    total
  end

  defp deflate_each(payloads) do
    z = :zlib.open()
    :ok = :zlib.deflateInit(z, :default, :deflated, -15, 8, :default)

    total =
      Enum.sum(
        Enum.map(payloads, fn payload ->
          size = deflated(z, payload)
          :ok = :zlib.deflateReset(z)
          size
        end)
      )

    :zlib.close(z)
    total
  end

  defp deflated(z, payload), do: IO.iodata_length(:zlib.deflate(z, payload, :sync)) - 4

  defp zstd_each(payloads, threshold) do
    Enum.sum(
      Enum.map(payloads, fn payload ->
        if byte_size(payload) >= threshold,
          do: IO.iodata_length(:zstd.compress(payload)),
          else: byte_size(payload)
      end)
    )
  end

  defp http_table(http) do
    rows =
      http
      |> Enum.group_by(&{&1["phase"], &1["type"], origin(&1["url"])})
      |> Enum.map(fn {{phase, type, origin}, list} ->
        bytes = list |> Enum.map(& &1["bytes"]) |> Enum.sum()
        cached = Enum.count(list, & &1["cached"])
        compressed = Enum.count(list, &(&1["encoding"] not in [nil, ""]))
        {phase, type, origin, length(list), cached, compressed, bytes}
      end)
      |> Enum.sort_by(fn {phase, _, _, _, _, _, bytes} -> {phase_order(phase), -bytes} end)
      |> Enum.map(fn {phase, type, origin, count, cached, compressed, bytes} ->
        [phase, type, origin, count, cached, compressed, kib(bytes)]
      end)

    "## HTTP по видам ответов\n\n" <>
      "Кеш браузера перед записью очищен — как первый заход. «из кеша» — ответы с диска или от воркера; " <>
      "«сжато» — с `content-encoding`. Байты — пришедшие по сети, с заголовками.\n\n" <>
      table(["фаза", "вид", "откуда", "ответов", "из кеша", "сжато", "КиБ"], rows)
  end

  defp origin(url), do: url |> URI.parse() |> then(&"#{&1.host}:#{&1.port}")
  defp phase_order("load"), do: 0
  defp phase_order("bot"), do: 1
  defp phase_order(_), do: 2

  # Счётчик ядра клиента копится с создания ядра; ядро одно на загрузку окна, поэтому фазы — разностью.
  defp cross_check(run, frames) do
    traffic = run["coreTraffic"]

    rows =
      for {phase, before} <- [{"bot", "load"}, {"scroll", "bot"}],
          traffic[phase] != nil and traffic[before] != nil,
          dir <- ["in", "out"] do
        core = core_bytes(traffic[phase], dir) - core_bytes(traffic[before], dir)
        recorded = frames |> Enum.filter(&(&1.phase == phase and &1.dir == dir)) |> sum()
        [phase, dir, core, recorded]
      end

    "## Сверка со счётчиком ядра клиента\n\n" <>
      "Байты кадров по счётчику ядра (`__kitsulanPerf.traffic()`, разность фаз) и по записи CDP; " <>
      "расхождение — кадры на границе фаз.\n\n" <>
      table(["фаза", "направление", "ядро клиента, Б", "запись, Б"], rows)
  end

  defp core_bytes(rows, dir),
    do: rows |> Enum.filter(&(&1["direction"] == dir)) |> Enum.map(& &1["bytes"]) |> Enum.sum()

  # --- Числа ---

  defp sum(frames), do: frames |> Enum.map(& &1.size) |> Enum.sum()

  defp ratio(compressed, raw), do: "#{kib(compressed)} (#{pct(compressed / max(raw, 1))})"

  defp kib(bytes), do: num(bytes / 1024, 1)
  defp pct(share), do: num(share * 100, 1) <> " %"

  defp num(value, digits) when is_integer(value), do: num(value / 1, digits)

  defp num(value, digits) do
    value |> :erlang.float_to_binary(decimals: digits) |> String.replace(".", ",")
  end

  defp table(header, rows) do
    line = fn cells -> "| " <> Enum.map_join(cells, " | ", &to_string/1) <> " |\n" end

    line.(header) <>
      line.(Enum.map(header, fn _ -> "---" end)) <>
      Enum.map_join(rows, "", line)
  end
end

# Без запуска приложения вывод не знает про UTF-8 — кириллица ушла бы escape-последовательностями.
:io.setopts(:standard_io, encoding: :unicode)
:io.setopts(:standard_error, encoding: :unicode)
ClientBench.TrafficReport.main(System.argv())
