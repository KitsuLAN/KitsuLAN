defmodule Kitsulan.BotDirect do
  @moduledoc "ЛС приложения. Доступ определяется текущей установкой и выбором собеседника."
  alias Kitsulan.{BotAPI, Bots, Direct, Error, Repo}
  alias Kitsulan.Direct.{Commands, Participant, Server}
  alias Kitsulan.Identity.User

  def open({uid, _} = actor, peer) do
    with true <- allowed?(actor, peer),
         {:ok, view} <- Direct.open(uid, peer) do
      {:ok, {:direct, view.participant.channel_id, view.peer}}
    else
      _ -> missing()
    end
  end

  defp allowed?({uid, hash}, peer) do
    match?(%{bot_id: ^uid}, Bots.active(hash)) and Direct.bot_access(uid, peer) == true
  end

  def live?({uid, _} = actor, cid) do
    case Repo.get_by(Participant, channel_id: cid, user_id: uid) do
      nil -> false
      me -> allowed?(actor, me.peer_id)
    end
  end

  def run({uid, _} = actor, cid, op) do
    if Repo.get_by(Participant, channel_id: cid, user_id: uid),
      do: Server.run(cid, {__MODULE__, :command, [actor, op]}),
      else: missing()
  end

  def command(state, {uid, _} = actor, op) do
    with %{peer_id: peer} <- state.participants[uid],
         true <- allowed?(actor, peer) do
      execute(state, uid, peer, op)
    else
      _ -> missing()
    end
  end

  defp execute(state, _, peer, :show),
    do: {:ok, {:direct, state.channel_id, Repo.get!(User, peer)}, state, []}

  defp execute(state, _, _, {:read, q}), do: BotAPI.read(state, state.channel_id, q)

  defp execute(state, uid, _, {:post, %{files: [], text: text}, _, _} = op) when is_binary(text),
    do: BotAPI.post(state, uid, state.channel_id, op, &post/4)

  defp execute(state, uid, _, {:edit, id, %{files: [], text: text, keep: keep}})
       when is_binary(text) and keep in [:all, []] do
    with {:ok, %{message: m}, next, events} <- Commands.edit(state, uid, id, text, 0),
         do: {:ok, m, next, events}
  end

  defp execute(state, uid, _, {:delete, id, _}), do: Commands.delete(state, uid, [id])
  defp execute(_, _, _, _), do: missing()

  defp post(state, uid, _, data) do
    with {:ok, %{message: m}, next, events} <-
           Commands.send(state, uid, %{content: data.text, nonce: 0, reply_to_id: nil}),
         do: {:ok, m, next, events}
  end

  defp missing, do: {:error, Error.new(:not_found, "Канал не найден")}
end
