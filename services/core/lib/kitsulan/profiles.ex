defmodule Kitsulan.Profiles do
  @moduledoc """
  Профиль пользователя — имя пользователя и отображаемое имя — и кому показать его
  изменение. `UserUpdated` получают все, кто видит пользователя:

  * его устройства;
  * участники общих гильдий — через процессы гильдий, только подписанные
    сессии (`Guilds.Server.user_updated/2`); незапущенной гильдии слать
    некому;
  * собеседники его видимых им личных каналов;
  * кто его заблокировал: карточка у них в списке блокировок.

  От нескольких общих гильдий сессия получает изменение несколько раз и
  шлёт клиенту одно — самое новое (по `updated_at`).
  """

  alias Kitsulan.{Account, Direct, Guilds, Identity, Relationships}
  alias Kitsulan.Identity.User

  @doc "Изменить профиль и показать новое тем, кто видит пользователя."
  @spec update(User.t(), map()) :: {:ok, User.t()} | {:error, Kitsulan.Error.t()}
  def update(%User{} = user, attrs) do
    with {:ok, updated} <- Identity.update_profile(user, attrs) do
      if updated.version != user.version do
        announce(updated)

        # Свой профиль — поток аккаунта: версия — следом за UserUpdated.
        Account.announce(updated.id, updated.version)
      end

      {:ok, updated}
    end
  end

  defp announce(user) do
    viewers =
      Enum.uniq([user.id | Direct.peer_viewers(user.id) ++ Relationships.blocker_ids(user.id)])

    for viewer <- viewers,
        do: Phoenix.PubSub.broadcast(Kitsulan.PubSub, "user:#{viewer}", {:user_updated, user})

    for guild_id <- Guilds.member_guild_ids(user.id),
        do: Guilds.Server.user_updated(guild_id, user)

    :ok
  end
end
