defmodule Kitsulan.Voice.EntranceSounds do
  @moduledoc "Персональные звуки входа. Только подтверждённое подключение запускает рассылку."
  import Ecto.Query
  alias Kitsulan.{Error, Repo, Snowflake, Voice}
  alias Kitsulan.Guilds.{Member, Permissions}
  alias Kitsulan.Identity.User

  @max_id 9_223_372_036_854_775_807
  @salt "voice-entrance"
  @fields [:id, :name, :hash, :duration_ms, :size_bytes, :created_at_ms]

  defp sounds(uid), do: from(s in "entrance_sounds", where: s.user_id == ^uid)
  defp owned(uid, id), do: from(s in sounds(uid), where: s.id == ^id)
  defp choices(uid), do: from(c in "entrance_selections", where: c.user_id == ^uid)
  defp missing, do: Error.new(:not_found, "Entrance sound not found")

  def list(uid) do
    {Repo.all(from s in sounds(uid), order_by: s.id, select: map(s, @fields)),
     Repo.all(from c in choices(uid), select: map(c, [:scope_id, :sound_id]))}
  end

  defp change(uid, fun) do
    result =
      Repo.transaction(fn ->
        Repo.one!(from u in User, where: u.id == ^uid, select: u.id, lock: "FOR UPDATE")
        fun.()
      end)

    if match?({:ok, _}, result),
      do: Phoenix.PubSub.broadcast(Kitsulan.PubSub, "user:#{uid}", :entrance_sounds_changed)

    result
  end

  defp name(value) do
    value = String.trim(value)

    if byte_size(value) <= 256 and String.length(value) in 1..32 and
         not String.contains?(value, <<0>>),
       do: {:ok, value},
       else: {:error, Error.invalid("name", "Expected 1–32 characters")}
  end

  # Единственный формат редактора: PCM16 mono. Длительность вычисляем по отсчётам.
  defp duration(
         <<"RIFF", total::little-32, "WAVEfmt ", 16::little-32, 1::little-16, 1::little-16,
           rate::little-32, bytes_sec::little-32, 2::little-16, 16::little-16, "data",
           size::little-32, pcm::binary>>
       )
       when rate in 8000..96000 and bytes_sec == rate * 2 and total == size + 36 and
              size == byte_size(pcm) and rem(size, 2) == 0 and size + 44 <= 1_048_576 and
              size * 1000 >= bytes_sec * 100 and size * 1000 <= bytes_sec * 5200,
       do: {:ok, round(size * 1000 / bytes_sec)}

  defp duration(_), do: {:error, Error.invalid("wav", "Expected mono PCM16 WAV, 100–5200 ms")}

  def upload(uid, title, wav) do
    with {:ok, title} <- name(title), {:ok, ms} <- duration(wav) do
      change(uid, fn ->
        if Repo.aggregate(sounds(uid), :count) >= 8,
          do:
            Repo.rollback(
              Error.new(:limit_exceeded, "At most 8 entrance sounds",
                reason: :entrance_sound_limit
              )
            )

        sound = %{
          id: Snowflake.next_id(),
          name: title,
          duration_ms: ms,
          size_bytes: byte_size(wav),
          created_at_ms: System.system_time(:millisecond),
          hash: Base.encode16(:crypto.hash(:sha256, wav), case: :lower)
        }

        Repo.insert_all("entrance_sounds", [Map.merge(sound, %{user_id: uid, wav: wav})])
        sound
      end)
    end
  end

  defp check_owner(uid, id) do
    unless id in 1..@max_id and Repo.exists?(owned(uid, id)), do: Repo.rollback(missing())
  end

  def rename(uid, id, title) do
    with {:ok, title} <- name(title) do
      change(uid, fn ->
        check_owner(uid, id)
        Repo.update_all(owned(uid, id), set: [name: title])
        Repo.one!(from s in owned(uid, id), select: map(s, @fields))
      end)
    end
  end

  def delete(uid, id),
    do:
      change(uid, fn ->
        check_owner(uid, id)
        Repo.delete_all(owned(uid, id))
      end)

  defp valid_scope?(_, scope) when scope in ["global", "guilds", "dms"], do: true

  defp valid_scope?(uid, "guild:" <> raw) when byte_size(raw) in 1..19 do
    with {id, ""} when id in 1..@max_id <- Integer.parse(raw),
         true <- Integer.to_string(id) == raw do
      Repo.exists?(from m in Member.of_user(uid), where: m.guild_id == ^id)
    else
      _ -> false
    end
  end

  defp valid_scope?(_, _), do: false

  def choose(uid, scope, id) do
    change(uid, fn ->
      if byte_size(scope) > 25 or String.contains?(scope, <<0>>),
        do: Repo.rollback(Error.invalid("scope_id", "Unknown scope"))

      if id == 0 do
        Repo.delete_all(from c in choices(uid), where: c.scope_id == ^scope)
      else
        unless valid_scope?(uid, scope),
          do: Repo.rollback(Error.invalid("scope_id", "Unknown scope"))

        check_owner(uid, id)

        Repo.insert_all("entrance_selections", [%{user_id: uid, scope_id: scope, sound_id: id}],
          conflict_target: [:user_id, :scope_id],
          on_conflict: {:replace, [:sound_id]}
        )
      end
    end)
  end

  def ticket(uid, id), do: Phoenix.Token.sign(KitsulanWeb.Endpoint, @salt, {uid, id})

  def audio(uid, id, ticket) when id in 1..@max_id do
    query =
      if ticket != "" and
           Phoenix.Token.verify(KitsulanWeb.Endpoint, @salt, ticket, max_age: 30) ==
             {:ok, {uid, id}},
         do: from(s in "entrance_sounds", where: s.id == ^id),
         else: owned(uid, id)

    case Repo.one(from s in query, select: s.wav) do
      nil -> {:error, missing()}
      wav -> {:ok, wav}
    end
  end

  def audio(_, _, _), do: {:error, missing()}

  def selected(uid, gid) do
    scopes = if gid == 0, do: ["dms", "global"], else: ["guild:#{gid}", "guilds", "global"]

    by_scope =
      Repo.all(
        from c in choices(uid),
          join: s in "entrance_sounds",
          on: s.id == c.sound_id,
          where: c.scope_id in ^scopes,
          select: {c.scope_id, %{sound_id: s.id, hash: s.hash, duration_ms: s.duration_ms}}
      )
      |> Map.new()

    Enum.find_value(scopes, &by_scope[&1])
  end

  def claim(uid, channel, now) do
    cutoff = now - 30_000

    replace =
      from p in "entrance_plays", where: p.played_ms <= ^cutoff, update: [set: [played_ms: ^now]]

    {count, _} =
      Repo.insert_all("entrance_plays", [%{user_id: uid, channel_id: channel, played_ms: now}],
        conflict_target: [:user_id, :channel_id],
        on_conflict: replace
      )

    if count == 1,
      do:
        Repo.delete_all(
          from p in "entrance_plays", where: p.user_id == ^uid and p.played_ms <= ^cutoff
        )

    count == 1
  end

  def joined(state, place, conn) do
    uid = conn.user_id
    channel = conn.channel_id
    gid = Voice.guild_id(place.place(state))

    if :microphone in conn.grant.sources and
         (gid == 0 or
            Permissions.has?(Permissions.in_channel(state, uid, channel), :use_entrance_sounds)) do
      sessions =
        for c <- Map.values(state.voice.by_id),
            c.confirmed,
            not Map.get(c, :entrance_pending, false),
            c.channel_id == channel,
            is_pid(c.session),
            c.grant.subscribe,
            not c.self_deaf,
            uniq: true,
            do: c.session

      Voice.async(fn ->
        with [_ | _] <- sessions,
             %{} = sound <- selected(uid, gid),
             true <- claim(uid, channel, System.system_time(:millisecond)) do
          data = Map.merge(sound, %{user_id: uid, channel_id: channel, guild_id: gid})
          for pid <- sessions, do: send(pid, {:entrance_sound, data})
        end
      end)
    end

    state
  end
end
