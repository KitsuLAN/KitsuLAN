defmodule Kitsulan.Identity.Handoff do
  @moduledoc """
  Вход с другого устройства (Ш5.5, Р29), как в Telegram.

  1. Новое устройство просит вход (`start/2`): код из 12 знаков и секрет опроса, срок 5 минут. Код
     показывает человеку и кладёт в QR.
  2. Устройство с сессией получает код — сканом QR или вводом — и смотрит, кто просит (`view/2`):
     имя и клиент со слов нового устройства, адрес — каким его видит ядро. Сведения по одному коду —
     не больше трёх раз.
  3. Тот же человек подтверждает (`approve/3`) или отклоняет (`deny/2`); без сведений — нельзя.
  4. Новое устройство опрашивает (`poll/2`) с секретом. Подтверждено — опрос создаёт сессию: один раз,
     строка просьбы гаснет в той же транзакции. Токен в базе не лежит, подсмотренный код без секрета
     входа не даёт.

  Подтверждение гаснет, если до опроса подтвердившее устройство отозвали или учётную запись отключили.
  Вход — запись в журнал инстанса и событие `NewLogin` остальным сессиям человека.
  """

  import Ecto.Query

  alias Kitsulan.{Audit, Error, Identity, Repo, Secret}
  alias Kitsulan.Identity.{Device, LoginHandoff, User}

  @ttl_s 300
  @max_lookups 3
  # Как у клиента Fluxer (`DesktopHandoffCode`): без похожих знаков, 12 знаков — ~59 бит.
  @alphabet "ABCDEFGHJKMNPQRSTUVWXYZ23456789"
  @code_length 12

  @typedoc "Что видит новое устройство."
  @type started :: %{code: String.t(), poll_secret: String.t(), expires_at: DateTime.t()}

  @typedoc "Итог опроса."
  @type poll ::
          :pending
          | :denied
          | :expired
          | {:approved, %{user: User.t(), session: Identity.session()}}

  @doc "Новое устройство просит вход."
  @spec start(Identity.device_attrs(), String.t()) :: started()
  def start(device, remote_ip) do
    code = new_code()
    poll_secret = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
    now = DateTime.utc_now()
    expires_at = DateTime.add(now, @ttl_s, :second)

    Repo.insert!(%LoginHandoff{
      code_hash: Secret.hash(code),
      poll_secret_hash: Secret.hash(poll_secret),
      device_name: String.slice(device.name, 0, 64),
      client_kind: device.client_kind,
      client_version: String.slice(device.client_version, 0, 32),
      remote_ip: remote_ip,
      expires_at: expires_at,
      inserted_at: now
    })

    %{code: code, poll_secret: poll_secret, expires_at: expires_at}
  end

  @doc """
  Опрос нового устройства. Неверный секрет — `:expired`, как и неизвестный код: по ответу не узнать,
  есть ли такой код.
  """
  @spec poll(String.t(), String.t()) :: poll()
  def poll(code, poll_secret) do
    with {:ok, hash} <- code_hash(code),
         %LoginHandoff{} = row <- live(hash),
         true <- Plug.Crypto.secure_compare(row.poll_secret_hash, Secret.hash(poll_secret)) do
      case row.state do
        :pending -> :pending
        :denied -> :denied
        :approved -> redeem(row)
      end
    else
      _ -> :expired
    end
  end

  @doc "Новое устройство передумало: просьба гаснет. Неверный секрет или кода нет — тоже `:ok`."
  @spec cancel(String.t(), String.t()) :: :ok
  def cancel(code, poll_secret) do
    with {:ok, hash} <- code_hash(code) do
      Repo.delete_all(
        from h in LoginHandoff,
          where: h.code_hash == ^hash and h.poll_secret_hash == ^Secret.hash(poll_secret)
      )
    end

    :ok
  end

  @doc """
  Кто просит вход — человеку с сессией; после этого подтвердить или отклонить может только он. Нет
  кода, срок вышел, уже решено или сведения смотрели трижды — NOT_FOUND.
  """
  @spec view(User.t(), String.t()) :: {:ok, LoginHandoff.t()} | {:error, Error.t()}
  def view(%User{id: user_id}, code) do
    with {:ok, hash} <- code_hash(code),
         {1, [row]} <-
           Repo.update_all(
             from(h in LoginHandoff,
               where:
                 h.code_hash == ^hash and h.state == :pending and
                   h.expires_at > ^DateTime.utc_now() and
                   h.lookups < @max_lookups,
               select: h
             ),
             set: [viewer_id: user_id],
             inc: [lookups: 1]
           ) do
      {:ok, row}
    else
      _ -> {:error, not_found()}
    end
  end

  @doc "Подтвердить вход: тот, кто смотрел сведения последним, со своего устройства."
  @spec approve(User.t(), Device.t(), String.t()) :: :ok | {:error, Error.t()}
  def approve(%User{id: user_id}, %Device{id: device_id}, code) do
    decide(user_id, code, state: :approved, approver_id: user_id, approver_device_id: device_id)
  end

  @doc "Отклонить вход: новое устройство увидит отказ."
  @spec deny(User.t(), String.t()) :: :ok | {:error, Error.t()}
  def deny(%User{id: user_id}, code), do: decide(user_id, code, state: :denied)

  @doc "Просроченные просьбы — уборка (`Kitsulan.Janitor`). Сколько удалено."
  @spec sweep() :: non_neg_integer()
  def sweep do
    {count, _} =
      Repo.delete_all(from h in LoginHandoff, where: h.expires_at < ^DateTime.utc_now())

    count
  end

  # --- Внутреннее ---

  defp decide(user_id, code, changes) do
    with {:ok, hash} <- code_hash(code) do
      Repo.transaction(fn ->
        case Repo.update_all(
               from(h in LoginHandoff,
                 where:
                   h.code_hash == ^hash and h.state == :pending and
                     h.expires_at > ^DateTime.utc_now() and h.viewer_id == ^user_id,
                 select: h
               ),
               set: changes
             ) do
          {1, [row]} -> audit(row)
          _ -> Repo.rollback(not_found())
        end
      end)
      |> case do
        {:ok, _} -> :ok
        {:error, %Error{}} = error -> error
      end
    else
      :error -> {:error, not_found()}
    end
  end

  defp audit(%LoginHandoff{state: :approved} = row) do
    Audit.instance!({:rpc, row.approver_id}, %{
      kind: "user.login_handoff",
      target_kind: "user",
      target_id: row.approver_id,
      reason: device_label(row)
    })
  end

  defp audit(_row), do: :ok

  # Подтверждённое — в сессию: строка гаснет в той же транзакции, второй опрос сессии не получит.
  defp redeem(row) do
    Repo.transaction(fn ->
      with {1, _} <-
             Repo.delete_all(
               from h in LoginHandoff,
                 where: h.code_hash == ^row.code_hash and h.state == :approved
             ),
           %User{deactivated_at: nil} = user <- Repo.get(User, row.approver_id),
           true <- approver_device_alive?(row.approver_device_id) do
        device = %{
          name: row.device_name,
          client_kind: row.client_kind,
          client_version: row.client_version
        }

        %{user: user, session: Identity.create_session(Repo, user.id, device)}
      else
        # Строка уже удалена — сессию забрал другой опрос; иначе подтверждение погасло, строку не
        # возвращаем.
        _ -> :expired
      end
    end)
    |> case do
      {:ok, :expired} ->
        :expired

      {:ok, approved} ->
        announce(approved, row)
        {:approved, approved}
    end
  end

  defp approver_device_alive?(device_id),
    do: Repo.exists?(from d in Device, where: d.id == ^device_id and is_nil(d.revoked_at))

  # Остальные сессии человека узнают о входе (событие `NewLogin`).
  defp announce(%{user: user, session: %{device: device}}, row) do
    Phoenix.PubSub.broadcast(
      Kitsulan.PubSub,
      "user:#{user.id}",
      {:new_login,
       %{device: device, remote_ip: row.remote_ip, approved_by: row.approver_device_id}}
    )
  end

  defp live(hash) do
    Repo.one(
      from h in LoginHandoff, where: h.code_hash == ^hash and h.expires_at > ^DateTime.utc_now()
    )
  end

  defp device_label(%LoginHandoff{device_name: "", remote_ip: ip}), do: ip
  defp device_label(%LoginHandoff{device_name: name, remote_ip: ip}), do: "#{name}, #{ip}"

  # Код с разделителями и в любом регистре → хеш канонического вида; чужие знаки — `:error`.
  defp code_hash(code) do
    normalized = code |> String.upcase() |> String.replace(~r/[^A-Z0-9]/u, "")

    if String.length(normalized) == @code_length and
         String.graphemes(normalized) |> Enum.all?(&String.contains?(@alphabet, &1)),
       do: {:ok, Secret.hash(normalized)},
       else: :error
  end

  # Равномерно по алфавиту: байты от 248 (8 × 31) отбрасываются.
  defp new_code(acc \\ [])
  defp new_code(acc) when length(acc) == @code_length, do: Enum.join(acc)

  defp new_code(acc) do
    <<byte>> = :crypto.strong_rand_bytes(1)

    if byte < 248,
      do: new_code([String.at(@alphabet, rem(byte, 31)) | acc]),
      else: new_code(acc)
  end

  defp not_found, do: Error.new(:not_found, "Код не найден или срок вышел — попросите новый")
end
