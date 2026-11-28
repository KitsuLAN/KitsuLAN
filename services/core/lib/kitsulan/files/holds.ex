defmodule Kitsulan.Files.Holds do
  @moduledoc """
  Сроки и закрепы больших файлов на узле Kitsunebi и квоты на них (Ш6г, Р227–Р231).

  - Большой файл (`InstanceLimits.large_attachment_bytes`, Р219) при отправке получает срок — узел
    держит его копию наверняка до `KITSULAN_LARGE_HOLD_DAYS` дней (7); после срока узел отпускает
    копию сам, когда файл раздают или нужно место (`Kitsunebi.Retention`).
  - Закреп (Р229) — копия держится всегда, вне квот. Файлы администратора инстанса закреплены сами
    (`KITSULAN_PIN_ADMIN_FILES`, включено); любое вложение закрепляет и открепляет он же.
  - Квоты (Р228, Р231) — сколько файлов на сроке узел держит за человека
    (`KITSULAN_LARGE_QUOTA_USER_BYTES`, 8 ГиБ) и за сообщество (`KITSULAN_LARGE_QUOTA_GUILD_BYTES`,
    32 ГиБ). Тот же файл, отправленный снова, — тот же объём. Файлы после срока и закреплённые не
    в счёт: узел не обязан их держать или держит по решению администратора.

  Строка `held_files` — большое вложение сообщения: пишется с сообщением, уходит с ним.
  """

  import Ecto.Query

  alias Kitsulan.{Error, Identity, Instance, Repo}
  alias Kitsulan.Messages.Message

  @gib 1024 * 1024 * 1024
  @defaults %{
    large_hold_days: 7,
    large_quota_user_bytes: 8 * @gib,
    large_quota_guild_bytes: 32 * @gib,
    pin_admin_files: true
  }

  defp setting(key), do: Application.get_env(:kitsulan, key, @defaults[key])

  @doc "Как держать большие файлы, которые прикрепляет `user`: закреп или срок от `now`."
  @spec policy(Identity.User.t(), integer()) :: Kitsulan.Files.hold()
  def policy(user, now \\ System.system_time(:second)) do
    keep =
      if setting(:pin_admin_files) and Identity.admin?(user),
        do: :pin,
        else: {:until, now + setting(:large_hold_days) * 86_400}

    %{large: Instance.limits().large_attachment_bytes, keep: keep}
  end

  @doc """
  Влезет ли ещё `files` — `[{неймспейс, blake3, байты}]` — в квоты человека и сообщества (`guild_id`
  0 — личный канал: квоты сообщества нет). Файл, который узел уже держит за них, места не занимает.
  `:ok` или `LIMIT_EXCEEDED` — сколько занято и когда начнёт освобождаться.
  """
  @spec check(Identity.User.t(), non_neg_integer(), [{String.t(), binary(), non_neg_integer()}]) ::
          :ok | {:error, Error.t()}
  def check(user, guild_id, files) do
    if policy(user).keep == :pin do
      :ok
    else
      now = NaiveDateTime.utc_now()

      with :ok <- fits(held(where: [user_id: user.id], now: now), files, :user, "ваши файлы"),
           do:
             if(guild_id == 0,
               do: :ok,
               else:
                 fits(
                   held(where: [guild_id: guild_id], now: now),
                   files,
                   :guild,
                   "файлы сообщества"
                 )
             )
    end
  end

  # Сколько уже занято — по файлу один раз, с последним сроком.
  defp held(where: filter, now: now) do
    from(h in "held_files",
      where: ^filter,
      where: h.until > ^now and not h.pinned,
      select: {h.namespace, h.blake3, h.size, h.until}
    )
    |> Repo.all()
    |> Enum.group_by(fn {ns, hash, _, _} -> {ns, hash} end)
    |> Map.new(fn {key, rows} ->
      {key, {rows |> hd() |> elem(2), rows |> Enum.map(&elem(&1, 3)) |> Enum.max(NaiveDateTime)}}
    end)
  end

  defp fits(held, files, kind, whose) do
    quota = setting(if kind == :user, do: :large_quota_user_bytes, else: :large_quota_guild_bytes)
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
        case held |> Map.values() |> Enum.map(&elem(&1, 1)) do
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
          pinned: file["pinned"] == true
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

  @doc "Срок, который получает откреплённый файл без своего срока: как при отправке сейчас."
  @spec fresh_until() :: integer()
  def fresh_until, do: System.system_time(:second) + setting(:large_hold_days) * 86_400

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
