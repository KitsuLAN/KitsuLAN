defmodule Kitsulan.Voice.Nodes do
  @moduledoc """
  Голосовые узлы (Р341): LiveKit, на которых идут звонки. Звонок целиком живёт на одном узле, пока
  в нём кто-то есть (`Kitsulan.Voice.Connections`); узлы друг о друге не знают — без общего Redis
  и общего ключа, у каждого узла свой.

  - **«Основной»** (id 1) — LiveKit инстанса из Compose: адреса — `config :kitsulan, :voice`, ключ —
    `Kitsulan.Voice.Keys`. Его нет в базе и в панели он только для чтения; звонки — любые.
  - **Узлы друзей** — таблица `voice_nodes`, их добавляет администратор в панели. Друг ставит узел
    кодом настройки (`setup_code/2`, `deploy/voice-node`). «Только зашифрованные звонки» у нового
    узла включено: владелец узла видит, кто с кем говорит, а без шифрования — и слышит.

  **Выбор узла** (`choose/4`) — для звонка в пустом канале: узел, закреплённый за каналом; иначе
  самый быстрый по задержкам первого вошедшего (их меряет клиент); иначе «Основной»; иначе любой.
  Годятся только включённые и живые узлы, а при нешифрованном звонке — без «только зашифрованных».

  **Здоровье** узлов — таблица ETS, её ведёт `Kitsulan.Voice` (проверка раз в 10 с): упавший узел
  не выбирается, его звонки переезжают на другой.

  Узлы из базы — в `:persistent_term`: меняются редко, читаются на каждом входе и вебхуке. Правка
  в панели перечитывает их сразу.
  """

  import Ecto.Query

  require Logger

  alias Kitsulan.{Audit, Error, Repo, Snowflake}
  alias Kitsulan.Voice.{Keys, Node}

  @builtin_id 1
  @cache {__MODULE__, :stored}
  @health :kitsulan_voice_nodes
  @code_prefix "klvn1."

  @typedoc """
  Узел для ядра: `url` — адрес для клиентов (`http(s)://`), `public_url` — сигналинг (`ws(s)://`),
  `api_url` — Server API для ядра, `probe_url` — куда клиент стучится, меряя задержку.
  """
  @type voice_node :: %{
          id: pos_integer(),
          name: String.t(),
          emoji: String.t(),
          url: String.t(),
          api_url: String.t(),
          public_url: String.t(),
          probe_url: String.t(),
          key: String.t(),
          secret: String.t(),
          e2ee_only: boolean(),
          enabled: boolean(),
          builtin: boolean()
        }

  @typedoc "Задержка до узла, которую намерил клиент."
  @type latency :: %{node_id: non_neg_integer(), rtt_ms: non_neg_integer()}

  @doc "Id встроенного узла инстанса."
  @spec builtin_id() :: pos_integer()
  def builtin_id, do: @builtin_id

  @doc "Встроенный узел инстанса — или `nil`, если LiveKit в окружении ядра не задан."
  @spec builtin() :: voice_node() | nil
  def builtin do
    config = Application.get_env(:kitsulan, :voice, [])

    with url when is_binary(url) <- config[:url],
         public_url when is_binary(public_url) <- config[:public_url],
         true <- Keys.loaded?() do
      {key, secret} = Keys.get()

      %{
        id: @builtin_id,
        name: "Основной",
        emoji: "",
        url: http_url(public_url),
        api_url: url,
        public_url: public_url,
        probe_url: http_url(public_url),
        key: key,
        secret: secret,
        e2ee_only: false,
        enabled: true,
        builtin: true
      }
    else
      _ -> nil
    end
  end

  @doc "Все узлы: встроенный первым, затем узлы друзей по времени добавления."
  @spec all() :: [voice_node()]
  def all, do: List.wrap(builtin()) ++ stored()

  @doc "Включённые узлы: на них идут новые звонки."
  @spec enabled() :: [voice_node()]
  def enabled, do: Enum.filter(all(), & &1.enabled)

  @doc "Голос есть: хотя бы один узел включён."
  @spec any?() :: boolean()
  def any?, do: enabled() != []

  @spec get(non_neg_integer() | nil) :: voice_node() | nil
  def get(id), do: Enum.find(all(), &(&1.id == id))

  @doc "Узел по ключу LiveKit — им подписан вебхук."
  @spec by_key(String.t()) :: voice_node() | nil
  def by_key(key), do: Enum.find(all(), &(&1.key == key))

  @doc "Узел канала для контракта: удалённый узел — 0, «Автоматически»."
  @spec known(non_neg_integer() | nil) :: non_neg_integer()
  def known(id) when id in [0, nil], do: 0
  def known(id), do: if(get(id), do: id, else: 0)

  @doc "Включённые узлы для клиентов (`GetInstanceInfo`)."
  @spec public_list() :: [map()]
  def public_list do
    for node <- enabled() do
      Map.take(node, [:name, :emoji, :probe_url, :e2ee_only]) |> Map.put(:node_id, node.id)
    end
  end

  # --- Выбор ---

  @doc """
  Узлы, на которые может попасть новый звонок: включённые, живые и, если звонок не шифруется, — без
  «только зашифрованных».
  """
  @spec usable(boolean()) :: [voice_node()]
  def usable(e2ee?), do: Enum.filter(enabled(), &(up?(&1.id) and (e2ee? or not &1.e2ee_only)))

  @doc """
  Узел для нового звонка: закреплённый за каналом (`pinned`, 0 — «Автоматически»), иначе самый
  быстрый по задержкам первого вошедшего, иначе «Основной», иначе первый годный; `exclude` — узлы,
  с которых звонок уезжает. Годного нет — `nil`.
  """
  @spec choose(boolean(), non_neg_integer(), [latency()], [non_neg_integer()]) ::
          voice_node() | nil
  def choose(e2ee?, pinned, latencies, exclude \\ []) do
    usable = Enum.reject(usable(e2ee?), &(&1.id in exclude))
    by_id = Map.new(usable, &{&1.id, &1})

    fastest =
      latencies
      |> Enum.filter(&Map.has_key?(by_id, &1.node_id))
      |> Enum.min_by(& &1.rtt_ms, fn -> nil end)

    cond do
      pinned != 0 and Map.has_key?(by_id, pinned) -> by_id[pinned]
      fastest != nil -> by_id[fastest.node_id]
      Map.has_key?(by_id, @builtin_id) -> by_id[@builtin_id]
      true -> List.first(usable)
    end
  end

  # --- Здоровье (ведёт `Kitsulan.Voice`) ---

  @doc false
  @spec init_health() :: :ok
  def init_health do
    if :ets.whereis(@health) == :undefined,
      do: :ets.new(@health, [:named_table, :public, read_concurrency: true])

    :ok
  end

  @doc "Жив ли узел; ещё не проверенный — жив."
  @spec up?(non_neg_integer()) :: boolean()
  def up?(id) do
    case health(id) do
      %{up: up} -> up
      nil -> true
    end
  end

  @doc """
  Последняя проверка узла: жив ли, сколько неудач подряд, звонков и людей на нём по последней
  сверке. Не проверялся — `nil`.
  """
  @spec health(non_neg_integer()) :: map() | nil
  def health(id) do
    if :ets.whereis(@health) != :undefined do
      case :ets.lookup(@health, id) do
        [{^id, health}] -> health
        [] -> nil
      end
    end
  end

  @doc false
  @spec put_health(non_neg_integer(), map()) :: :ok
  def put_health(id, health) do
    if :ets.whereis(@health) != :undefined do
      current = health(id) || %{up: true, failures: 0, rooms: 0, participants: 0}
      :ets.insert(@health, {id, Map.merge(current, health)})
    end

    :ok
  end

  # --- Узлы из базы ---

  defp stored do
    case :persistent_term.get(@cache, nil) do
      nil ->
        case load() do
          {:ok, nodes} ->
            :persistent_term.put(@cache, nodes)
            nodes

          :error ->
            []
        end

      nodes ->
        nodes
    end
  end

  @doc "Перечитать узлы из базы (после правки в панели); узлы кластера ядра (Р342) — тоже."
  @spec reload() :: :ok
  def reload do
    forget()
    stored()
    Kitsulan.Voice.nodes_changed()
    :ok
  end

  @doc "Забыть узлы из базы: перечитаются при следующем обращении (тесты)."
  @spec forget() :: :ok
  def forget do
    :persistent_term.erase(@cache)
    :ok
  end

  # База недоступна (старт, тест без доступа к соединению) — узлов друзей нет, пока не перечитаем.
  defp load do
    {:ok, from(n in Node, order_by: [n.inserted_at, n.id]) |> Repo.all() |> Enum.map(&runtime/1)}
  rescue
    error ->
      Logger.warning("голосовые узлы не прочитаны: #{Exception.message(error)}")
      :error
  end

  defp runtime(%Node{} = node) do
    %{
      id: node.id,
      name: node.name,
      emoji: node.emoji,
      url: node.url,
      api_url: if(node.api_url == "", do: node.url, else: node.api_url),
      public_url: ws_url(node.url),
      probe_url: node.url,
      key: node.api_key,
      secret: node.api_secret,
      e2ee_only: node.e2ee_only,
      enabled: node.enabled,
      builtin: false
    }
  end

  # --- Панель администратора ---

  @doc """
  Добавить узел: название, флаг, адрес для клиентов, адрес для ядра (необязательно), «только
  зашифрованные» (по умолчанию да). Ключ и секрет LiveKit создаются здесь — их другу передаёт код
  настройки (`setup_code/2`). В журнал инстанса — без секрета.
  """
  @spec create(Audit.actor(), map()) :: {:ok, voice_node()} | {:error, Error.t()}
  def create(actor, attrs) do
    with {:ok, fields} <- fields(attrs, %Node{}),
         :ok <- unique_url(fields[:url], nil) do
      node =
        struct(
          %Node{
            id: Snowflake.next_id(),
            api_key: "node_" <> random(8),
            api_secret: random(32),
            e2ee_only: true,
            enabled: true
          },
          fields
        )

      Repo.transaction(fn ->
        Repo.insert!(node)

        Audit.instance!(actor, %{
          kind: "voice_node.create",
          target_kind: "voice_node",
          target_id: node.id,
          changes: %{
            "name" => [nil, node.name],
            "url" => [nil, node.url],
            "e2ee_only" => [nil, node.e2ee_only]
          }
        })
      end)

      reload()
      {:ok, get(node.id)}
    end
  end

  @doc """
  Изменить узел: название, флаг, адреса, «только зашифрованные», включён ли. Выключенный узел не
  берёт новых звонков, идущие на нём доживают. В журнал — «было → стало».
  """
  @spec update(Audit.actor(), non_neg_integer(), map()) ::
          {:ok, voice_node()} | {:error, Error.t()}
  def update(actor, id, attrs) do
    with {:ok, node} <- fetch(id),
         {:ok, fields} <- fields(attrs, node),
         :ok <- unique_url(fields[:url], id) do
      changes =
        for {key, value} <- fields, Map.fetch!(node, key) != value, into: %{} do
          {to_string(key), [Map.fetch!(node, key), value]}
        end

      if changes != %{} do
        Repo.transaction(fn ->
          node |> Ecto.Changeset.change(fields) |> Repo.update!()

          Audit.instance!(actor, %{
            kind: "voice_node.update",
            target_kind: "voice_node",
            target_id: id,
            changes: changes
          })
        end)

        reload()
      end

      {:ok, get(id)}
    end
  end

  @doc """
  Новый ключ и секрет узла: прежний код настройки больше не годится — друг ставит узел новым. В
  журнал — только факт.
  """
  @spec rotate(Audit.actor(), non_neg_integer()) :: {:ok, voice_node()} | {:error, Error.t()}
  def rotate(actor, id) do
    with {:ok, node} <- fetch(id) do
      Repo.transaction(fn ->
        node
        |> Ecto.Changeset.change(api_key: "node_" <> random(8), api_secret: random(32))
        |> Repo.update!()

        Audit.instance!(actor, %{
          kind: "voice_node.rotate",
          target_kind: "voice_node",
          target_id: id
        })
      end)

      reload()
      {:ok, get(id)}
    end
  end

  @doc """
  Удалить узел: его звонки переезжают на другие узлы (`Kitsulan.Voice.node_down/1`), каналы с ним
  становятся «Автоматически».
  """
  @spec delete(Audit.actor(), non_neg_integer()) :: :ok | {:error, Error.t()}
  def delete(actor, id) do
    with {:ok, node} <- fetch(id) do
      Repo.transaction(fn ->
        Repo.delete!(node)

        Audit.instance!(actor, %{
          kind: "voice_node.delete",
          target_kind: "voice_node",
          target_id: id,
          changes: %{"name" => [node.name, nil], "url" => [node.url, nil]}
        })
      end)

      reload()
      Kitsulan.Voice.node_down(id)
      :ok
    end
  end

  @doc """
  Код настройки узла для друга (`deploy/voice-node/setup.sh <код>`): адрес ядра для вебхуков, ключ
  и секрет LiveKit. Секрет — показывать только администратору.
  """
  @spec setup_code(voice_node(), String.t()) :: String.t()
  def setup_code(node, core_url) do
    payload = %{
      "core" => String.trim_trailing(core_url, "/"),
      "key" => node.key,
      "secret" => node.secret
    }

    @code_prefix <> Base.url_encode64(Jason.encode!(payload), padding: false)
  end

  defp fetch(id) do
    case Repo.get(Node, id) do
      nil -> {:error, Error.new(:not_found, "голосовой узел не найден")}
      node -> {:ok, node}
    end
  end

  # Поля из формы панели: строки обрезаются, незаданное не меняется.
  defp fields(attrs, current) do
    Enum.reduce_while([:name, :emoji, :url, :api_url, :e2ee_only, :enabled], {:ok, []}, fn
      key, {:ok, acc} ->
        case Map.fetch(attrs, key) do
          :error -> {:cont, {:ok, acc}}
          {:ok, value} -> field(key, value, acc)
        end
    end)
    |> case do
      {:ok, fields} ->
        cond do
          is_nil(fields[:name] || current.name) ->
            {:error, Error.invalid("name", "у узла должно быть название")}

          is_nil(fields[:url] || current.url) ->
            {:error, Error.invalid("url", "у узла должен быть адрес")}

          true ->
            {:ok, fields}
        end

      error ->
        error
    end
  end

  defp field(:name, value, acc) do
    name = value |> to_string() |> String.trim()

    if String.length(name) in 1..40,
      do: {:cont, {:ok, [name: name] ++ acc}},
      else: {:halt, {:error, Error.invalid("name", "название — от 1 до 40 знаков")}}
  end

  defp field(:emoji, value, acc) do
    emoji = value |> to_string() |> String.trim()

    if byte_size(emoji) <= 32,
      do: {:cont, {:ok, [emoji: emoji] ++ acc}},
      else: {:halt, {:error, Error.invalid("emoji", "флаг — один эмодзи")}}
  end

  defp field(key, value, acc) when key in [:url, :api_url] do
    url = value |> to_string() |> String.trim() |> String.trim_trailing("/")

    cond do
      key == :api_url and url == "" ->
        {:cont, {:ok, [api_url: ""] ++ acc}}

      base_url?(url) ->
        {:cont, {:ok, [{key, url}] ++ acc}}

      true ->
        {:halt, {:error, Error.invalid(to_string(key), "адрес вида https://voice.example.org")}}
    end
  end

  defp field(key, value, acc) when key in [:e2ee_only, :enabled],
    do: {:cont, {:ok, [{key, value in [true, "true", "on"]}] ++ acc}}

  defp base_url?(url) do
    case URI.new(url) do
      {:ok, %URI{scheme: scheme, host: host, query: nil, fragment: nil, userinfo: nil}}
      when scheme in ["http", "https"] and is_binary(host) and host != "" ->
        true

      _ ->
        false
    end
  end

  defp unique_url(nil, _id), do: :ok

  defp unique_url(url, id) do
    query = from n in Node, where: n.url == ^url
    query = if id, do: where(query, [n], n.id != ^id), else: query

    if Repo.exists?(query),
      do: {:error, Error.invalid("url", "узел с этим адресом уже есть")},
      else: :ok
  end

  defp random(bytes), do: Base.encode16(:crypto.strong_rand_bytes(bytes), case: :lower)

  # --- Адреса ---

  @doc false
  def ws_url("https://" <> rest), do: "wss://" <> rest
  def ws_url("http://" <> rest), do: "ws://" <> rest
  def ws_url(url), do: url

  @doc false
  def http_url("wss://" <> rest), do: "https://" <> rest
  def http_url("ws://" <> rest), do: "http://" <> rest
  def http_url(url), do: url
end
