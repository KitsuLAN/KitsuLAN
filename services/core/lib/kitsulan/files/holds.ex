defmodule Kitsulan.Files.Holds do
  @moduledoc """
  Сроки и закрепы больших файлов на узле Kitsunebi и квоты на них (Ш6г, Р227–Р231).

  - Большой файл (`InstanceLimits.large_attachment_bytes`, Р219) при отправке получает срок или
    закреп по правилу размещения (Ш6е, `Kitsulan.Files.Placement`); после срока узел отпускает копию
    сам, когда файл раздают или нужно место (`Kitsunebi.Retention`).
  - Закреп (Р229) — копия держится всегда, вне квот. Любое вложение закрепляет и открепляет
    администратор сервера.
  - Квоты (Р228, Р231) — сколько файлов на сроке узел держит за человека (8 ГиБ) и за сообщество
    (32 ГиБ); их меняет администратор — настройки инстанса (Р299). Тот же файл, отправленный снова, — тот же объём. Файлы после срока, закреплённые и
    «вне квоты» по правилу не в счёт: узел не обязан их держать или держит по решению
    администратора.

  Строка `held_files` — большое вложение сообщения: пишется с сообщением, уходит с ним.
  """

  import Ecto.Query

  alias Kitsulan.{Error, Identity, Repo}
  alias Kitsulan.Messages.Message

  @gib 1024 * 1024 * 1024

  @doc "Квоты больших файлов: на человека и на сообщество, байты (настройки инстанса)."
  @spec quotas() :: %{user: pos_integer(), guild: pos_integer()}
  def quotas do
    settings = Kitsulan.Instance.settings()
    %{user: settings.large_quota_user_bytes, guild: settings.large_quota_guild_bytes}
  end

  @doc """
  Кто занял больше всех квоты больших файлов (для панели администратора, Р299): `[{id, байты}]` людей
  (`:user`) или сообществ (`:guild`), больше первыми. Считается, как в `check/3`: файл — один раз,
  закреплённые, после срока и вне квоты — не в счёт; у сообществ — и файлы их релизов (Р307).
  """
  @spec top(:user | :guild, pos_integer()) :: [{non_neg_integer(), non_neg_integer()}]
  def top(kind, limit) do
    owner = if kind == :user, do: :user_id, else: :guild_id
    now = NaiveDateTime.utc_now()

    held =
      from h in "held_files",
        where: h.until > ^now and not h.pinned and not h.outside_quota,
        where: not is_nil(field(h, ^owner)),
        select: %{owner: field(h, ^owner), namespace: h.namespace, blake3: h.blake3, size: h.size}

    # Файлы релизов (Р307) — в квоте сообщества, как в `check_release/2`; `union` — каждый файл один раз.
    files =
      if kind == :guild do
        released =
          from f in "release_files",
            select: %{
              owner: f.guild_id,
              namespace: fragment("'kitsulan:public:' || ?::text", f.guild_id),
              blake3: f.blake3,
              size: f.size
            }

        union(held, ^released)
      else
        distinct(held, true)
      end

    Repo.all(
      from f in subquery(files),
        group_by: f.owner,
        order_by: [desc: sum(f.size)],
        limit: ^limit,
        select: {f.owner, type(sum(f.size), :integer)}
    )
  end

  @doc """
  Влезет ли ещё `files` — `[{неймспейс, blake3, байты}]` — в квоты человека и сообщества (`guild_id`
  0 — личный канал: квоты сообщества нет). Файл, который узел уже держит за них, места не занимает;
  файлы вне квоты (закреп, правило) сюда не передаются. `:ok` или `LIMIT_EXCEEDED` — сколько занято
  и когда начнёт освобождаться.
  """
  @spec check(Identity.User.t(), non_neg_integer(), [{String.t(), binary(), non_neg_integer()}]) ::
          :ok | {:error, Error.t()}
  def check(_user, _guild_id, []), do: :ok

  def check(user, guild_id, files) do
    now = NaiveDateTime.utc_now()
    quotas = quotas()

    with :ok <- fits(held(where: [user_id: user.id], now: now), files, quotas.user, "ваши файлы"),
         do:
           if(guild_id == 0,
             do: :ok,
             else:
               fits(
                 guild_held(guild_id, now),
                 files,
                 quotas.guild,
                 "файлы сообщества"
               )
           )
  end

  @doc """
  Влезет ли версия релиза (Р307) в квоту сообщества — `[{blake3, байты}]`: публичные файлы релизов в
  одной квоте с большими вложениями на сроке. Файл, который сообщество уже держит, места не занимает.
  """
  @spec check_release(non_neg_integer(), [{binary(), non_neg_integer()}]) ::
          :ok | {:error, Error.t()}
  def check_release(guild_id, files) do
    namespace = Kitsulan.Files.Public.namespace(guild_id)

    fits(
      guild_held(guild_id, NaiveDateTime.utc_now()),
      for({hash, size} <- files, do: {namespace, hash, size}),
      quotas().guild,
      "файлы сообщества"
    )
  end

  # Занятое сообществом: большие вложения на сроке и файлы всех версий его релизов (Р307) — у них
  # срока нет, держит их релиз.
  defp guild_held(guild_id, now) do
    namespace = Kitsulan.Files.Public.namespace(guild_id)

    released =
      from(f in "release_files",
        where: f.guild_id == ^guild_id,
        distinct: true,
        select: {f.blake3, f.size}
      )
      |> Repo.all()
      |> Map.new(fn {hash, size} -> {{namespace, hash}, {size, nil}} end)

    Map.merge(held(where: [guild_id: guild_id], now: now), released)
  end

  # Сколько уже занято — по файлу один раз, с последним сроком.
  defp held(where: filter, now: now) do
    from(h in "held_files",
      where: ^filter,
      where: h.until > ^now and not h.pinned and not h.outside_quota,
      select: {h.namespace, h.blake3, h.size, h.until}
    )
    |> Repo.all()
    |> Enum.group_by(fn {ns, hash, _, _} -> {ns, hash} end)
    |> Map.new(fn {key, rows} ->
      {key, {rows |> hd() |> elem(2), rows |> Enum.map(&elem(&1, 3)) |> Enum.max(NaiveDateTime)}}
    end)
  end

  defp fits(held, files, quota, whose) do
    used = held |> Map.values() |> Enum.map(&elem(&1, 0)) |> Enum.sum()

    adding =
      files
      |> Enum.uniq_by(fn {ns, hash, _} -> {ns, hash} end)
      |> Enum.reject(fn {ns, hash, _} -> Map.has_key?(held, {ns, hash}) end)
      |> Enum.map(&elem(&1, 2))
      |> Enum.sum()

    if adding == 0 or used + adding <= quota do
      :ok
    else
      frees =
        case held |> Map.values() |> Enum.map(&elem(&1, 1)) |> Enum.reject(&is_nil/1) do
          [] ->
            ""

          untils ->
            "; место начнёт освобождаться #{Calendar.strftime(Enum.min(untils, NaiveDateTime), "%d.%m")}"
        end

      {:error,
       Error.new(
         :limit_exceeded,
         "квота больших файлов на сервере: #{whose} — #{amount(used)} из #{amount(quota)}#{frees}"
       )}
    end
  end

  defp amount(bytes) when bytes >= @gib,
    do: (:erlang.float_to_binary(bytes / @gib, decimals: 1) |> String.replace(".", ",")) <> " ГиБ"

  defp amount(bytes), do: "#{div(bytes, 1024 * 1024)} МиБ"

  @doc "Большие вложения сообщения — в учёт, в транзакции отправки; `guild_id` nil — личный канал."
  @spec record!(Message.t(), non_neg_integer() | nil) :: :ok
  def record!(%Message{} = message, guild_id) do
    rows =
      for %{"ns" => ns, "blake3" => hex, "size" => size} = file <- message.attachments,
          file["pinned"] == true or is_integer(file["node_until"]) do
        %{
          user_id: message.author_id,
          guild_id: guild_id,
          channel_id: message.channel_id,
          message_id: message.id,
          namespace: ns,
          blake3: Base.decode16!(hex, case: :lower),
          size: size,
          until: naive(file["node_until"] || 0),
          pinned: file["pinned"] == true,
          outside_quota: file["outside_quota"] == true
        }
      end

    if rows != [], do: Repo.insert_all("held_files", rows)
    :ok
  end

  @doc "Сообщения удалены — их файлы из учёта, в транзакции удаления."
  @spec forget!(non_neg_integer(), [non_neg_integer()]) :: :ok
  def forget!(channel_id, message_ids) do
    Repo.delete_all(
      from h in "held_files", where: h.channel_id == ^channel_id and h.message_id in ^message_ids
    )

    :ok
  end

  @doc "Канал убран целиком (уборка удалённых) — его файлы из учёта."
  @spec forget_channel!(non_neg_integer()) :: :ok
  def forget_channel!(channel_id) do
    Repo.delete_all(from h in "held_files", where: h.channel_id == ^channel_id)
    :ok
  end

  @doc "Вложение `hex` сообщения — большое: у него срок на узле или закреп."
  @spec large?(map()) :: boolean()
  def large?(file), do: file["pinned"] == true or is_integer(file["node_until"])

  @doc "Вложение `hex` сообщения, если оно большое: `{:ok, файл}` или `:not_found`."
  @spec large_file(Message.t(), String.t()) :: {:ok, map()} | :not_found
  def large_file(%Message{} = message, hex) do
    case Enum.find(message.attachments, &(&1["blake3"] == hex and large?(&1))) do
      nil -> :not_found
      file -> {:ok, file}
    end
  end

  @doc """
  Закреп вложения `hex` у писателя канала (Р229): узел уже закрепил или открепил копию; `until` —
  срок откреплённому файлу, у которого своего не было (закреплён при отправке). Вложения нет или
  оно не большое — `:not_found`; уже так — `:unchanged`; иначе — сообщение с новым закрепом и
  `pts`, без отметки правки.
  """
  @spec set_pinned(Message.t(), String.t(), boolean(), integer()) ::
          :not_found | :unchanged | {:changed, Message.t(), pos_integer()}
  def set_pinned(%Message{} = message, hex, pinned, until) do
    with {:ok, file} <- large_file(message, hex) do
      if file["pinned"] == true == pinned do
        :unchanged
      else
        changes = %{"pinned" => pinned, "node_until" => file["node_until"] || until}

        attachments =
          Enum.map(message.attachments, fn
            %{"blake3" => ^hex} = file -> Map.merge(file, changes)
            file -> file
          end)

        {:ok, {updated, pts}} =
          Repo.transaction(fn ->
            Repo.update_all(
              from(h in "held_files",
                where: h.channel_id == ^message.channel_id and h.message_id == ^message.id,
                where: h.blake3 == ^Base.decode16!(hex, case: :lower)
              ),
              set: [pinned: pinned, until: naive(changes["node_until"])]
            )

            Kitsulan.Messages.Store.set_attachments!(message, attachments)
          end)

        {:changed, updated, pts}
      end
    end
  end

  defp naive(unix), do: unix |> DateTime.from_unix!() |> DateTime.to_naive()
end
