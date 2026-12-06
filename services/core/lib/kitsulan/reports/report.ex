defmodule Kitsulan.Reports.Report do
  @moduledoc """
  Жалоба администраторам инстанса (Р365): цель, причина и путь по форме, снимок доказательств и
  ссылки на его файлы. Нерешённая — `resolved_at` пуст.
  """
  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key {:id, :id, autogenerate: false}
  @timestamps_opts [type: :utc_datetime_usec, updated_at: false]

  schema "reports" do
    field :target, Ecto.Enum, values: [message: 1, user: 2, guild: 3]
    field :reporter_id, :id

    # Автор сообщения или человек, на которого жалоба; у жалобы на сообщество — nil.
    field :reported_user_id, :id

    # Сообщество сообщения, сообщество, где встретился человек, или само сообщество.
    field :guild_id, :id
    field :channel_id, :id
    field :message_id, :id
    field :invite_code, :string

    # Ключ каталога причин Fluxer (`Kitsulan.Reports.Flows.reasons/0`).
    field :reason, :string
    field :urgent, :boolean
    field :revision_hash, :string

    # Язык формы, которую видел пожаловавшийся: `ru` или `en-US`.
    field :locale, :string
    # Пройденный путь: `[%{"screen_id", "option_id" | "item_ids"}]`.
    field :steps, Kitsulan.JsonList

    # Снимок (`Kitsulan.Reports.Evidence`): сообщения, люди, профиль, сообщество.
    field :evidence, :map

    # Файлы, на которые жалоба держит ссылку: `[%{"ns", "blake3"}]`.
    field :files, Kitsulan.JsonList, default: []

    field :resolution, Ecto.Enum, values: [actioned: 1, no_violation: 2, duplicate: 3]
    field :resolved_by_id, :id
    field :resolved_at, :utc_datetime_usec
    timestamps()
  end
end
