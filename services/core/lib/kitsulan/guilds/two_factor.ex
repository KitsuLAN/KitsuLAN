defmodule Kitsulan.Guilds.TwoFactor do
  @moduledoc """
  Требование второго фактора от модераторов (паритет 2.3, Р364) — как у Fluxer.

  Сообщество с `Guild.second_factor_required`: у участника без второго фактора — кода из приложения или
  ключа доступа (Р315), — кроме владельца, сняты права модерации из списка Fluxer (`masked/0`). Это та же
  маска, что у тайм-аута (`Kitsulan.Guilds.Permissions`): администратор без второго фактора — не
  администратор, а модератор — без модерации; видеть и писать он может.

  Есть ли второй фактор, процесс сообщества держит в участнике (`Member.second_factor`): грузит со
  состоянием и при вступлении, а меняет по объявлению о способах входа (`Kitsulan.Identity.announce_security/1`
  → `Kitsulan.Guilds.second_factor_changed/1`).
  """

  import Ecto.Query

  alias Kitsulan.{Error, Repo}
  alias Kitsulan.Guilds.Member
  alias Kitsulan.Identity.Credential

  @masked ~w(kick_members ban_members moderate_members administrator manage_guild manage_channels manage_roles
             manage_messages manage_threads manage_webhooks)a

  @kinds [:totp, :passkey]

  @doc "Права, которые снимает отсутствие второго фактора."
  @spec masked() :: [atom()]
  def masked, do: @masked

  @doc "Есть ли у человека второй фактор: код из приложения или ключ доступа."
  @spec has?(non_neg_integer()) :: boolean()
  def has?(user_id),
    do: Repo.exists?(from c in Credential, where: c.user_id == ^user_id and c.kind in ^@kinds)

  @doc "Участники сообщества со вторым фактором — одним запросом."
  @spec holders(non_neg_integer()) :: MapSet.t(non_neg_integer())
  def holders(guild_id) do
    from(c in Credential,
      join: m in Member,
      on: m.user_id == c.user_id and m.guild_id == ^guild_id,
      where: c.kind in ^@kinds,
      distinct: true,
      select: c.user_id
    )
    |> Repo.all()
    |> MapSet.new()
  end

  @doc "Отказ: право модерации снято — нет второго фактора."
  @spec error() :: Error.t()
  def error do
    Error.new(:permission_denied, "сообщество требует второй фактор от модераторов",
      reason: :second_factor_required
    )
  end
end
