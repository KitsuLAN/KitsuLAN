defmodule Kitsulan.Guilds.Invite do
  @moduledoc """
  Инвайт гильдии. Код хранится открыто: им и делятся.

  Свой адрес сообщества (Р364, `Kitsulan.Guilds.Vanity`) — тоже инвайт, с `vanity`: без срока, предела и
  автора; код — строчными, как его выбрало сообщество.
  """
  use Ecto.Schema

  import Ecto.Query

  alias Kitsulan.Guilds.Vanity
  alias Kitsulan.Secret

  @type t :: %__MODULE__{}

  @primary_key {:code, :string, autogenerate: false}
  @timestamps_opts [type: :utc_datetime_usec]
  schema "guild_invites" do
    field :guild_id, :id
    field :channel_id, :id
    field :inviter_id, :id
    field :expires_at, :utc_datetime_usec
    field :max_uses, :integer, default: 0
    field :uses, :integer, default: 0
    # Временное членство (паритет 2.2, Р362).
    field :allow_visit, :boolean, default: false
    field :temporary, :boolean, default: false
    # Свой адрес сообщества (паритет 2.3, Р364).
    field :vanity, :boolean, default: false
    timestamps()
  end

  def usable?(invite, now) do
    not ((invite.expires_at && DateTime.compare(invite.expires_at, now) != :gt) ||
           (invite.max_uses > 0 and invite.uses >= invite.max_uses))
  end

  @doc """
  Инвайт по набранному коду: обычный — по каноническому виду (`Secret.canonical_code/1`), свой адрес —
  строчными. Каждый вид ищется только своим способом: адрес `loo` не найдёт адрес `100`.
  """
  @spec by_code(String.t()) :: Ecto.Query.t()
  def by_code(code) do
    canonical = Secret.canonical_code(code)
    vanity = Vanity.normalize(code)

    from i in __MODULE__,
      where: (i.code == ^canonical and not i.vanity) or (i.code == ^vanity and i.vanity)
  end
end
