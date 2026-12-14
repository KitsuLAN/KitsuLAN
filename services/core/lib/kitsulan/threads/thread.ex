defmodule Kitsulan.Threads.Thread do
  @moduledoc """
  Ветка (Р360, `Kitsulan.Threads`): свой поток сообщений (`Kitsulan.Messages.Stream`, вид `:thread`) в
  канале `parent_id` сообщества `guild_id`. Вид — публичная, приватная или ветка новостей. `owner_id` —
  создатель (nil — учётной записи больше нет); `from_message` — создана из сообщения канала, тогда её id —
  id того сообщения. `archived_at` — когда ветка последний раз ушла в архив или вернулась (у новой —
  создание). Счётчики сообщений ведёт триггер базы.

  `members` — участники (user_id → `Kitsulan.Threads.Member`): процесс сообщества держит их у активных
  веток.
  """
  use Kitsulan.Schema

  @type t :: %__MODULE__{}

  @kinds [public: 1, private: 2, announcement: 3]

  schema "threads" do
    field :guild_id, :id
    field :parent_id, :id
    field :kind, Ecto.Enum, values: @kinds
    field :owner_id, :id
    field :name, :string
    field :archived, :boolean, default: false
    field :locked, :boolean, default: false
    field :invitable, :boolean, default: true
    field :auto_archive_minutes, :integer, default: 4320
    field :archived_at, :utc_datetime_usec
    field :slowmode_ms, :integer, default: 0
    field :applied_tags, {:array, :integer}, default: []
    field :pinned, :boolean, default: false
    field :from_message, :boolean, default: false
    field :message_count, :integer, default: 0, writable: :never
    field :total_message_sent, :integer, default: 0, writable: :never
    field :deleted_at, :utc_datetime_usec
    field :inserted_at, :utc_datetime_usec
    field :members, :map, virtual: true, default: %{}

    # Последнее сообщение — из головы потока (`Kitsulan.Threads.with_counts/1`).
    field :last_message_id, :integer, virtual: true, default: 0
    field :pts, :integer, virtual: true, default: 0
  end

  @doc "Ветка видна всем, кто видит её канал (публичная и ветка новостей)."
  @spec public?(t()) :: boolean()
  def public?(%__MODULE__{kind: kind}), do: kind != :private

  @doc "Участник ли `user_id`."
  @spec member?(t(), non_neg_integer()) :: boolean()
  def member?(%__MODULE__{members: members}, user_id), do: Map.has_key?(members, user_id)
end
