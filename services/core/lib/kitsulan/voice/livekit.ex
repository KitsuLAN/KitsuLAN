defmodule Kitsulan.Voice.LiveKit do
  @moduledoc """
  Сервер LiveKit глазами ядра (Ш7, `docs/REVIEW_voice.md` § 5): токены, Server API (Twirp) и
  проверка вебхуков. Готового SDK для Elixir нет — всё по документации и коду `livekit/protocol`.

  - **Токен** — JWT HS256 на секрете API-ключа: `iss` — ключ, `sub` — identity, права — `video`.
    Срок проверяется только при входе; подключённому клиенту LiveKit сам продлевает токен.
  - **Server API** — `POST /twirp/livekit.RoomService/<Метод>` с JSON и коротким токеном:
    `roomList` для списка комнат, `roomAdmin` с именем комнаты — для её участников.
  - **Вебхук** — заголовок `Authorization` с JWT того же ключа без «Bearer»; claim `sha256` —
    base64 SHA-256 сырого тела.

  Всё — на узле звонка (Р341, `Kitsulan.Voice.Nodes`): у каждого узла свои адреса, ключ и секрет.
  Встроенный узел инстанса — `config :kitsulan, :voice` и `Kitsulan.Voice.Keys`.
  """

  alias Kitsulan.Voice.Nodes

  require Logger

  # Токен входа нужен только на подключение (Р339): сразу после входа и затем каждые 5 минут LiveKit
  # сам шлёт клиенту свежий токен на 10 минут, им клиент и переподключается. Минута, а не 10 с, как у
  # Stoat: запас на медленный вход — воркер шифрования звонка, плохая сеть.
  @token_ttl_s 60
  @admin_ttl_s 60
  # LiveKit допускает расхождение часов в минуту; `nbf` — с запасом в обратную сторону.
  @leeway_s 60
  @timeout_ms 10_000

  @typedoc "Права участника в комнате: что публиковать и слушать (Р128, Р256)."
  @type grant :: %{
          optional(:data) => boolean(),
          sources: [:microphone | :camera | :screen_share | :screen_share_audio],
          subscribe: boolean()
        }

  @doc """
  Готов ли встроенный LiveKit (`/readyz`, Ш9б): отвечает на `/`; `:off` — его нет. Узлы друзей
  (Р341) в готовность ядра не входят: их состояние — в панели.
  """
  @spec ready(pos_integer()) :: :ok | :off | :unavailable
  def ready(timeout_ms) do
    case Nodes.builtin() do
      nil -> :off
      node -> if alive?(node, timeout_ms), do: :ok, else: :unavailable
    end
  end

  @doc "Узел отвечает на `/` (проверка здоровья, Р341)."
  @spec alive?(Nodes.voice_node(), pos_integer()) :: boolean()
  def alive?(node, timeout_ms) do
    match?(
      {:ok, %{status: 200}},
      Req.get(node.api_url <> "/",
        receive_timeout: timeout_ms,
        connect_options: [timeout: timeout_ms],
        retry: false
      )
    )
  end

  # --- Токены ---

  @doc """
  Токен входа в комнату `room` (Р128): на минуту (Р339), с каналом данных (Р322) и без правки своих
  метаданных; источники и подписка — по `grant`. `attributes` — строки, клиент их не меняет.
  """
  @spec join_token(
          Nodes.voice_node(),
          String.t(),
          String.t(),
          String.t(),
          grant(),
          %{String.t() => String.t()}
        ) :: String.t()
  def join_token(node, room, identity, name, grant, attributes) do
    sign(
      node,
      %{
        "sub" => identity,
        "name" => name,
        "attributes" => attributes,
        "video" =>
          Map.merge(
            %{"roomJoin" => true, "room" => room, "canUpdateOwnMetadata" => false},
            permission(grant, :token)
          )
      },
      @token_ttl_s
    )
  end

  @doc """
  Права в виде LiveKit: `:token` — поля токена (`canPublishSources` строчными), `:api` — поля
  `ParticipantPermission` для `UpdateParticipant` (источники — значения перечисления).

  Пустой список источников у LiveKit значит «все»: без источников `canPublish` — `false`. Канал
  данных открыт всем в комнате, даже тем, кто ничего не публикует (Р322): по нему клиент Fluxer
  выбирает кодек показа экрана и переводит показ на другой кодек; задан явно — без него он шёл бы за
  `canPublish`.
  """
  @spec permission(grant(), :token | :api) :: map()
  def permission(grant, :token) do
    %{
      "canPublish" => grant.sources != [],
      "canSubscribe" => grant.subscribe,
      "canPublishData" => Map.get(grant, :data, true),
      "canPublishSources" => Enum.map(grant.sources, &Atom.to_string/1)
    }
  end

  def permission(grant, :api) do
    %{
      "canPublish" => grant.sources != [],
      "canSubscribe" => grant.subscribe,
      "canPublishData" => Map.get(grant, :data, true),
      "canUpdateMetadata" => false,
      "canPublishSources" => Enum.map(grant.sources, &(&1 |> Atom.to_string() |> String.upcase()))
    }
  end

  defp sign(node, claims, ttl) do
    now = System.system_time(:second)

    claims =
      Map.merge(claims, %{"iss" => node.key, "nbf" => now - @leeway_s, "exp" => now + ttl})

    input =
      b64(Jason.encode!(%{"alg" => "HS256", "typ" => "JWT"})) <> "." <> b64(Jason.encode!(claims))

    input <> "." <> b64(:crypto.mac(:hmac, :sha256, node.secret, input))
  end

  defp b64(data), do: Base.url_encode64(data, padding: false)

  # --- Server API ---

  @doc "Комнаты узла."
  @spec list_rooms(Nodes.voice_node()) :: {:ok, [map()]} | {:error, term()}
  def list_rooms(node) do
    with {:ok, body} <- call(node, "ListRooms", %{}, %{"roomList" => true}),
         do: {:ok, body["rooms"] || []}
  end

  @doc "Участники комнаты; комнаты нет — пусто."
  @spec list_participants(Nodes.voice_node(), String.t()) :: {:ok, [map()]} | {:error, term()}
  def list_participants(node, room) do
    case call(node, "ListParticipants", %{"room" => room}, admin(room)) do
      {:ok, body} -> {:ok, body["participants"] || []}
      {:error, :not_found} -> {:ok, []}
      error -> error
    end
  end

  @doc "Выгнать участника; его уже нет или нет узла — тоже `:ok`."
  @spec remove_participant(Nodes.voice_node() | nil, String.t(), String.t()) ::
          :ok | {:error, term()}
  def remove_participant(nil, _room, _identity), do: :ok

  def remove_participant(node, room, identity) do
    case call(node, "RemoveParticipant", %{"room" => room, "identity" => identity}, admin(room)) do
      {:ok, _} -> :ok
      {:error, :not_found} -> :ok
      error -> error
    end
  end

  @doc """
  Права участника на лету — всегда полным набором: LiveKit заменяет их целиком, пропущенное поле
  выключилось бы. Снятый источник LiveKit снимает и с уже опубликованных дорожек.
  """
  @spec update_participant(Nodes.voice_node() | nil, String.t(), String.t(), grant()) ::
          :ok | {:error, term()}
  def update_participant(nil, _room, _identity, _grant), do: :ok

  def update_participant(node, room, identity, grant) do
    body = %{"room" => room, "identity" => identity, "permission" => permission(grant, :api)}

    case call(node, "UpdateParticipant", body, admin(room)) do
      {:ok, _} -> :ok
      {:error, :not_found} -> :ok
      error -> error
    end
  end

  defp admin(room), do: %{"roomAdmin" => true, "room" => room}

  defp call(node, method, body, video) do
    token = sign(node, %{"video" => video}, @admin_ttl_s)

    Req.post(node.api_url <> "/twirp/livekit.RoomService/" <> method,
      json: body,
      headers: [{"authorization", "Bearer " <> token}],
      receive_timeout: @timeout_ms,
      connect_options: [timeout: @timeout_ms],
      retry: false
    )
    |> case do
      {:ok, %{status: 200, body: body}} when is_map(body) ->
        {:ok, body}

      {:ok, %{status: 404}} ->
        {:error, :not_found}

      {:ok, %{status: status, body: body}} ->
        Logger.warning("LiveKit #{node.name} #{method}: #{status} #{inspect(body)}")
        {:error, {:status, status}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # --- Вебхук ---

  @doc """
  Проверить вебхук: узел — по ключу в `iss` (Р341), затем подпись его секретом, срок и хеш тела.
  Верно — узел и событие (разобранное тело).
  """
  @spec verify_webhook(binary(), String.t() | nil) :: {:ok, Nodes.voice_node(), map()} | :error
  def verify_webhook(body, authorization) when is_binary(authorization) and authorization != "" do
    token = String.replace_prefix(authorization, "Bearer ", "")
    now = System.system_time(:second)

    with [header, payload, signature] <- String.split(token, "."),
         {:ok, %{"alg" => "HS256"}} <- decode_part(header),
         {:ok, %{"iss" => key} = claims} when is_binary(key) <- decode_part(payload),
         %{} = node <- Nodes.by_key(key),
         {:ok, given} <- Base.url_decode64(signature, padding: false),
         true <-
           Plug.Crypto.secure_compare(
             given,
             :crypto.mac(:hmac, :sha256, node.secret, header <> "." <> payload)
           ),
         true <- fresh?(claims, now),
         true <- body_hash_matches?(claims["sha256"], body),
         {:ok, event} <- Jason.decode(body) do
      {:ok, node, event}
    else
      _ -> :error
    end
  end

  def verify_webhook(_body, _authorization), do: :error

  defp decode_part(part) do
    with {:ok, json} <- Base.url_decode64(part, padding: false), do: Jason.decode(json)
  end

  defp fresh?(claims, now) do
    (not is_integer(claims["exp"]) or claims["exp"] + @leeway_s >= now) and
      (not is_integer(claims["nbf"]) or claims["nbf"] - @leeway_s <= now)
  end

  # LiveKit кладёт стандартный base64; на всякий случай — и без набивки.
  defp body_hash_matches?(given, body) when is_binary(given) do
    digest = :crypto.hash(:sha256, body)

    Plug.Crypto.secure_compare(
      String.trim_trailing(given, "="),
      Base.encode64(digest, padding: false)
    ) or
      Plug.Crypto.secure_compare(given, Base.url_encode64(digest, padding: false))
  end

  defp body_hash_matches?(_given, _body), do: false
end
