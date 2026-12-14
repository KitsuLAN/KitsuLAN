defmodule Kitsulan.Profiles do
  @moduledoc """
  Профиль пользователя — имя пользователя, отображаемое имя, аватар и баннер — и кому показать
  его изменение. Новая картинка — ссылка на неё в Kitsunebi (`kitsulan:instance`, Р22) до записи:
  ядро проверяет, что файл есть, это картинка и он не больше предела; запись не удалась — ссылка
  снимается. `UserUpdated` получают все, кто видит пользователя:

  * его устройства;
  * участники общих гильдий — через процессы гильдий, только подписанные
    сессии (`Guilds.Server.user_updated/2`); незапущенной гильдии слать
    некому;
  * собеседники его видимых им личных каналов;
  * кто его заблокировал: карточка у них в списке блокировок.

  От нескольких общих гильдий сессия получает изменение несколько раз и
  шлёт клиенту одно — самое новое (по `updated_at`).
  """

  alias Kitsulan.{Account, Direct, Files, Guilds, Identity, Instance, Relationships, Repo}
  alias Kitsulan.Identity.User

  @doc "Изменить профиль и показать новое тем, кто видит пользователя."
  @spec update(User.t(), map()) :: {:ok, User.t()} | {:error, Kitsulan.Error.t()}
  def update(%User{} = user, attrs) do
    with {:ok, fresh} <- ref_images(user, attrs) do
      case Identity.update_profile(user, attrs) do
        {:ok, updated} ->
          if updated.version != user.version do
            announce(updated)

            # Свой профиль — поток аккаунта: версия — следом за UserUpdated.
            Account.announce(updated.id, updated.version)
          end

          {:ok, updated}

        {:error, _} = error ->
          release(fresh)
          error
      end
    end
  end

  # Ссылки на новые картинки (не те, что уже стоят); не вышло с одной — снять поставленные.
  defp ref_images(user, attrs) do
    max = Instance.limits().max_profile_image_bytes

    [:avatar_blake3, :banner_blake3]
    |> Enum.filter(fn field ->
      hash = Map.get(attrs, field)
      is_binary(hash) and byte_size(hash) == 32 and hash != Map.get(user, field)
    end)
    |> Enum.reduce_while({:ok, []}, fn field, {:ok, done} ->
      hash = Map.fetch!(attrs, field)

      case Files.profile_image(hash, max, Atom.to_string(field)) do
        {:ok, _size} -> {:cont, {:ok, [hash | done]}}
        {:error, error} -> {:halt, {:error, error, done}}
      end
    end)
    |> case do
      {:ok, done} ->
        {:ok, done}

      {:error, error, done} ->
        release(done)
        {:error, error}
    end
  end

  defp release([]), do: :ok

  defp release(hashes) do
    {:ok, :ok} = Repo.transaction(fn -> Files.release_profile_images!(hashes) end)
    :ok
  end

  @doc """
  Видит ли `viewer_id` профиль `user_id` (Р293): сам, участник общего сообщества, собеседник
  видимого ему личного канала — те же, кому `announce/1` шлёт изменения профиля.
  """
  @spec visible?(non_neg_integer(), non_neg_integer()) :: boolean()
  def visible?(user_id, user_id), do: true

  def visible?(viewer_id, user_id) do
    viewer_id in Direct.peer_viewers(user_id) or
      Relationships.Friends.get(viewer_id, user_id) != nil or
      not MapSet.disjoint?(
        MapSet.new(Guilds.member_guild_ids(viewer_id)),
        MapSet.new(Guilds.member_guild_ids(user_id))
      )
  end

  @doc "Показать профиль тем, кто видит пользователя (`UserUpdated`): и после надгробия (Р287)."
  @spec announce(User.t()) :: :ok
  def announce(user) do
    # Карточка в кеше (`Kitsulan.Messages.Store.users/1`) — устарела.
    Kitsulan.Identity.user_changed(user.id)

    viewers =
      Enum.uniq([
        user.id
        | Direct.peer_viewers(user.id) ++
            Relationships.blocker_ids(user.id) ++ Relationships.Friends.peers(user.id)
      ])

    for viewer <- viewers,
        do: Phoenix.PubSub.broadcast(Kitsulan.PubSub, "user:#{viewer}", {:user_updated, user})

    for guild_id <- Guilds.member_guild_ids(user.id),
        do: Guilds.Server.user_updated(guild_id, user)

    :ok
  end
end
