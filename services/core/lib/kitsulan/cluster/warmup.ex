defmodule Kitsulan.Cluster.Warmup do
  @moduledoc """
  Тёплое вступление копии в кластер (Р355). Вступив в состав (`Kitsulan.Cluster.Member`), копия сразу
  становится владельцем своей доли мест — сообществ, личных каналов, людей. Если к этому моменту её
  Phoenix.Tracker ещё не получил отметки присутствия соседей, процесс переехавшего к ней сообщества
  стартует с пустым присутствием (все «не в сети»), а людей, которыми она стала владеть, она объявляет заново
  по мере заполнения. Поэтому копия вступает, только когда:

  1. связалась с соседями, которых называет DNS (`DNS_CLUSTER_QUERY` — тот же запрос, по которому их
     соединяет `DNSCluster`; имена — `<имя узла>@<адрес>`), — ждёт не дольше 30 с: недоступный сосед не
     держит её вечно;
  2. от каждого связанного соседа здесь не меньше его отметок присутствия, чем у него самого
     (`Kitsulan.Presence.local_count/0` у соседа против `count_from/1` здесь), — ждёт не дольше 10 с.
     Сосед не ответил (старая версия, занят) — его не ждёт.

  Без соседей в DNS (одна копия) — вступает сразу.
  """

  @connect_ms 30_000
  @sync_ms 10_000

  @type stage :: :join | :connect | :sync

  @doc "Сколько ждать связи с соседями из DNS, мс."
  @spec connect_ms() :: pos_integer()
  def connect_ms, do: @connect_ms

  @doc """
  Что делать — чистая функция: `missing` — соседи из DNS без связи, `lagging` — связанные соседи, чьих
  отметок здесь меньше, чем у них; `connect_waited` — сколько ждём связи (мс), `sync_waited` — сколько ждём
  отметок после неё.
  """
  @spec decide([node()], [node()], non_neg_integer(), non_neg_integer()) :: stage()
  def decide(missing, lagging, connect_waited, sync_waited) do
    cond do
      missing != [] and connect_waited < @connect_ms -> :connect
      lagging != [] and sync_waited < @sync_ms -> :sync
      true -> :join
    end
  end

  @doc "Соседи из DNS без связи с этим узлом."
  @spec missing_peers() :: [node()]
  def missing_peers, do: expected_peers() -- Node.list()

  @doc "Соседи, которых называет DNS, кроме этого узла: имена — как их строит `DNSCluster`."
  @spec expected_peers(String.t() | nil, node()) :: [node()]
  def expected_peers(query \\ Application.get_env(:kitsulan, :dns_cluster_query), self \\ node())

  def expected_peers(query, self) when is_binary(query) and query != "" do
    [basename, _host] = self |> Atom.to_string() |> String.split("@", parts: 2)

    for type <- [:a, :aaaa],
        addr <- lookup(query, type),
        peer = :"#{basename}@#{:inet.ntoa(addr)}",
        peer != self,
        uniq: true,
        do: peer
  end

  def expected_peers(_query, _self), do: []

  @doc "Связанные соседи, чьих отметок присутствия здесь меньше, чем у них самих."
  @spec lagging_peers() :: [node()]
  def lagging_peers do
    for peer <- Node.list(), lagging?(peer), do: peer
  end

  defp lagging?(peer) do
    case :erpc.call(peer, Kitsulan.Presence, :local_count, [], 1_000) do
      theirs when is_integer(theirs) -> Kitsulan.Presence.count_from(peer) < theirs
      _ -> false
    end
  catch
    _kind, _reason -> false
  end

  defp lookup(query, type) do
    case :inet_res.getbyname(String.to_charlist(query), type) do
      {:ok, {:hostent, _name, _aliases, _type, _length, addresses}} -> addresses
      {:error, _} -> []
    end
  end
end
