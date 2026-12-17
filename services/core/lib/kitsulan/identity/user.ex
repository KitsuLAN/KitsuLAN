defmodule Kitsulan.Identity.User do
  @moduledoc "Пользователь — Snowflake инстанса; имя пользователя и отображаемое имя — атрибуты (Р8)."
  use Kitsulan.Schema

  @type t :: %__MODULE__{}

  schema "users" do
    # Версия потока аккаунта при последнем изменении профиля (Р87).
    field :version, :integer, default: 0
    field :mention_flags, :integer, default: 0
    field :username, :string
    field :display_name, :string, default: ""
    field :avatar_blake3, :binary

    # Баннер профиля — там же, где аватар (Kitsunebi, `kitsulan:instance`).
    field :banner_blake3, :binary

    # «О себе» и местоимения (Р293): не в карточке, а по запросу профиля.
    field :bio, :string, default: ""
    field :pronouns, :string, default: ""
    field :accent_color, :integer
    field :timezone, :string
    field :timezone_privacy_flags, :integer, default: 1
    field :hidden_instance_badges, {:array, :id}, default: []
    field :hide_admin_badge, :boolean, default: false
    field :flags, :integer, default: 0

    # При добровольном отключении после входа нужно подтвердить возврат.
    field :passkey_mfa, :boolean, default: false
    field :self_disabled_at, :utc_datetime_usec

    # Отключён администратором (Р125): вход, восстановление и сессии закрыты, данные на месте.
    field :deactivated_at, :utc_datetime_usec

    # Удаление учётной записи (Р92, Р287): когда она станет надгробием (вход до срока отменяет) и
    # когда стала (`Kitsulan.Identity.Deletion`).
    field :deletion_at, :utc_datetime_usec
    field :deleted_at, :utc_datetime_usec

    # Когда человек был последний раз (вход, запрос с сессией; не чаще шага устройства): по нему
    # наследники получают сообщество за отсутствие владельца (Р288).
    field :last_active_at, :utc_datetime_usec
    timestamps()
  end
end
