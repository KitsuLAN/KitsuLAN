defmodule Kitsulan.Releases do
  @moduledoc """
  Релизы сообщества (Р307, разбор «В» — `docs/REVIEW_public_content.md`): публичные файлы, которые
  читаются без входа и без ядра. Канал «Релизы»; сообщение в нём — версия релиза; файлы — в
  публичном неймспейсе сообщества на узле Kitsunebi (`Kitsulan.Files.Public`); список файлов —
  манифест; последняя версия — указатель, подписанный ключом инстанса.

  Публикуют люди с правом `publish_files` в канале «Релизы», когда администратор включил публичные
  файлы (`Instance.settings().public_files`). Снимают — они же и администратор инстанса; снять можно
  и при выключенных публичных файлах.

  Публикация — как отправка вложений: запросы к узлу — до процесса сообщества, запись — в нём
  (`Kitsulan.Messages.Commands.publish_release/5`):

  1. права и проверка запроса (`Kitsulan.Releases.Manifest`);
  2. размеры без ссылок, загрузка манифеста и проверка квоты сообщества;
  3. публичные ссылки и закрепы файлов и манифеста;
  4. номер указателя (растёт и при снятии), подпись, указатель — на узел;
  5. сообщение-версия и учёт; закрепы прежней версии снимаются.

  Что не вышло после ссылок — снимается через очередь (`Kitsulan.Files.release!/1`). Учёт: `releases`
  — последний номер, манифест (снят — нет) и сообщение последней версии; `release_files` — файлы
  всех версий: по ним снимаются закрепы и ссылки и считается квота сообщества
  (`Kitsulan.Files.Holds`).
  """

  import Ecto.Query

  alias Kitsulan.{Error, Files, Instance, Messages, Repo}
  alias Kitsulan.Files.{Holds, Public}
  alias Kitsulan.Guilds.Server
  alias Kitsulan.Messages.Commands
  alias Kitsulan.Releases.Manifest

  require Logger

  @doc "Паспорт загрузки файла релиза в публичный неймспейс сообщества."
  @spec upload(Kitsulan.Identity.User.t(), non_neg_integer(), non_neg_integer(), binary()) ::
          {:ok, map()} | {:error, Error.t()}
  def upload(user, channel_id, size, hashes \\ "") do
    max = Instance.limits().max_attachment_bytes

    cond do
      byte_size(hashes) > 32_000 or rem(byte_size(hashes), 32) != 0 ->
        {:error, Error.invalid("check_hashes", "ожидается до 1000 адресов BLAKE3")}

      size == 0 ->
        {:error, Error.invalid("size_bytes", "пустой файл", reason: :required)}

      size > max ->
        {:error,
         Error.new(:limit_exceeded, "файл больше #{max} байтов",
           reason: :file_too_large,
           params: %{max: max}
         )}

      true ->
        with :ok <- enabled(),
             {:ok, guild_id} <- guild(channel_id),
             :ok <- authorize(guild_id, user.id, channel_id),
             ns = Public.namespace(guild_id),
             {:ok, up} <- Files.upload(user.id, ns, size),
             {:ok, presence} <- Public.presence(ns, hashes, up.passport) do
          limit = if presence == "", do: 0, else: min(max, 2_097_152)
          {:ok, Map.merge(up, %{presence: presence, batch_limit: limit})}
        end
    end
  end

  @doc """
  Опубликовать версию релиза: `attrs` — `name`, `version`, `notes`, `files` (`path`, `blake3`).
  `{:ok, %{message, pts}}`.
  """
  @spec publish(Kitsulan.Identity.User.t(), non_neg_integer(), map()) ::
          {:ok, map()} | {:error, Error.t()}
  def publish(user, channel_id, attrs) do
    with :ok <- enabled(),
         {:ok, guild_id} <- guild(channel_id),
         :ok <- authorize(guild_id, user.id, channel_id),
         {:ok, attrs} <- Manifest.check(attrs) do
      exclusive(guild_id, attrs.name, fn ->
        namespace = Public.namespace(guild_id)

        with :ok <- same_channel(guild_id, attrs.name, channel_id),
             :ok <- Public.open(namespace),
             {:ok, files} <- stat_files(guild_id, namespace, attrs.files) do
          hold(user, guild_id, channel_id, namespace, attrs, files)
        end
      end)
    end
  end

  # Уже первая ссылка открывает объект по хешу. Квоту проверяем до всех ref,
  # включая манифест. Сам PUT без ссылок не делает его доступным.
  defp hold(user, guild_id, channel_id, namespace, attrs, files) do
    sizes = files |> Enum.map(fn {_path, hash, size} -> {hash, size} end) |> Enum.uniq()

    manifest_json = Manifest.encode(attrs, files)

    with {:ok, manifest_hex} <- Public.put(namespace, manifest_json),
         manifest = Base.decode16!(manifest_hex, case: :lower),
         held = Enum.uniq_by([{manifest, byte_size(manifest_json)} | sizes], &elem(&1, 0)),
         :ok <- Holds.check_release(guild_id, held),
         :ok <- reference(namespace, held) do
      previous = previous_pins(guild_id, attrs.name)
      current = MapSet.new(held, &elem(&1, 0))
      added = MapSet.difference(current, previous)
      removed = MapSet.difference(previous, current)

      case pin(namespace, Enum.filter(held, fn {hash, _} -> hash in added end)) do
        :ok ->
          release = %{
            "name" => attrs.name,
            "version" => attrs.version,
            "notes" => attrs.notes,
            "manifest" => manifest_hex,
            "file_count" => length(files),
            "size" => files |> Enum.map(&elem(&1, 2)) |> Enum.sum(),
            "namespace" => namespace,
            "superseded" => false,
            "withdrawn" => false
          }

          announce(user, guild_id, channel_id, namespace, release, held, added, removed)

        {:error, error, pinned} ->
          undo(namespace, held, pinned)
          {:error, error}
      end
    end
  end

  # Номер, указатель и запись. Узел уже держит файлы. Указатель принят, а записать версию не вышло
  # (права сняли за это время) — узлу снова называется прежняя версия, а без неё релиз снят: иначе
  # указатель вёл бы к манифесту, который уйдёт с узла.
  defp announce(user, guild_id, channel_id, namespace, release, held, added, removed) do
    seq = next_seq!(guild_id, release["name"], channel_id)
    release = Map.put(release, "seq", seq)

    pointer =
      Public.sign_pointer(%{
        "namespace" => namespace,
        "name" => release["name"],
        "seq" => seq,
        "manifest" => release["manifest"],
        "withdrawn" => false,
        "iat" => System.system_time(:second)
      })

    with {:pointer, :ok} <- {:pointer, Public.put_pointer(pointer)},
         {:ok, result} <-
           Server.run(
             guild_id,
             {Commands, :publish_release, [user.id, channel_id, release, held]}
           ) do
      unpin_previous(namespace, removed)
      {:ok, result}
    else
      {:pointer, {:error, error}} ->
        undo(namespace, held, added)
        {:error, error}

      {:error, error} ->
        restore_pointer(guild_id, namespace, release["name"], channel_id)
        undo(namespace, held, added)
        {:error, error}
    end
  end

  # Указатель на последнюю записанную версию — или отзывающий, если записанной нет.
  defp restore_pointer(guild_id, namespace, name, channel_id) do
    manifest =
      Repo.one(
        from r in "releases",
          where: r.guild_id == ^guild_id and r.name == ^name,
          select: r.manifest
      )

    pointer =
      Public.sign_pointer(%{
        "namespace" => namespace,
        "name" => name,
        "seq" => next_seq!(guild_id, name, channel_id),
        "manifest" => manifest && Base.encode16(manifest, case: :lower),
        "withdrawn" => is_nil(manifest),
        "iat" => System.system_time(:second)
      })

    with {:error, error} <- Public.put_pointer(pointer) do
      Logger.warning("релиз: прежний указатель не вернулся на узел: #{inspect(error)}")
    end
  end

  @doc """
  Снять релиз `name` с публикации: отзывающий указатель на узел, затем отметки в сообщениях и снятие
  ссылок на файлы всех версий. Снятый — `{:ok, 0}`.
  """
  @spec withdraw(Kitsulan.Identity.User.t(), non_neg_integer(), String.t()) ::
          {:ok, non_neg_integer()} | {:error, Error.t()}
  def withdraw(user, channel_id, name) do
    with {:ok, guild_id} <- guild(channel_id),
         :ok <- authorize(guild_id, user.id, channel_id) do
      withdraw_in(guild_id, String.trim(name), channel_id)
    end
  end

  @doc "Снять релиз сообщества с публикации — администратор инстанса (панель)."
  @spec withdraw_by_admin(non_neg_integer(), String.t()) ::
          {:ok, non_neg_integer()} | {:error, Error.t()}
  def withdraw_by_admin(guild_id, name), do: withdraw_in(guild_id, name, nil)

  # Общий закреп переходит новой версии. Снятие и публикация того же релиза
  # не должны одновременно распоряжаться закрепами предыдущей версии.
  defp exclusive(guild_id, name, fun) do
    case :global.trans({{__MODULE__, guild_id, name}, self()}, fun, [node() | Node.list()], 0) do
      :aborted -> {:error, Error.new(:conflict, "релиз уже изменяется", reason: :version_changed)}
      result -> result
    end
  end

  defp withdraw_in(guild_id, name, channel_id) do
    exclusive(guild_id, name, fn -> withdraw_locked(guild_id, name, channel_id) end)
  end

  defp withdraw_locked(guild_id, name, channel_id) do
    case Repo.one(
           from r in "releases",
             where: r.guild_id == ^guild_id and r.name == ^name,
             select: %{channel_id: r.channel_id, withdrawn_at: r.withdrawn_at}
         ) do
      nil ->
        {:error, Error.new(:not_found, "релиза нет")}

      %{channel_id: release_channel} when channel_id not in [nil, release_channel] ->
        {:error, Error.new(:not_found, "релиза нет")}

      %{withdrawn_at: at} when not is_nil(at) ->
        {:ok, 0}

      %{channel_id: release_channel} ->
        namespace = Public.namespace(guild_id)
        seq = next_seq!(guild_id, name, release_channel)

        pointer =
          Public.sign_pointer(%{
            "namespace" => namespace,
            "name" => name,
            "seq" => seq,
            "manifest" => nil,
            "withdrawn" => true,
            "iat" => System.system_time(:second)
          })

        with :ok <- Public.put_pointer(pointer) do
          Server.run(guild_id, {Commands, :withdraw_release, [release_channel, name]})
        end
    end
  end

  @max_mirrors 15
  @max_mirror_url 512

  @doc """
  Зеркала сообщества (В3) — тому, кто видит канал: узел инстанса (адрес API) и зеркала по порядку.
  """
  @spec sources(Kitsulan.Identity.User.t(), non_neg_integer()) ::
          {:ok, %{instance: String.t(), mirrors: [String.t()]}} | {:error, Error.t()}
  def sources(user, channel_id) do
    with {:ok, guild_id} <- guild(channel_id),
         :ok <- Messages.authorize(guild_id, user.id, channel_id, [:view_channel]) do
      {:ok, %{instance: Files.url() || "", mirrors: mirrors(guild_id)}}
    end
  end

  @doc """
  Заменить зеркала сообщества: право публиковать в канале «Релизы», публичные файлы включены. Ядро
  подписывает список источников — узел инстанса первым — и отдаёт его узлу.
  """
  @spec set_sources(Kitsulan.Identity.User.t(), non_neg_integer(), [String.t()]) ::
          {:ok, [String.t()]} | {:error, Error.t()}
  def set_sources(user, channel_id, mirrors) do
    mirrors = Enum.map(mirrors, &String.trim/1)

    with :ok <- enabled(),
         {:ok, guild_id} <- guild(channel_id),
         :ok <- authorize(guild_id, user.id, channel_id),
         {:ok, instance} <- instance_files(),
         :ok <- check_mirrors(mirrors, instance) do
      namespace = Public.namespace(guild_id)
      now = DateTime.utc_now()

      {1, [%{seq: seq}]} =
        Repo.insert_all(
          "release_sources",
          [%{guild_id: guild_id, mirrors: mirrors, seq: 1, inserted_at: now, updated_at: now}],
          on_conflict: [inc: [seq: 1], set: [mirrors: mirrors, updated_at: now]],
          conflict_target: [:guild_id],
          returning: [:seq]
        )

      token =
        Public.sign_sources(%{
          "namespace" => namespace,
          "sources" => [instance | mirrors],
          "seq" => seq,
          "iat" => System.system_time(:second)
        })

      with :ok <- Public.open(namespace),
           :ok <- Public.put_sources(token),
           do: {:ok, mirrors}
    end
  end

  defp mirrors(guild_id) do
    Repo.one(from s in "release_sources", where: s.guild_id == ^guild_id, select: s.mirrors) || []
  end

  defp instance_files do
    case Files.url() do
      nil ->
        {:error,
         Error.new(:failed_precondition, "вложений на инстансе нет",
           reason: :attachments_disabled
         )}

      url ->
        {:ok, url}
    end
  end

  # Адрес узла — как в `kitsunebi-core`: http(s), хост, без запроса, фрагмента, пробелов и `/` в конце.
  defp check_mirrors(mirrors, instance) do
    cond do
      length(mirrors) > @max_mirrors ->
        {:error, Error.invalid("mirrors", "не больше #{@max_mirrors} зеркал")}

      bad = Enum.find(mirrors, &(not mirror?(&1))) ->
        {:error,
         Error.invalid("mirrors", "«#{bad}» — не адрес узла: http(s)://хост, без «/» в конце")}

      length(Enum.uniq(mirrors)) != length(mirrors) ->
        {:error, Error.invalid("mirrors", "зеркала повторяются")}

      instance in mirrors ->
        {:error, Error.invalid("mirrors", "узел самого сервера — источник и так")}

      true ->
        :ok
    end
  end

  defp mirror?(url) do
    byte_size(url) <= @max_mirror_url and url =~ ~r{\Ahttps?://[^/\s?#]+[^\s?#]*\z} and
      not String.ends_with?(url, "/") and not String.match?(url, ~r/[[:cntrl:]]/u)
  end

  @doc """
  Релизы для панели администратора: сообщество, название, номер, снят ли, сколько файлов и байтов
  держат все его версии.
  """
  @spec list() :: [map()]
  def list do
    Repo.all(
      from r in "releases",
        left_join: f in "release_files",
        on: f.guild_id == r.guild_id and f.name == r.name,
        group_by: [r.guild_id, r.name, r.seq, r.withdrawn_at, r.updated_at],
        order_by: [desc: r.updated_at],
        select: %{
          guild_id: r.guild_id,
          name: r.name,
          seq: r.seq,
          withdrawn: not is_nil(r.withdrawn_at),
          updated_at: r.updated_at,
          files: count(f.blake3),
          bytes: type(coalesce(sum(f.size), 0), :integer)
        }
    )
  end

  # --- Для процесса сообщества (`Kitsulan.Messages.Commands`) ---

  @doc """
  Учёт опубликованной версии — в транзакции записи сообщения: файлы версии и последняя версия
  релиза. Сообщение прежней последней версии — его сменяет новая; `nil` — версия первая.
  """
  @spec record_version!(non_neg_integer(), non_neg_integer(), map(), [{binary(), integer()}]) ::
          non_neg_integer() | nil
  def record_version!(guild_id, channel_id, message, files) do
    name = message.release["name"]
    seq = message.release["seq"]
    now = DateTime.utc_now()

    previous =
      Repo.one(
        from r in "releases",
          where: r.guild_id == ^guild_id and r.name == ^name,
          select: r.message_id
      )

    Repo.insert_all(
      "release_files",
      for {hash, size} <- files do
        %{guild_id: guild_id, name: name, seq: seq, blake3: hash, size: size}
      end,
      on_conflict: :nothing
    )

    Repo.update_all(
      from(r in "releases", where: r.guild_id == ^guild_id and r.name == ^name),
      set: [
        channel_id: channel_id,
        manifest: Base.decode16!(message.release["manifest"], case: :lower),
        message_id: message.id,
        withdrawn_at: nil,
        updated_at: now
      ]
    )

    previous
  end

  @doc """
  Релиз снят — в транзакции отметки сообщений: ссылки на файлы всех версий — в очередь снятия
  (последняя версия ещё закреплена — и закреп), учёт файлов — прочь.
  """
  @spec forget_files!(non_neg_integer(), String.t()) :: :ok
  def forget_files!(guild_id, name) do
    namespace = Public.namespace(guild_id)

    latest =
      Repo.one(
        from f in "release_files",
          where: f.guild_id == ^guild_id and f.name == ^name,
          select: max(f.seq)
      )

    rows =
      Repo.all(
        from f in "release_files",
          where: f.guild_id == ^guild_id and f.name == ^name,
          select: {f.seq, f.blake3}
      )

    Files.release!(
      for {seq, hash} <- rows do
        %{
          "ns" => namespace,
          "blake3" => Base.encode16(hash, case: :lower),
          "pinned" => seq == latest
        }
      end
    )

    Repo.delete_all(from f in "release_files", where: f.guild_id == ^guild_id and f.name == ^name)

    Repo.update_all(
      from(r in "releases", where: r.guild_id == ^guild_id and r.name == ^name),
      set: [manifest: nil, withdrawn_at: DateTime.utc_now(), updated_at: DateTime.utc_now()]
    )

    :ok
  end

  # --- Внутреннее ---

  defp enabled do
    if Instance.settings().public_files,
      do: :ok,
      else:
        {:error,
         Error.new(:failed_precondition, "публичные файлы на сервере выключены",
           reason: :public_files_disabled
         )}
  end

  defp guild(channel_id) do
    case Messages.route(channel_id) do
      {:ok, 0} -> {:error, Error.invalid("channel_id", "публикуют только в канале «Релизы»")}
      other -> other
    end
  end

  defp authorize(guild_id, actor, channel_id) do
    Server.run(guild_id, {__MODULE__, :authorize_command, [actor, channel_id]})
    |> case do
      {:ok, :ok} -> :ok
      error -> error
    end
  end

  @doc false
  # Команда процесса сообщества (`Kitsulan.Command`): можно ли публиковать в канале.
  def authorize_command(state, actor, channel_id) do
    with :ok <- Commands.releases_channel(state, actor, channel_id), do: {:ok, :ok, state, []}
  end

  # Релиз живёт в одном канале: одноимённый в другом канале сообщества — отказ.
  defp same_channel(guild_id, name, channel_id) do
    case Repo.one(
           from r in "releases",
             where: r.guild_id == ^guild_id and r.name == ^name,
             select: r.channel_id
         ) do
      nil -> :ok
      ^channel_id -> :ok
      _other -> {:error, Error.invalid("name", "релиз с таким названием есть в другом канале")}
    end
  end

  # Размер по BLAKE3 неизменен. Уже учтённые файлы заново не опрашиваем.
  defp stat_files(guild_id, namespace, files) do
    hashes = files |> Enum.map(& &1.blake3) |> Enum.uniq()

    known =
      Repo.all(
        from f in "release_files",
          where: f.guild_id == ^guild_id and f.blake3 in ^hashes,
          distinct: true,
          select: {f.blake3, f.size}
      )
      |> Map.new()

    missing = Enum.reject(hashes, &Map.has_key?(known, &1))

    case grouped(missing, &Public.object_size(namespace, &1)) do
      {:ok, fresh} ->
        sizes = Map.merge(known, fresh)
        {:ok, for(file <- files, do: {file.path, file.blake3, Map.fetch!(sizes, file.blake3)})}

      {:error, error, _} ->
        {:error, error}
    end
  end

  defp reference(namespace, held) do
    case grouped(Enum.map(held, &elem(&1, 0)), &Files.reference(namespace, &1)) do
      {:ok, replies} ->
        if Enum.all?(held, fn {hash, size} -> replies[hash]["size"] == size end) do
          :ok
        else
          undo(namespace, held, [])

          {:error,
           Error.new(:unavailable, "размер файла не совпал", reason: :storage_unavailable)}
        end

      {:error, error, replies} ->
        undo(namespace, replies, [])
        {:error, error}
    end
  end

  defp pin(namespace, held) do
    hashes = Enum.map(held, &elem(&1, 0))

    case grouped(hashes, &Files.hold(namespace, &1, %{pin: true})) do
      {:ok, _} -> :ok
      {:error, error, pinned} -> {:error, error, Map.keys(pinned)}
    end
  end

  # ref и hold меняют счётчики. При отказе дожидаемся всей группы для отката,
  # следующую не начинаем. Таймаут HTTP задаёт Files, задачу посреди записи не прерываем.
  @parallelism 4
  defp grouped(hashes, operation) do
    hashes
    |> Enum.chunk_every(@parallelism)
    |> Enum.reduce_while({:ok, %{}}, fn group, {:ok, done} ->
      {done, failure} =
        group
        |> run_group(operation)
        |> Enum.reduce({done, nil}, fn
          {hash, {:ok, value}}, {acc, error} -> {Map.put(acc, hash, value), error}
          {_, {:error, reason}}, {acc, error} -> {acc, error || reason}
        end)

      if failure, do: {:halt, {:error, failure, done}}, else: {:cont, {:ok, done}}
    end)
  end

  defp run_group([hash], operation), do: [{hash, operation.(hash)}]

  defp run_group(group, operation) do
    group
    |> Task.async_stream(operation,
      max_concurrency: @parallelism,
      timeout: :infinity,
      ordered: true
    )
    |> Enum.zip_with(group, fn {:ok, result}, hash -> {hash, result} end)
  end

  # Снять ссылки (и закрепы `pinned`) через очередь: узел может быть недоступен прямо сейчас.
  defp undo(namespace, held, pinned) do
    pinned = MapSet.new(pinned)

    Files.release!(
      for {hash, _} <- held do
        %{
          "ns" => namespace,
          "blake3" => Base.encode16(hash, case: :lower),
          "pinned" => hash in pinned
        }
      end
    )
  end

  # Номер указателя растёт с каждой версией и снятием; гонку двух публикаций решает узел — меньший
  # номер он не примет.
  defp next_seq!(guild_id, name, channel_id) do
    now = DateTime.utc_now()

    {1, [%{seq: seq}]} =
      Repo.insert_all(
        "releases",
        [
          %{
            guild_id: guild_id,
            name: name,
            channel_id: channel_id,
            seq: 1,
            inserted_at: now,
            updated_at: now
          }
        ],
        on_conflict: [inc: [seq: 1], set: [updated_at: now]],
        conflict_target: [:guild_id, :name],
        returning: [:seq]
      )

    seq
  end

  # Номер в releases растёт и при неудачных попытках. Закрепы принадлежат
  # последней записанной версии из release_files.
  defp previous_pins(guild_id, name) do
    versions = from f in "release_files", where: f.guild_id == ^guild_id and f.name == ^name
    latest = from f in versions, select: max(f.seq)

    Repo.all(from f in versions, where: f.seq == subquery(latest), select: f.blake3)
    |> MapSet.new()
  end

  defp unpin_previous(namespace, removed) do
    removed
    |> Enum.chunk_every(@parallelism)
    |> Enum.each(fn group ->
      for {_, {:error, error}} <- run_group(group, &Files.hold(namespace, &1, %{pin: false})) do
        Logger.warning("релиз: закреп прежней версии не снят: #{inspect(error)}")
      end
    end)
  end
end
