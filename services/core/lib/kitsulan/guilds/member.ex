defmodule Kitsulan.Guilds.Member do
  @moduledoc "Участие пользователя в гильдии. Роли кроме @everyone — `role_ids`."
  use Ecto.Schema

  import Ecto.Query

  alias Kitsulan.Guilds.Guild

  @type t :: %__MODULE__{}

  @primary_key false
  schema "members" do
    # Версия потока аккаунта участника при последнем изменении участия (Р87).
    field :version, :integer, default: 0
    field :mention_flags, :integer, default: 0
    field :guild_id, :id, primary_key: true
    field :user_id, :id, primary_key: true
    field :nickname, :string, default: ""
    field :avatar_blake3, :binary
    field :banner_blake3, :binary
    field :profile_flags, :integer, default: 0
    # Текст и цвет нужны только при открытии профиля.
    field :bio, :string, load_in_query: false
    field :pronouns, :string, load_in_query: false
    field :accent_color, :integer, load_in_query: false
    field :joined_at, :utc_datetime_usec

    # Источник известен только у новых вступлений. В обычные выборки участников не входит.
    field :join_source, Ecto.Enum,
      values: [:creator, :invite, :vanity, :home, :directory],
      load_in_query: false

    field :source_invite_code, :string, load_in_query: false
    field :inviter_id, :id, load_in_query: false

    # Рубеж вступления (`Kitsulan.Snowflake.fence/0`, Р313): от него отсчёт непрочитанного.
    field :joined_id, :integer, default: 0

    # Заглушён и оглушён модератором во всём сообществе (Ш7, Р256).
    field :voice_mute, :boolean, default: false
    field :voice_deaf, :boolean, default: false

    # Временное членство (паритет 2.2, Р362): удаляют, когда не осталось подключённых сессий; роль — снимает.
    field :temporary, :boolean, default: false
    field :role_ids, {:array, :any}, virtual: true, default: []

    # Тайм-аут до (мс Unix), 0 — нет (паритет 2.2): из `member_timeouts`, `Kitsulan.Guilds.Timeouts`.
    field :timeout_until_ms, :integer, virtual: true, default: 0

    # Есть ли второй фактор (Р364, `Kitsulan.Guilds.TwoFactor`): из `credentials`.
    field :second_factor, :boolean, virtual: true, default: false
  end

  @doc "Участие пользователя в сообществах, кроме удалённых (`Guild.deleted_at`)."
  @spec of_user(non_neg_integer()) :: Ecto.Query.t()
  def of_user(user_id) do
    from m in __MODULE__,
      join: g in Guild,
      on: g.id == m.guild_id and is_nil(g.deleted_at),
      where: m.user_id == ^user_id
  end
end
